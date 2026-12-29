//! Background apps: the watcher they sign up with, the list of them, and the
//! menu of the one that's asked for. While another shell is the watcher, ours
//! waits in line for the name and reads that one's list.
const std = @import("std");
const bus = @import("platform").dbus;
const c = @import("platform").c;
const loop = @import("platform").loop;
const pics = @import("draw").pics;
const pixels = @import("draw").pixels;

const gpa = std.heap.c_allocator;

const WATCHER = "org.kde.StatusNotifierWatcher";
const WATCHER_PATH = "/StatusNotifierWatcher";
const ITEM = "org.kde.StatusNotifierItem";
const MENU = "com.canonical.dbusmenu";
const PROPS = "org.freedesktop.DBus.Properties";

/// For `sd_bus_request_name`: wait until the shell that has the name is gone.
const QUEUE = 4;

/// Sharp at 20 points on a screen of scale 2.
pub const ICON_PX = 40;

/// An app that changes several things tells each: asked about once, this many
/// ms after the first.
const GATHER = 10;

/// Enough for a turning icon, so each of its pictures is loaded only once.
const RECENT = 16;

const Slot = opaque {};
extern fn sd_bus_message_is_signal(m: *bus.Message, iface: ?[*:0]const u8, member: ?[*:0]const u8) c_int;
extern fn sd_bus_slot_unref(slot: ?*Slot) ?*Slot;
extern fn sd_bus_message_new_method_return(call: *bus.Message, m: *?*bus.Message) c_int;
extern fn sd_bus_message_open_container(m: *bus.Message, kind: u8, contents: [*:0]const u8) c_int;
extern fn sd_bus_message_close_container(m: *bus.Message) c_int;
extern fn sd_bus_message_append(m: *bus.Message, types: [*:0]const u8, ...) c_int;
extern fn sd_bus_send(b: ?*bus.Bus, m: *bus.Message, cookie: ?*u64) c_int;

pub const Item = struct {
    /// Bus name, and object path there. Together they are how the watcher lists it.
    owner: [:0]u8,
    path: [:0]u8,
    /// Set while it's being asked about itself.
    request: ?*Slot = null,
    /// When to ask again, in ms: something changed.
    due: ?i64 = null,

    id: []u8 = "",
    title: []u8 = "",
    /// What the app wants shown when it's pointed at.
    tip: []u8 = "",
    menu: ?[:0]u8 = null,
    /// Left click opens the menu too.
    only_menu: bool = false,
    /// The picture it names, one of `recent`, and the one it sends for when that's missing.
    named: ?*pics.Pic = null,
    sent: ?*pics.Pic = null,
    /// What it showed before, for while the named one is loading.
    before: ?*pics.Pic = null,
    /// The ones it named last, newest first.
    recent: [RECENT]?*pics.Pic = @splat(null),

    /// What to call it. The id is only for programs, but some apps fill in nothing else.
    pub fn name(i: *const Item) []const u8 {
        const best = if (i.tip.len > 0) i.tip else if (i.title.len > 0) i.title else i.id;
        return std.mem.sliceTo(best, '\n');
    }

    pub fn icon(i: *const Item) ?*pics.Pic {
        const n = i.named orelse return i.sent;
        return switch (n.state) {
            .ready => n,
            .loading => i.before orelse i.sent,
            .missing => i.sent,
        };
    }

    pub fn loading(i: *const Item) bool {
        return if (i.named) |p| p.state == .loading else false;
    }

    fn free(i: *Item) void {
        _ = sd_bus_slot_unref(i.request);
        i.freeSaid();
        pics.drop(i.before);
        for (i.recent) |p| pics.drop(p);
        gpa.free(i.owner);
        gpa.free(i.path);
        gpa.destroy(i);
    }

    /// What the app said about itself.
    fn freeSaid(i: *const Item) void {
        gpa.free(i.id);
        gpa.free(i.title);
        gpa.free(i.tip);
        if (i.menu) |m| gpa.free(m);
        pics.drop(i.sent);
    }

    /// Shows `p` from now on, and keeps it for when the app comes back to it.
    fn show(i: *Item, p: *pics.Pic) void {
        const at = std.mem.indexOfScalar(?*pics.Pic, &i.recent, p);
        pics.drop(if (at != null) p else i.recent[RECENT - 1]); // held once
        const last = at orelse RECENT - 1;
        std.mem.copyBackwards(?*pics.Pic, i.recent[1 .. last + 1], i.recent[0..last]);
        i.recent[0] = p;
        i.named = p;
    }
};

pub var items: std.ArrayList(*Item) = .empty;

/// Called with the app that looks different now, or null when the list or the
/// open menu changed.
pub var changed: *const fn (?*const Item) void = nothing;
fn nothing(_: ?*const Item) void {}

/// Whether it's drawn in one colour, for us to fill in.
pub fn symbolic(p: *const pics.Pic) bool {
    return std.mem.endsWith(u8, p.key, "-symbolic");
}

pub fn start() void {
    const b = bus.session orelse return;
    _ = bus.sd_bus_add_object(b, null, WATCHER_PATH, onWatcherCall, null);
    _ = bus.sd_bus_add_match(b, null, "type='signal',interface='" ++ WATCHER ++ "',path='" ++ WATCHER_PATH ++ "'", onWatcherSignal, null);
    _ = bus.sd_bus_add_match(b, null, "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" ++ WATCHER ++ "'", onWatcherChanged, null);
    _ = bus.sd_bus_add_match(b, null, "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg2=''", onNameGone, null);
    _ = bus.sd_bus_add_match(b, null, "type='signal',interface='" ++ ITEM ++ "'", onItemSignal, null);

    loop.beforeSleep(tick) catch |err| std.log.err("icons in the tray won't change: {t}", .{err});
    if (bus.sd_bus_request_name(b, WATCHER, QUEUE) < 0) std.log.err("can't queue for the tray", .{});
    askForList();
}

/// The one with this id, for the bar to show by itself.
pub fn find(id: []const u8) ?*Item {
    for (items.items) |i| if (std.mem.eql(u8, i.id, id)) return i;
    return null;
}

pub fn activate(i: *Item) void {
    _ = bus.sd_bus_call_method_async(bus.session orelse return, null, i.owner, i.path, ITEM, "Activate", null, null, "ii", @as(c_int, 0), @as(c_int, 0));
}

// ---- the list ----

fn askForList() void {
    _ = bus.sd_bus_call_method_async(bus.session orelse return, null, WATCHER, WATCHER_PATH, PROPS, "Get", onList, null, "ss", WATCHER, "RegisteredStatusNotifierItems");
}

fn onList(m: *bus.Message, _: ?*anyopaque, _: ?*bus.Error) callconv(.c) c_int {
    if (bus.sd_bus_message_is_method_error(m, null) > 0) return 1;
    if (bus.sd_bus_message_enter_container(m, 'v', "as") <= 0) return 1;
    if (bus.sd_bus_message_enter_container(m, 'a', "s") <= 0) return 1;

    var key: [*:0]const u8 = "";
    while (bus.sd_bus_message_read(m, "s", &key) > 0) add(std.mem.span(key));
    return 1;
}

/// `key` is "bus name/object path".
fn add(key: []const u8) void {
    const slash = std.mem.indexOfScalar(u8, key, '/') orelse return;
    for (items.items) |i| if (std.mem.eql(u8, i.owner, key[0..slash]) and std.mem.eql(u8, i.path, key[slash..])) return;

    const i = make(key[0..slash], key[slash..]) catch return;
    items.append(gpa, i) catch return i.free();
    load(i);
}

fn make(owner: []const u8, path: []const u8) !*Item {
    const i = try gpa.create(Item);
    errdefer gpa.destroy(i);
    const o = try gpa.dupeSentinel(u8, owner, 0);
    errdefer gpa.free(o);
    i.* = .{ .owner = o, .path = try gpa.dupeSentinel(u8, path, 0) };
    return i;
}

fn removeAt(n: usize) void {
    const i = items.orderedRemove(n);
    if (menu.of == i) closeMenu();
    i.free();
}

fn clear() void {
    while (items.items.len > 0) removeAt(items.items.len - 1);
    changed(null);
}

fn onWatcherSignal(m: *bus.Message, _: ?*anyopaque, _: ?*bus.Error) callconv(.c) c_int {
    if (sd_bus_message_is_signal(m, WATCHER, "StatusNotifierItemRegistered") <= 0) return 0;
    var key: [*:0]const u8 = "";
    if (bus.sd_bus_message_read(m, "s", &key) > 0) add(std.mem.span(key));
    return 0;
}

/// Another watcher (or ours) took over: apps sign up again with the new one.
fn onWatcherChanged(_: *bus.Message, _: ?*anyopaque, _: ?*bus.Error) callconv(.c) c_int {
    clear();
    askForList();
    return 0;
}

/// A program left the bus, and its icons with it.
fn onNameGone(m: *bus.Message, _: ?*anyopaque, _: ?*bus.Error) callconv(.c) c_int {
    var name: [*:0]const u8 = "";
    if (bus.sd_bus_message_read(m, "s", &name) <= 0) return 0;

    var n = items.items.len;
    var any = false;
    while (n > 0) {
        n -= 1;
        const i = items.items[n];
        if (!std.mem.eql(u8, i.owner, std.mem.span(name))) continue;
        emit("StatusNotifierItemUnregistered", i.owner, i.path);
        removeAt(n);
        any = true;
    }
    if (any) changed(null);
    return 0;
}

// ---- one app ----

/// Asks the apps that changed. One at a time for each app, and not while its
/// picture is loading: what's asked for last always gets shown.
fn tick(ms: i64) i64 {
    var wait: i64 = loop.NEVER;
    for (items.items) |i| {
        const due = i.due orelse continue;
        if (i.request != null or i.loading()) continue; // the end of that wakes us
        if (due > ms) {
            wait = @min(wait, due - ms);
            continue;
        }
        i.due = null;
        load(i);
    }
    return wait;
}

fn load(i: *Item) void {
    _ = bus.sd_bus_call_method_async(bus.session orelse return, @ptrCast(&i.request), i.owner, i.path, PROPS, "GetAll", onItem, i, "s", ITEM);
}

fn onItemSignal(m: *bus.Message, _: ?*anyopaque, _: ?*bus.Error) callconv(.c) c_int {
    const sender = std.mem.span(bus.sd_bus_message_get_sender(m) orelse return 0);
    // Signals come from the ":1.23" name, also for an app listed by a longer one.
    for (items.items) |i| if (i.owner[0] != ':' or std.mem.eql(u8, i.owner, sender)) {
        if (i.due == null) i.due = c.monoMs() + GATHER;
    };
    return 0;
}

fn samePixels(a: ?*pics.Pic, b: ?*pics.Pic) bool {
    const x = a orelse return false;
    const y = b orelse return false;
    return x.w == y.w and std.mem.eql(u32, x.px, y.px);
}

const Told = struct { item: *Item, icon_name: []const u8 = "", icon_dir: []const u8 = "" };

fn onItem(m: *bus.Message, data: ?*anyopaque, _: ?*bus.Error) callconv(.c) c_int {
    const i: *Item = @ptrCast(@alignCast(data.?));
    i.request = sd_bus_slot_unref(i.request);
    if (bus.sd_bus_message_is_method_error(m, null) > 0) return 1;

    var old = i.*;
    const seen = old.icon();
    i.* = .{ .owner = old.owner, .path = old.path, .due = old.due, .recent = old.recent, .before = pics.keep(seen) };
    defer {
        old.freeSaid();
        pics.drop(old.before);
    }

    var told: Told = .{ .item = i };
    _ = bus.eachEntry(m, &told, readProperty);
    if (told.icon_name.len > 0) {
        var svg: [512]u8 = undefined;
        var png: [512]u8 = undefined;
        const p = pics.get(&.{
            if (told.icon_dir.len == 0) "" else std.fmt.bufPrint(&svg, "{s}/{s}.svg", .{ told.icon_dir, told.icon_name }) catch "",
            if (told.icon_dir.len == 0) "" else std.fmt.bufPrint(&png, "{s}/{s}.png", .{ told.icon_dir, told.icon_name }) catch "",
            told.icon_name,
        }, ICON_PX, ICON_PX, .contain);
        if (p) |found| i.show(found);
    }
    // Many send the same pixels again with every change.
    if (samePixels(i.sent, old.sent)) std.mem.swap(?*pics.Pic, &i.sent, &old.sent);

    const lost_menu = menu.of == i and i.menu == null;
    if (lost_menu) closeMenu();
    const same = i.icon() == seen and std.mem.eql(u8, i.id, old.id) and std.mem.eql(u8, i.name(), old.name());
    if (!same or lost_menu) changed(i);
    return 1;
}

fn readProperty(told: *Told, m: *bus.Message, key: []const u8) bool {
    const i = told.item;
    if (std.mem.eql(u8, key, "IconPixmap")) {
        return readPixels(i, m);
    }
    if (std.mem.eql(u8, key, "ToolTip")) return readTip(i, m);
    if (std.mem.eql(u8, key, "ItemIsMenu")) {
        i.only_menu = bus.variant(m, bool) orelse return false;
        return true;
    }

    const keys = [_][]const u8{ "Id", "Title", "Menu", "IconName", "IconThemePath" };
    for (keys, 0..) |k, n| if (std.mem.eql(u8, key, k)) {
        const v = bus.variant(m, []const u8) orelse return false;
        switch (n) {
            0 => i.id = gpa.dupe(u8, v) catch "",
            1 => i.title = gpa.dupe(u8, v) catch "",
            2 => i.menu = if (v.len > 1) gpa.dupeSentinel(u8, v, 0) catch null else null, // "/" is no menu
            3 => told.icon_name = v,
            else => told.icon_dir = v,
        }
        return true;
    };
    return false;
}

/// The title in an icon name, pictures, a title and a text.
fn readTip(i: *Item, m: *bus.Message) bool {
    if (bus.sd_bus_message_enter_container(m, 'v', "(sa(iiay)ss)") <= 0) return false;
    _ = bus.sd_bus_message_enter_container(m, 'r', "sa(iiay)ss");
    _ = bus.sd_bus_message_skip(m, "sa(iiay)");
    var title: [*:0]const u8 = "";
    _ = bus.sd_bus_message_read(m, "s", &title);
    i.tip = gpa.dupe(u8, std.mem.trim(u8, std.mem.span(title), " \n")) catch "";
    _ = bus.sd_bus_message_skip(m, "s");
    _ = bus.sd_bus_message_exit_container(m);
    _ = bus.sd_bus_message_exit_container(m);
    return true;
}

const Pixels = struct { w: usize, h: usize, argb: []const u8 };

/// The picture nearest above the size we show, from a(iiay). Many send an empty
/// list: they only have a name.
fn readPixels(i: *Item, m: *bus.Message) bool {
    if (bus.sd_bus_message_enter_container(m, 'v', "a(iiay)") <= 0) return false;
    _ = bus.sd_bus_message_enter_container(m, 'a', "(iiay)");
    var best: ?Pixels = null;
    while (bus.sd_bus_message_enter_container(m, 'r', "iiay") > 0) {
        var w: i32 = 0;
        var h: i32 = 0;
        var data: ?[*]const u8 = null;
        var len: usize = 0;
        _ = bus.sd_bus_message_read(m, "ii", &w, &h);
        _ = bus.sd_bus_message_read_array(m, 'y', &data, &len);
        _ = bus.sd_bus_message_exit_container(m);
        if (w <= 0 or h <= 0 or w > 1024 or h > 1024) continue;

        const p: Pixels = .{ .w = @intCast(w), .h = @intCast(h), .argb = if (data) |d| d[0..len] else "" };
        if (p.argb.len == p.w * p.h * 4 and better(p.w, if (best) |b| b.w else 0)) best = p;
    }
    _ = bus.sd_bus_message_exit_container(m);
    _ = bus.sd_bus_message_exit_container(m);
    if (best) |p| i.sent = fromPixels(p) catch null;
    return true;
}

/// The smallest that's big enough, else the biggest.
fn better(w: usize, than: usize) bool {
    return if (than < ICON_PX) w > than else w >= ICON_PX and w < than;
}

fn fromPixels(p: Pixels) !*pics.Pic {
    const px = try gpa.alloc(u32, p.w * p.h);
    errdefer gpa.free(px);
    for (px, 0..) |*to, n| {
        const v = p.argb[n * 4 ..][0..4];
        to.* = pixels.premultiply(.{ v[3], v[2], v[1], v[0] });
    }
    return pics.own(px, p.w, p.h);
}

// ---- the menu that's open ----

pub const Row = struct {
    id: i32,
    label: []u8 = "",
    line: bool = false,
    enabled: bool = true,
    visible: bool = true,
    mark: enum { none, check, radio } = .none,
    marked: bool = false,
    submenu: bool = false,
};

pub const Menu = struct {
    of: ?*Item = null,
    rows: std.ArrayList(Row) = .empty,
    /// The submenus gone into, and what each is called.
    trail: std.ArrayList(struct { id: i32, label: []u8 }) = .empty,
    /// Set while the app is being asked for the rows.
    request: ?*Slot = null,

    fn freeRows(self: *Menu) void {
        for (self.rows.items) |r| gpa.free(r.label);
        self.rows.clearRetainingCapacity();
    }
};

pub var menu: Menu = .{};

/// `changed` is called when its rows are there.
pub fn openMenu(i: *Item) void {
    closeMenu();
    if (i.menu == null) return;
    menu.of = i;
    askForRows();
}

pub fn closeMenu() void {
    menu.request = sd_bus_slot_unref(menu.request);
    menu.of = null;
    menu.freeRows();
    for (menu.trail.items) |t| gpa.free(t.label);
    menu.trail.clearRetainingCapacity();
}

/// Goes into the row's submenu, or tells the app it was chosen. True when that
/// ends the menu.
pub fn choose(n: usize) bool {
    const r = menu.rows.items[n];
    if (r.submenu) {
        const label = gpa.dupe(u8, r.label) catch return false;
        menu.trail.append(gpa, .{ .id = r.id, .label = label }) catch {
            gpa.free(label);
            return false;
        };
        askForRows();
        return false;
    }

    const i = menu.of orelse return true;
    _ = bus.sd_bus_call_method_async(bus.session orelse return true, null, i.owner, i.menu.?, MENU, "Event", null, null, "isvu", r.id, "clicked", "i", @as(c_int, 0), @as(u32, 0));
    return true;
}

pub fn back() void {
    if (menu.trail.pop()) |t| gpa.free(t.label);
    askForRows();
}

fn askForRows() void {
    const b = bus.session orelse return;
    const i = menu.of orelse return;
    const parent = if (menu.trail.getLastOrNull()) |t| t.id else 0;

    // Some apps fill a menu in only when told it's about to be seen.
    _ = bus.sd_bus_call_method_async(b, null, i.owner, i.menu.?, MENU, "AboutToShow", null, null, "i", parent);
    menu.request = sd_bus_slot_unref(menu.request);
    _ = bus.sd_bus_call_method_async(b, @ptrCast(&menu.request), i.owner, i.menu.?, MENU, "GetLayout", onRows, null, "iias", parent, @as(c_int, 1), @as(c_uint, 0));
}

fn onRows(m: *bus.Message, _: ?*anyopaque, _: ?*bus.Error) callconv(.c) c_int {
    menu.request = sd_bus_slot_unref(menu.request);
    menu.freeRows();
    if (bus.sd_bus_message_is_method_error(m, null) <= 0) readRows(m) catch {};
    tidy(&menu.rows);
    changed(null);
    return 1;
}

/// u(ia{sv}av): a revision, then the parent with its rows, each in a variant.
fn readRows(m: *bus.Message) !void {
    if (bus.sd_bus_message_skip(m, "u") < 0) return;
    if (bus.sd_bus_message_enter_container(m, 'r', "ia{sv}av") <= 0) return;
    if (bus.sd_bus_message_skip(m, "ia{sv}") < 0) return;
    if (bus.sd_bus_message_enter_container(m, 'a', "v") <= 0) return;

    while (bus.sd_bus_message_enter_container(m, 'v', "(ia{sv}av)") > 0) {
        if (bus.sd_bus_message_enter_container(m, 'r', "ia{sv}av") <= 0) return;
        var row: Row = .{ .id = 0 };
        _ = bus.sd_bus_message_read(m, "i", &row.id);
        if (bus.eachEntry(m, &row, readRowProperty) < 0 or bus.sd_bus_message_skip(m, "av") < 0) return gpa.free(row.label);
        _ = bus.sd_bus_message_exit_container(m);
        _ = bus.sd_bus_message_exit_container(m);
        menu.rows.append(gpa, row) catch return gpa.free(row.label);
    }
}

fn readRowProperty(row: *Row, m: *bus.Message, key: []const u8) bool {
    const eql = std.mem.eql;
    if (eql(u8, key, "label")) {
        const raw = bus.variant(m, []const u8) orelse return false;
        gpa.free(row.label);
        row.label = plain(raw) catch "";
    } else if (eql(u8, key, "type")) {
        row.line = eql(u8, bus.variant(m, []const u8) orelse return false, "separator");
    } else if (eql(u8, key, "enabled")) {
        row.enabled = bus.variant(m, bool) orelse return false;
    } else if (eql(u8, key, "visible")) {
        row.visible = bus.variant(m, bool) orelse return false;
    } else if (eql(u8, key, "toggle-type")) {
        const kind = bus.variant(m, []const u8) orelse return false;
        row.mark = if (eql(u8, kind, "checkmark")) .check else if (eql(u8, kind, "radio")) .radio else .none;
    } else if (eql(u8, key, "toggle-state")) {
        row.marked = (bus.variant(m, i32) orelse return false) == 1;
    } else if (eql(u8, key, "children-display")) {
        row.submenu = eql(u8, bus.variant(m, []const u8) orelse return false, "submenu");
    } else return false;
    return true;
}

/// "_Open a__b" is written "Open a_b": one underscore marks a shortcut letter.
fn plain(raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var n: usize = 0;
    while (n < raw.len) : (n += 1) {
        if (raw[n] == '_') n += 1;
        if (n < raw.len) try out.append(gpa, raw[n]);
    }
    return out.toOwnedSlice(gpa);
}

/// Leaves out hidden rows, and lines that then separate nothing.
fn tidy(rows: *std.ArrayList(Row)) void {
    var kept: usize = 0;
    for (rows.items) |r| {
        const useless = r.line and (kept == 0 or rows.items[kept - 1].line);
        if (!r.visible or useless) {
            gpa.free(r.label);
            continue;
        }
        rows.items[kept] = r;
        kept += 1;
    }
    if (kept > 0 and rows.items[kept - 1].line) {
        kept -= 1;
        gpa.free(rows.items[kept].label);
    }
    rows.shrinkRetainingCapacity(kept);
}

// ---- being the watcher ----

fn onWatcherCall(m: *bus.Message, _: ?*anyopaque, _: ?*bus.Error) callconv(.c) c_int {
    if (bus.sd_bus_message_is_method_call(m, WATCHER, "RegisterStatusNotifierItem") > 0) return register(m);
    if (bus.sd_bus_message_is_method_call(m, WATCHER, "RegisterStatusNotifierHost") > 0) return bus.sd_bus_reply_method_return(m, null);
    if (bus.sd_bus_message_is_method_call(m, PROPS, "Get") > 0) return getProperty(m);
    if (bus.sd_bus_message_is_method_call(m, PROPS, "GetAll") > 0) return getProperties(m);
    return 0;
}

/// Apps name themselves by bus name, or by object path when it's an unusual one.
fn register(m: *bus.Message) c_int {
    var text: [*:0]const u8 = "";
    const r = bus.sd_bus_message_read(m, "s", &text);
    if (r < 0) return r;

    const said = std.mem.span(text);
    const by_path = said.len > 0 and said[0] == '/';
    const owner = if (by_path) std.mem.span(bus.sd_bus_message_get_sender(m) orelse return 0) else said;
    const path = if (by_path) said else "/StatusNotifierItem";

    var key: [512]u8 = undefined;
    add(std.fmt.bufPrint(&key, "{s}{s}", .{ owner, path }) catch return bus.sd_bus_reply_method_return(m, null));
    emit("StatusNotifierItemRegistered", owner, path);
    return bus.sd_bus_reply_method_return(m, null);
}

fn emit(member: [*:0]const u8, owner: []const u8, path: []const u8) void {
    var key: [512]u8 = undefined;
    const text = std.fmt.bufPrintSentinel(&key, "{s}{s}", .{ owner, path }, 0) catch return;
    _ = bus.sd_bus_emit_signal(bus.session orelse return, WATCHER_PATH, WATCHER, member, "s", text.ptr);
}

const properties = [_][:0]const u8{ "RegisteredStatusNotifierItems", "IsStatusNotifierHostRegistered", "ProtocolVersion" };

fn getProperty(m: *bus.Message) c_int {
    var iface: [*:0]const u8 = "";
    var name: [*:0]const u8 = "";
    const r = bus.sd_bus_message_read(m, "ss", &iface, &name);
    if (r < 0) return r;
    for (properties) |p| if (std.mem.eql(u8, p, std.mem.span(name))) {
        var answer: ?*bus.Message = null;
        if (sd_bus_message_new_method_return(m, &answer) < 0) return -1;
        defer _ = bus.sd_bus_message_unref(answer);
        appendProperty(answer.?, p);
        return sd_bus_send(null, answer.?, null);
    };
    return 0;
}

fn getProperties(m: *bus.Message) c_int {
    var answer: ?*bus.Message = null;
    if (sd_bus_message_new_method_return(m, &answer) < 0) return -1;
    defer _ = bus.sd_bus_message_unref(answer);

    _ = sd_bus_message_open_container(answer.?, 'a', "{sv}");
    for (properties) |p| {
        _ = sd_bus_message_open_container(answer.?, 'e', "sv");
        _ = sd_bus_message_append(answer.?, "s", p.ptr);
        appendProperty(answer.?, p);
        _ = sd_bus_message_close_container(answer.?);
    }
    _ = sd_bus_message_close_container(answer.?);
    return sd_bus_send(null, answer.?, null);
}

fn appendProperty(m: *bus.Message, name: [:0]const u8) void {
    if (std.mem.eql(u8, name, "ProtocolVersion")) {
        _ = sd_bus_message_append(m, "v", "i", @as(c_int, 0));
        return;
    }
    if (std.mem.eql(u8, name, "IsStatusNotifierHostRegistered")) {
        _ = sd_bus_message_append(m, "v", "b", @as(c_int, 1));
        return;
    }

    _ = sd_bus_message_open_container(m, 'v', "as");
    _ = sd_bus_message_open_container(m, 'a', "s");
    for (items.items) |i| {
        var key: [512]u8 = undefined;
        const text = std.fmt.bufPrintSentinel(&key, "{s}{s}", .{ i.owner, i.path }, 0) catch continue;
        _ = sd_bus_message_append(m, "s", text.ptr);
    }
    _ = sd_bus_message_close_container(m);
    _ = sd_bus_message_close_container(m);
}

// ---- tests ----

test "a shortcut mark is dropped, a real underscore stays" {
    for ([_][2][]const u8{ .{ "_Open", "Open" }, .{ "a__b", "a_b" }, .{ "Quit_", "Quit" }, .{ "", "" } }) |t| {
        const got = try plain(t[0]);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(t[1], got);
    }
}

test "hidden rows go, and the lines around them" {
    var rows: std.ArrayList(Row) = .empty;
    defer rows.deinit(gpa);
    try rows.appendSlice(gpa, &.{
        .{ .id = 1, .line = true }, .{ .id = 2 }, .{ .id = 3, .line = true }, .{ .id = 4, .visible = false },
        .{ .id = 5, .line = true }, .{ .id = 6 }, .{ .id = 7, .line = true },
    });
    tidy(&rows);
    try std.testing.expectEqual(@as(usize, 3), rows.items.len);
    for (rows.items, [_]i32{ 2, 3, 6 }) |r, id| try std.testing.expectEqual(id, r.id);
}

test "the picture nearest above our size wins" {
    var best: usize = 0;
    for ([_]usize{ 16, 128, 48, 64, 22 }) |w| if (better(w, best)) {
        best = w;
    };
    try std.testing.expectEqual(@as(usize, 48), best);
}

test "an app is called what it wants shown, else its title, else its id" {
    var words = [_]u8{ 'T', 'i', 'p', '\n', 'x', 'I', 'd' };
    var i: Item = .{ .owner = undefined, .path = undefined, .id = words[5..] };
    try std.testing.expectEqualStrings("Id", i.name());
    i.title = words[4..5];
    try std.testing.expectEqualStrings("x", i.name());
    i.tip = words[0..5];
    try std.testing.expectEqualStrings("Tip", i.name());
}

test "the old icon stays until the new one is there, and the last ones are kept" {
    var pic: [RECENT + 2]*pics.Pic = undefined;
    for (&pic, 0..) |*p, n| p.* = try pics.own(try gpa.dupe(u32, &.{@intCast(n)}), 1, 1);
    var i: Item = .{ .owner = undefined, .path = undefined };
    try std.testing.expectEqual(null, i.icon());

    i.sent = pic[0];
    i.show(pic[1]);
    pic[1].state = .loading;
    try std.testing.expectEqual(pic[0], i.icon());
    i.before = pic[2];
    try std.testing.expectEqual(pic[2], i.icon());
    pic[1].state = .missing;
    try std.testing.expectEqual(pic[0], i.icon());
    pic[1].state = .ready;
    try std.testing.expectEqual(pic[1], i.icon());

    // The same one again is held once; the oldest makes room.
    i.show(pics.keep(pic[1]).?);
    try std.testing.expectEqual(1, pic[1].users);
    for (pic[2..]) |p| i.show(p);
    try std.testing.expectEqual(pic[RECENT + 1], i.recent[0]);
    try std.testing.expectEqual(pic[2], i.recent[RECENT - 1]);
}
