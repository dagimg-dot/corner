//! Desktop notifications: receives them as org.freedesktop.Notifications on the
//! session bus, keeps the newest, joins those of one person and answers the
//! apps. How they look and how long they show is up to others. The list outlives
//! a restart of the shell, in memory that is gone after logout: never on a disk.
const std = @import("std");
const c = @import("platform").c;
const dbus = @import("platform").dbus;
const loop = @import("platform").loop;
const pixels = @import("draw").pixels;
const utf8 = @import("platform").utf8;
const niri = @import("niri.zig");
const mpris = @import("mpris.zig");

const gpa = std.heap.c_allocator;

extern fn rename(from: [*:0]const u8, to: [*:0]const u8) c_int;

const O_WRONLY_CREAT_TRUNC = 0o1 | 0o100 | 0o1000;

const NAME = "org.freedesktop.Notifications";
const PATH = "/org/freedesktop/Notifications";

pub const KEEP = 50;
/// Seconds in which messages of one person stay together.
const SAME_CHAT = 600;
/// The longest side kept of a picture sent as pixels.
const MAX_SIDE = 96;
/// The least ms between two times the list is written down.
const SAVE_MS = 500;

pub const Kind = enum { other, music, photo, battery, download, chat, terminal };

pub const Action = struct { key: [:0]const u8, label: []const u8 };

pub const Drawn = struct { w: usize, h: usize, px: []const u32 };

pub const Message = struct {
    /// Holds everything below; freed when nobody uses the message.
    arena: std.heap.ArenaAllocator,
    users: u8 = 1,

    id: u32,
    app: []const u8 = "",
    desktop: []const u8 = "",
    title: []const u8 = "",
    body: []const u8 = "",
    /// What the same person wrote just before, oldest first.
    earlier: []const []const u8 = &.{},
    count: u32 = 1,

    /// Where the app's icon may be found, best first.
    icons: []const []const u8 = &.{},
    /// A file or address it brings along: a face, a cover, a screenshot.
    picture: []const u8 = "",
    /// The same, sent as pixels.
    drawn: ?Drawn = null,

    kind: Kind = .other,
    actions: []const Action = &.{},
    /// Clicking the message itself does something in the app.
    opens: bool = false,
    critical: bool = false,
    silent: bool = false,
    /// About the song that is playing.
    music: bool = false,
    unread: bool = true,
    /// In ms; -1 leaves it to us, 0 is forever.
    timeout: i32 = -1,
    at: i64 = 0,
    /// From the shell itself, which says it again if it still holds: not kept.
    own: bool = false,
};

/// Newest first.
pub var list: std.ArrayList(*Message) = .empty;
/// Do not disturb.
pub var quiet = false;
/// Someone is looking at the list: what comes in counts as read.
pub var reading = false;

/// Called for a new message, with the one it takes the place of.
pub var arrived: *const fn (new: *Message, before: ?*Message) void = ignoreNew;
/// Called when a message left the list.
pub var removed: *const fn (*Message) void = ignore;
/// Called just before a message is freed.
pub var gone: *const fn (*Message) void = ignore;
/// Called when the list, the unread count or `quiet` is different.
pub var changed: *const fn () void = loop.nothing;

fn ignore(_: *Message) void {}
fn ignoreNew(_: *Message, _: ?*Message) void {}

/// Starts at the time, so ids stay unique after a restart.
var next_id: u32 = 0;

/// Needs `dbus.start`.
pub fn start() void {
    next_id = @truncate(@as(u64, @intCast(c.time(null))));
    load();
    loop.beforeSleep(keep) catch |err| std.log.err("can't keep the messages: {t}", .{err});
    const b = dbus.session orelse return;
    _ = dbus.sd_bus_add_object(b, null, PATH, handle, null);
    if (dbus.sd_bus_request_name(b, NAME, dbus.TAKE_TURNS) < 0) std.log.err("can't receive notifications", .{});
}

// ---- what others do with messages ----

pub fn unread() usize {
    var n: usize = 0;
    for (list.items) |m| n += @intFromBool(m.unread);
    return n;
}

/// Null when it left the list: what's on screen may be a moment older.
pub fn byId(id: usize) ?*Message {
    for (list.items) |m| if (m.id == id) return m;
    return null;
}

pub fn setQuiet(to: bool) void {
    quiet = to;
    changed();
}

/// Keeps a message in memory after it left the list, until `drop`.
pub fn hold(m: *Message) void {
    m.users += 1;
}

pub fn drop(m: *Message) void {
    m.users -= 1;
    if (m.users > 0) return;
    gone(m);
    var arena = m.arena; // `m` itself lives in there
    arena.deinit();
}

/// Opens it in its app and takes it off the list.
pub fn open(m: *Message) void {
    if (m.opens) signalAction(m.id, "default");
    niri.focusApp(&.{ m.desktop, m.app });
    remove(m);
}

/// The person chose one of its actions.
pub fn act(m: *Message, a: Action) void {
    signalAction(m.id, a.key);
    remove(m);
}

pub fn remove(m: *Message) void {
    removeAll(&.{m});
}

/// All of these at once: whoever shows the list never sees only some gone.
pub fn removeAll(gone_ones: []const *Message) void {
    for (gone_ones) |m| {
        signalClosed(m.id, .dismissed);
        leave(m);
    }
    touched();
}

pub fn markRead() void {
    for (list.items) |m| m.unread = false;
    touched();
}

/// Shows a message from the shell itself, which stays until `remove`, in the
/// place of the one with this id. Returns its id.
pub fn tell(id: ?u32, title: []const u8, body: []const u8) !u32 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const new = try a.create(Message);
    new.* = .{ .arena = undefined, .id = id orelse nextId(), .app = "Corner", .title = try a.dupe(u8, title), .body = try plain(a, body), .critical = true, .silent = true, .at = c.time(null), .own = true };
    new.arena = arena;
    const its = new.id;
    add(new);
    return its;
}

fn nextId() u32 {
    next_id +%= 1;
    if (next_id == 0) next_id = 1;
    return next_id;
}

fn takeOut(m: *Message) void {
    leave(m);
    touched();
}

fn leave(m: *Message) void {
    const i = std.mem.indexOfScalar(*Message, list.items, m) orelse return;
    _ = list.orderedRemove(i);
    removed(m);
    drop(m);
}

fn signalAction(id: u32, key: [*:0]const u8) void {
    _ = dbus.sd_bus_emit_signal(dbus.session orelse return, PATH, NAME, "ActionInvoked", "us", id, key);
}

fn signalClosed(id: u32, why: enum(u32) { dismissed = 2, withdrawn = 3 }) void {
    _ = dbus.sd_bus_emit_signal(dbus.session orelse return, PATH, NAME, "NotificationClosed", "uu", id, @as(u32, @backingInt(why)));
}

// ---- receiving ----

fn handle(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    if (is(m, NAME, "Notify")) return onNotify(m);
    if (is(m, NAME, "CloseNotification")) {
        var id: u32 = 0;
        const r = dbus.sd_bus_message_read(m, "u", &id);
        if (r < 0) return r;
        // The app withdrew it, for example because the chat was read there.
        for (list.items) |each| if (each.id == id) {
            signalClosed(id, .withdrawn);
            takeOut(each);
            break;
        };
        return dbus.sd_bus_reply_method_return(m, null);
    }
    if (is(m, NAME, "GetCapabilities")) return dbus.sd_bus_reply_method_return(m, "as", @as(c_uint, 4), "body", "actions", "persistence", "icon-static");
    if (is(m, NAME, "GetServerInformation")) return dbus.sd_bus_reply_method_return(m, "ssss", "corner", "jd", "1.0", "1.2");
    if (is(m, "org.freedesktop.DBus.Introspectable", "Introspect")) return dbus.sd_bus_reply_method_return(m, "s", introspection);
    return 0; // sd-bus answers "unknown method"
}

fn is(m: *dbus.Message, iface: [*:0]const u8, member: [*:0]const u8) bool {
    return dbus.sd_bus_message_is_method_call(m, iface, member) > 0;
}

fn onNotify(m: *dbus.Message) c_int {
    var id: u32 = 0;
    const r = read(m, &id);
    if (r < 0) return r;
    return dbus.sd_bus_reply_method_return(m, "u", id);
}

const NO_MEMORY = -12;

/// What the hints add up to while they're read.
const Hints = struct {
    a: std.mem.Allocator,
    to: *Message,
    image: []const u8 = "",
};

fn read(m: *dbus.Message, id: *u32) c_int {
    var app: [*:0]const u8 = "";
    var icon: [*:0]const u8 = "";
    var title: [*:0]const u8 = "";
    var body: [*:0]const u8 = "";
    var r = dbus.sd_bus_message_read(m, "susss", &app, id, &icon, &title, &body);
    if (r < 0) return r;
    if (id.* == 0) id.* = nextId();

    // The message lives inside its own arena.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    var kept = false;
    defer if (!kept) arena.deinit();
    const a = arena.allocator();
    const new = a.create(Message) catch return NO_MEMORY;
    new.* = .{ .arena = undefined, .id = id.*, .at = c.time(null) };
    fill(a, new, std.mem.span(app), std.mem.span(title), std.mem.span(body)) catch return NO_MEMORY;

    r = readActions(a, m, new);
    if (r < 0) return r;
    var hints: Hints = .{ .a = a, .to = new };
    r = dbus.eachEntry(m, &hints, readHint);
    if (r < 0) return r;
    r = dbus.sd_bus_message_read(m, "i", &new.timeout);
    if (r < 0) return r;

    findPictures(a, new, hints.image, std.mem.span(icon)) catch return NO_MEMORY;
    if (new.title.len == 0) new.title = if (new.app.len > 0) new.app else "Notification";
    new.arena = arena;
    kept = true;
    add(new);
    return 1;
}

fn fill(a: std.mem.Allocator, new: *Message, app: []const u8, title: []const u8, body: []const u8) !void {
    // notify-send is how it was sent, not who sent it.
    if (!std.mem.eql(u8, app, "notify-send")) new.app = try plain(a, app[0..utf8.whole(app, 200)]);
    new.title = try plain(a, title[0..utf8.whole(title, 500)]);
    new.body = try plain(a, body[0..utf8.whole(body, 4000)]);
    new.kind = kindOf(try std.mem.concat(a, u8, &.{ app, " ", title }));
}

/// Key, label, key, label. "default" is what clicking the message does.
fn readActions(a: std.mem.Allocator, m: *dbus.Message, new: *Message) c_int {
    const r = dbus.sd_bus_message_enter_container(m, 'a', "s");
    if (r < 0) return r;
    var actions: std.ArrayList(Action) = .empty;
    var key: [*:0]const u8 = "";
    var label: [*:0]const u8 = "";
    while (dbus.sd_bus_message_read(m, "s", &key) > 0 and dbus.sd_bus_message_read(m, "s", &label) > 0) {
        if (std.mem.eql(u8, std.mem.span(key), "default")) {
            new.opens = true;
            continue;
        }
        const words = plain(a, std.mem.span(label)) catch return NO_MEMORY;
        if (words.len == 0 or actions.items.len == 3) continue; // no room for more
        const own_key = a.dupeSentinel(u8, std.mem.span(key), 0) catch return NO_MEMORY;
        actions.append(a, .{ .key = own_key, .label = words }) catch return NO_MEMORY;
    }
    new.actions = actions.items;
    return dbus.sd_bus_message_exit_container(m);
}

fn readHint(h: *Hints, m: *dbus.Message, key: []const u8) bool {
    if (std.mem.eql(u8, key, "urgency")) {
        h.to.critical = (dbus.variant(m, u8) orelse return false) == 2;
    } else if (std.mem.eql(u8, key, "suppress-sound")) {
        h.to.silent = dbus.variant(m, bool) orelse return false;
    } else if (std.mem.eql(u8, key, "desktop-entry")) {
        h.to.desktop = h.a.dupe(u8, dbus.variant(m, []const u8) orelse return false) catch "";
    } else if (std.mem.eql(u8, key, "image-path") or std.mem.eql(u8, key, "image_path")) {
        h.image = dbus.variant(m, []const u8) orelse return false;
    } else if (std.mem.eql(u8, key, "image-data") or std.mem.eql(u8, key, "image_data") or std.mem.eql(u8, key, "icon_data")) {
        return readPixels(h, m);
    } else return false;
    return true;
}

fn readPixels(h: *Hints, m: *dbus.Message) bool {
    if (dbus.sd_bus_message_enter_container(m, 'v', "(iiibiiay)") <= 0) return false;
    defer _ = dbus.sd_bus_message_exit_container(m);
    if (dbus.sd_bus_message_enter_container(m, 'r', "iiibiiay") <= 0) return true;
    defer _ = dbus.sd_bus_message_exit_container(m);

    var width: i32 = 0;
    var height: i32 = 0;
    var stride: i32 = 0;
    var alpha: c_int = 0;
    var bits: i32 = 0;
    var channels: i32 = 0;
    _ = dbus.sd_bus_message_read(m, "iiibii", &width, &height, &stride, &alpha, &bits, &channels);
    var data: ?[*]const u8 = null;
    var size: usize = 0;
    _ = dbus.sd_bus_message_read_array(m, 'y', &data, &size);
    const bytes = data orelse return true;
    if (width <= 0 or height <= 0 or stride <= 0 or bits != 8) return true;
    if (shrunk(h.a, bytes[0..size], @intCast(width), @intCast(height), @intCast(stride), channels)) |d| h.to.drawn = d;
    return true;
}

/// Null when the sizes an app claims don't fit what it sent.
fn shrunk(a: std.mem.Allocator, bytes: []const u8, w: usize, h: usize, stride: usize, channels: i32) ?Drawn {
    if (channels != 3 and channels != 4) return null;
    const row = w * @as(usize, @intCast(channels));
    if (stride < row or bytes.len < stride * (h - 1) + row) return null;

    const longest = @max(w, h, MAX_SIDE);
    const to_w = @max(1, w * MAX_SIDE / longest);
    const to_h = @max(1, h * MAX_SIDE / longest);
    const px = pixels.shrink(a, .{ .bytes = bytes, .w = w, .h = h, .stride = stride, .order = if (channels == 3) .rgb else .rgba }, to_w, to_h) catch return null;
    return .{ .w = to_w, .h = to_h, .px = px };
}

/// The app's own icon, and the picture the message brings along.
fn findPictures(a: std.mem.Allocator, new: *Message, image: []const u8, icon: []const u8) !void {
    var icons: std.ArrayList([]const u8) = .empty;
    if (new.desktop.len > 0) try icons.append(a, new.desktop);
    if (new.app.len > 0) try icons.append(a, new.app);
    for ([_][]const u8{ image, icon }) |name| {
        if (name.len == 0 or isSystemLogo(name)) continue;
        if (name[0] == '/' or std.mem.startsWith(u8, name, "file://")) {
            if (new.picture.len == 0) new.picture = try a.dupe(u8, name);
        } else try icons.append(a, try a.dupe(u8, name));
    }
    new.icons = icons.items;
}

/// A system logo says nothing about who sent the message.
fn isSystemLogo(name: []const u8) bool {
    for ([_][]const u8{ "archlinux", "distributor-logo", "/arch" }) |s| if (std.ascii.findIgnoreCase(name, s) != null) return true;
    return std.ascii.eqlIgnoreCase(name, "arch");
}

fn kindOf(words: []const u8) Kind {
    const known = [_]struct { Kind, []const []const u8 }{
        .{ .music, &.{ "spotify", "music", "now playing", "player" } },
        .{ .photo, &.{"screenshot"} },
        .{ .battery, &.{"battery"} },
        .{ .download, &.{"download"} },
        .{ .chat, &.{ "telegram", "discord", "message", "chat" } },
        .{ .terminal, &.{ "terminal", "ghostty", "kitty" } },
    };
    for (known) |k| for (k[1]) |w| if (std.ascii.findIgnoreCase(words, w) != null) return k[0];
    return .other;
}

/// Without markup, and with no more than one line break in a row.
fn plain(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    const entities = [_][2][]const u8{ .{ "&amp;", "&" }, .{ "&lt;", "<" }, .{ "&gt;", ">" }, .{ "&quot;", "\"" }, .{ "&apos;", "'" }, .{ "&#39;", "'" }, .{ "&nbsp;", " " } };
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    next: while (i < s.len) {
        const rest = s[i..];
        for (entities) |e| if (std.mem.startsWith(u8, rest, e[0])) {
            try out.appendSlice(a, e[1]);
            i += e[0].len;
            continue :next;
        };

        // A tag is "<" and a letter, up to ">"; a lone "<" is just that.
        const name: usize = if (std.mem.startsWith(u8, rest, "</")) 2 else 1;
        var line_break = rest[0] == '\n';
        var used: usize = 1;
        if (rest[0] == '<' and rest.len > name and std.ascii.isAlphabetic(rest[name])) {
            if (std.mem.indexOfAnyPos(u8, rest, 1, "<>")) |end| if (rest[end] == '>') {
                used = end + 1;
                line_break = std.ascii.startsWithIgnoreCase(rest, "<br");
                if (!line_break) {
                    i += used;
                    continue;
                }
            };
        }

        if (line_break) {
            while (out.items.len > 0 and std.ascii.isWhitespace(out.items[out.items.len - 1])) out.items.len -= 1;
            try out.append(a, '\n');
            const after = rest[used..];
            i += used + after.len - std.mem.trimStart(u8, after, " \t\r\n").len;
            continue;
        }

        // Anything that isn't UTF-8 would stop the drawing.
        const n = std.unicode.utf8ByteSequenceLength(rest[0]) catch 0;
        if (n > 0 and n <= rest.len and std.unicode.utf8ValidateSlice(rest[0..n])) {
            try out.appendSlice(a, rest[0..n]);
            i += n;
        } else i += 1;
    }
    return std.mem.trim(u8, out.items, " \t\r\n");
}

/// Puts a message in the list, in the place of the one it goes on from.
fn add(new: *Message) void {
    const a = new.arena.allocator();
    if (mpris.current()) |p| if (names(new, p)) {
        new.music = true;
        if (new.picture.len == 0 and new.drawn == null) new.picture = a.dupe(u8, p.art.text()) catch "";
    };

    const before = predecessor(new);
    if (before) |b| if (b.id != new.id and new.kind != .music and !std.mem.eql(u8, b.body, new.body)) {
        new.count = b.count + 1;
        new.earlier = join(a, b) catch &.{};
    };
    if (reading) new.unread = false;

    list.insert(gpa, 0, new) catch return drop(new);
    arrived(new, before);
    if (before) |b| takeOut(b);
    while (list.items.len > KEEP) takeOut(list.items[KEEP]);
    touched();
}

/// Whether a message is about the song of this player.
pub fn names(m: *const Message, p: *const mpris.Player) bool {
    const song = p.title.text();
    return song.len > 0 and (std.mem.indexOf(u8, m.title, song) != null or std.mem.indexOf(u8, m.body, song) != null);
}

/// The message this one updates, or the last of the same person.
fn predecessor(new: *Message) ?*Message {
    for (list.items) |m| if (m.id == new.id) return m;
    if (new.critical) return null;
    for (list.items) |m| {
        if (std.mem.eql(u8, m.app, new.app) and std.mem.eql(u8, m.title, new.title) and new.at - m.at < SAME_CHAT) return m;
    }
    return null;
}

/// The two texts before the new one.
fn join(a: std.mem.Allocator, before: *Message) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (before.earlier.len > 0) try out.append(a, try a.dupe(u8, before.earlier[before.earlier.len - 1]));
    if (before.body.len > 0) try out.append(a, try a.dupe(u8, before.body));
    return out.items;
}

// ---- kept over a restart ----

/// What is kept of a message, a line of JSON each. Pictures that were sent as
/// pixels aren't.
const Kept = struct {
    id: u32,
    app: []const u8 = "",
    desktop: []const u8 = "",
    title: []const u8 = "",
    body: []const u8 = "",
    earlier: []const []const u8 = &.{},
    count: u32 = 1,
    icons: []const []const u8 = &.{},
    picture: []const u8 = "",
    kind: Kind = .other,
    /// The app may still be listening for them.
    actions: []const Action = &.{},
    opens: bool = false,
    critical: bool = false,
    music: bool = false,
    unread: bool = true,
    at: i64 = 0,
};

var dirty = false;
var saved_at: i64 = 0;

/// The list is different.
fn touched() void {
    dirty = true;
    changed();
}

/// Writes the list down before the loop sleeps, but while messages pour in only
/// every so often. For `loop.beforeSleep`.
fn keep(ms: i64) i64 {
    if (!dirty) return loop.NEVER;
    if (ms - saved_at < SAVE_MS) return saved_at + SAVE_MS - ms;
    dirty = false;
    saved_at = ms;
    save() catch |err| std.log.err("can't keep the messages: {t}", .{err});
    return loop.NEVER;
}

/// One file for each session, readable by nobody else.
fn keptPath(buf: []u8, end: []const u8) ?[*:0]const u8 {
    const dir = c.getenv("XDG_RUNTIME_DIR") orelse return null;
    const display = std.fs.path.basename(std.mem.span(c.getenv("WAYLAND_DISPLAY") orelse return null));
    return std.mem.printSentinel(buf, "{s}/corner-messages-{s}{s}", .{ dir, display, end }, 0) catch null;
}

fn save() !void {
    var pb: [256]u8 = undefined;
    var nb: [256]u8 = undefined;
    const file = keptPath(&pb, "") orelse return;
    const new = keptPath(&nb, ".new") orelse return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const bytes = try encode(arena.allocator());

    const fd = c.open(new, O_WRONLY_CREAT_TRUNC | c.O_CLOEXEC, @as(c_uint, 0o600));
    if (fd < 0) return error.Open;
    var done: usize = 0;
    while (done < bytes.len) {
        const n = c.write(fd, bytes.ptr + done, bytes.len - done);
        if (n <= 0) break;
        done += @intCast(n);
    }
    _ = c.close(fd);
    if (done != bytes.len or rename(new, file) != 0) return error.Write;
}

fn encode(a: std.mem.Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (list.items) |m| if (!m.own) {
        var k: Kept = undefined;
        inline for (comptime std.meta.fieldNames(Kept)) |name| @field(k, name) = @field(m, name);
        try out.appendSlice(a, try std.json.Stringify.valueAlloc(a, k, .{}));
        try out.append(a, '\n');
    };
    return out.items;
}

fn load() void {
    var pb: [256]u8 = undefined;
    // Not waiting for whatever else might be lying there under that name.
    const fd = c.open(keptPath(&pb, "") orelse return, c.O_RDONLY | c.O_NONBLOCK | c.O_CLOEXEC);
    if (fd < 0) return;
    defer _ = c.close(fd);

    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(gpa);
    var buf: [16 * 1024]u8 = undefined;
    while (all.items.len < 8 << 20) {
        const n = c.read(fd, &buf, buf.len);
        if (n <= 0) break;
        all.appendSlice(gpa, buf[0..@intCast(n)]) catch return;
    }
    restore(all.items);
}

/// Takes back what an earlier shell kept, without a popup or a sound. `bytes`
/// can be anything: a line that isn't a message is left out.
fn restore(bytes: []const u8) void {
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (list.items.len == KEEP) break;
        bring(line) catch |err| std.log.warn("a kept message is left out: {t}", .{err});
    }
}

fn bring(line: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const k = try std.json.parseFromSliceLeaky(Kept, a, line, .{ .allocate = .alloc_always, .ignore_unknown_fields = true });
    if (k.id == 0 or byId(k.id) != null) return error.Id;

    const m = try a.create(Message);
    m.* = .{ .arena = undefined, .id = k.id };
    inline for (comptime std.meta.fieldNames(Kept)) |name| @field(m, name) = @field(k, name);

    // A list of numbers parses as a string too, and it need not be text.
    for ([_][]const u8{ m.app, m.title, m.body }) |str| if (!std.unicode.utf8ValidateSlice(str)) return error.Text;
    for (m.earlier) |str| if (!std.unicode.utf8ValidateSlice(str)) return error.Text;
    for (m.actions) |each| if (!std.unicode.utf8ValidateSlice(each.label)) return error.Text;
    // Kept sane: they're added to and subtracted from.
    m.count = std.math.clamp(m.count, 1, 9999);
    m.at = std.math.clamp(m.at, 0, c.time(null));
    m.earlier = m.earlier[m.earlier.len -| 2..];
    m.actions = m.actions[0..@min(m.actions.len, 3)];

    m.arena = arena;
    try list.append(gpa, m);
    next_id = @max(next_id, m.id); // new ones don't get the same
}

const introspection: [*:0]const u8 =
    \\<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
    \\<node>
    \\ <interface name="org.freedesktop.Notifications">
    \\  <method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/><arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
    \\  <method name="CloseNotification"><arg type="u" direction="in"/></method>
    \\  <method name="GetCapabilities"><arg type="as" direction="out"/></method>
    \\  <method name="GetServerInformation"><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/></method>
    \\  <signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
    \\  <signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
    \\ </interface>
    \\</node>
;

test "markup, entities and line breaks" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_][2][]const u8{
        .{ "<b>Hi</b> &amp; <a href=\"x\">you</a>", "Hi & you" },
        .{ "a &lt;b&gt; 1 < 2 <3", "a <b> 1 < 2 <3" },
        .{ " one <br/>\n\n  two ", "one\ntwo" },
        .{ "ሰላም \xff ok", "ሰላም  ok" },
        .{ "cut <b", "cut <b" },
    };
    for (cases) |k| try std.testing.expectEqualStrings(k[1], try plain(arena.allocator(), k[0]));
}

fn testMessage(id: u32, app: []const u8, title: []const u8, body: []const u8) !*Message {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const m = try arena.allocator().create(Message);
    m.* = .{ .arena = undefined, .id = id, .at = 1000 };
    try fill(arena.allocator(), m, app, title, body);
    m.arena = arena;
    return m;
}

test "messages of one person join, others and critical ones don't, 50 stay" {
    defer {
        while (list.items.len > 0) remove(list.items[0]);
        list.clearAndFree(gpa);
    }
    for ([_][]const u8{ "one", "two", "three", "four" }, 1..) |body, i| add(try testMessage(@intCast(i), "Telegram", "Abel", body));
    try std.testing.expectEqual(1, list.items.len);
    const m = list.items[0];
    try std.testing.expectEqual(4, m.count);
    try std.testing.expectEqualStrings("four", m.body);
    try std.testing.expectEqual(2, m.earlier.len);
    try std.testing.expectEqualStrings("two", m.earlier[0]);
    try std.testing.expectEqualStrings("three", m.earlier[1]);

    const urgent = try testMessage(9, "Telegram", "Abel", "now!");
    urgent.critical = true;
    add(urgent);
    try std.testing.expectEqual(2, list.items.len);

    // The same id is an update, not one more.
    add(try testMessage(9, "Telegram", "Abel", "never mind"));
    try std.testing.expectEqual(2, list.items.len);
    try std.testing.expectEqual(1, list.items[0].count);

    for (0..60) |i| {
        var title: [8]u8 = undefined;
        add(try testMessage(@intCast(100 + i), "App", try std.fmt.bufPrint(&title, "n{d}", .{i}), "x"));
    }
    try std.testing.expectEqual(50, list.items.len);
    try std.testing.expectEqual(50, unread());
}

test "the list is kept over a restart, and a broken line loses only its message" {
    std.testing.log_level = .err; // the broken lines below are warned about
    defer {
        while (list.items.len > 0) remove(list.items[0]);
        list.clearAndFree(gpa);
    }
    next_id = 0;
    const m = try testMessage(7, "Chat", "Abel", "hi \"there\"\nሰላም");
    m.actions = &.{.{ .key = "yes", .label = "Yes" }};
    add(m);
    markRead();
    _ = try tell(8, "Your settings weren't applied", "line 3");

    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const bytes = try encode(arena.allocator());
    while (list.items.len > 0) remove(list.items[0]);
    restore(bytes);
    try std.testing.expectEqual(1, list.items.len); // the shell's own isn't kept
    const back = list.items[0];
    try std.testing.expectEqualStrings("hi \"there\"\nሰላም", back.body);
    try std.testing.expectEqualStrings("yes", back.actions[0].key);
    try std.testing.expect(!back.unread);
    try std.testing.expect(next_id >= 7);
    restore(bytes);
    try std.testing.expectEqual(1, list.items.len); // no id twice

    while (list.items.len > 0) remove(list.items[0]);
    restore("{\"id\":0}\n{\"id\":3,\"title\":[255]}\nnot json\n\x00\xff\n{\"id\":4,\"title\":\"ok\",\"count\":4294967295,\"at\":-9223372036854775808,\"new\":[1]}\n{\"id\":");
    try std.testing.expectEqual(1, list.items.len);
    try std.testing.expectEqualStrings("ok", list.items[0].title);
    try std.testing.expectEqual(9999, list.items[0].count);
    try std.testing.expectEqual(0, list.items[0].at);
}

test "pixels an app sends are only read when their sizes add up" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const bytes: [4 * 4 * 4]u8 = @splat(255);
    try std.testing.expect(shrunk(arena.allocator(), &bytes, 4, 4, 16, 4) != null);
    try std.testing.expect(shrunk(arena.allocator(), &bytes, 4, 5, 16, 4) == null);
    try std.testing.expect(shrunk(arena.allocator(), &bytes, 40, 1, 16, 4) == null);
    try std.testing.expect(shrunk(arena.allocator(), &bytes, 4, 4, 16, 2) == null);
}
