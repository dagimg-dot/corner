//! What the person chose, from ~/.config/corner/config.zon. Only they write it;
//! `config.zon` beside this file explains it. A mistake in it changes nothing:
//! what was there before stays, and `problem` says what's wrong.
const std = @import("std");
const c = @import("c.zig");
const loop = @import("loop.zig");

const gpa = std.heap.c_allocator;

pub const Piece = enum { clock, music, workspaces, pinned, tray, system, bluetooth, wifi, sound, battery, messages };

pub const Theme = enum { sky_ember, vesper };

pub const Icons = enum { two_tone, outline };

/// The file that explains every setting.
pub const explained = @embedFile("config.zon");

pub const Config = struct {
    theme: Theme = .sky_ember,
    /// Null keeps the theme's own.
    primary: ?[]const u8 = null,
    secondary: ?[]const u8 = null,

    /// "Geist" is the built-in one.
    font: []const u8 = "Geist",
    icons: Icons = .two_tone,

    left: []const Piece = &.{ .clock, .music },
    center: []const Piece = &.{.workspaces},
    right: []const Piece = &.{ .pinned, .tray, .system, .bluetooth, .wifi, .sound, .battery, .messages },

    pinned_app: []const u8 = "gize",
    clock_24h: bool = false,

    /// Whether the bar has this piece.
    pub fn has(self: *const Config, piece: Piece) bool {
        return self.count(piece) > 0;
    }

    fn count(self: *const Config, piece: Piece) usize {
        var n: usize = 0;
        for ([_][]const Piece{ self.left, self.center, self.right }) |side| n += std.mem.countScalar(Piece, side, piece);
        return n;
    }
};

pub var now: Config = .{};
/// Why the file isn't followed; null when it is.
pub var problem: ?[]const u8 = null;
/// Called when `now` or `problem` is different.
pub var changed: *const fn () void = loop.nothing;
/// Called when a file in the icons' folder is different.
pub var icons_changed: *const fn () void = loop.nothing;

/// What `now` points into.
var kept: std.heap.ArenaAllocator = .init(gpa);
var problem_buf: [600]u8 = undefined;
/// The file as it was read last.
var text: ?[:0]u8 = null;

var watcher: c_int = -1;
/// What `watcher` calls the icons' folder.
var icons_watch: c_int = -1;
/// When to read it again, in ms.
var due: ?i64 = null;
var icons_due: ?i64 = null;

/// Reads the file. Returns whether it's different from last time.
pub fn load() bool {
    var pb: [256]u8 = undefined;
    var buf: [16384]u8 = undefined;
    const all: []const u8 = if (path(&pb)) |p| c.readSmall(p, &buf) orelse "" else "";
    if (text) |t| if (std.mem.eql(u8, t, all)) return false;

    const copy = gpa.dupeSentinel(u8, all, 0) catch return false;
    if (text) |t| gpa.free(t);
    text = copy;

    var arena: std.heap.ArenaAllocator = .init(gpa);
    var why: std.Io.Writer = .fixed(&problem_buf);
    if (parse(arena.allocator(), copy, &why)) |next| {
        kept.deinit();
        kept = arena;
        now = next;
        problem = null;
    } else |_| {
        arena.deinit();
        problem = why.buffered();
        std.log.err("{s}: {s}", .{ if (path(&pb)) |p| std.mem.span(p) else "config", why.buffered() });
    }
    return true;
}

/// Reads it again whenever it's saved, from now on.
pub fn follow() !void {
    watcher = c.inotify_init1(c.O_NONBLOCK | c.O_CLOEXEC);
    if (watcher < 0) return error.Inotify;
    watchFolders();
    try loop.watch(watcher, saved);
    try loop.beforeSleep(tick);

    // A mistake that was there at the start is told once there's a screen for it.
    if (problem == null) return;
    if (text) |t| gpa.free(t);
    text = null;
    due = c.monoMs() + 1000;
}

fn saved(fd: c_int) void {
    const soon = c.monoMs() + 100; // editors save in several steps
    var events: [4096]u8 align(@alignOf(c.InotifyEvent)) = undefined;
    while (true) {
        const n = c.read(fd, &events, events.len);
        if (n <= 0) return;

        var at: usize = 0;
        while (at < n) {
            const event: *const c.InotifyEvent = @ptrCast(@alignCast(events[at..].ptr));
            if (event.wd == icons_watch) icons_due = soon else due = soon;
            at += @sizeOf(c.InotifyEvent) + event.len;
        }
    }
}

fn tick(ms: i64) i64 {
    const at = @min(due orelse loop.NEVER, icons_due orelse loop.NEVER);
    if (at == loop.NEVER) return loop.NEVER;
    if (ms < at) return at - ms;
    const file = due != null;
    const icons = icons_due != null;
    due = null;
    icons_due = null;

    const folder = icons_watch;
    watchFolders(); // it may be a link to another file now
    if (file and load()) changed();
    if (icons or icons_watch != folder) icons_changed();
    return loop.NEVER;
}

/// The folder it's in and, when it's a link, the one of the real file: a save
/// shows only there.
fn watchFolders() void {
    var pb: [256]u8 = undefined;
    const file = path(&pb) orelse return;
    _ = watchFolderOf(std.mem.span(file));
    var ib: [256]u8 = undefined;
    if (iconPath(&ib, "")) |folder| icons_watch = watchFolderOf(folder);

    var full: [4096]u8 = undefined;
    if (c.realpath(file, &full)) |real| _ = watchFolderOf(std.mem.span(real));
}

fn watchFolderOf(file: []const u8) c_int {
    var buf: [4096]u8 = undefined;
    const slash = std.mem.lastIndexOfScalar(u8, file, '/') orelse return -1;
    const folder = std.mem.printSentinel(&buf, "{s}", .{file[0..slash]}, 0) catch return -1;
    _ = c.mkdir(folder, 0o755); // so there's something to watch
    return c.inotify_add_watch(watcher, folder, c.IN_CLOSE_WRITE | c.IN_MOVED_FROM | c.IN_MOVED_TO | c.IN_CREATE | c.IN_DELETE);
}

fn path(buf: []u8) ?[*:0]const u8 {
    const home = c.getenv("HOME") orelse return null;
    return std.mem.printSentinel(buf, "{s}/.config/corner/config.zon", .{home}, 0) catch null;
}

/// Where a picture that replaces an icon is; the folder itself for "".
pub fn iconPath(buf: []u8, name: []const u8) ?[:0]const u8 {
    const home = c.getenv("HOME") orelse return null;
    return std.mem.printSentinel(buf, "{s}/.config/corner/icons/{s}", .{ home, name }, 0) catch null;
}

/// Says in `why` what's wrong when it fails.
fn parse(arena: std.mem.Allocator, source: [:0]const u8, why: *std.Io.Writer) !Config {
    if (std.mem.trim(u8, source, " \t\r\n").len == 0) return .{};

    var wrong: std.zon.parse.Diagnostics = undefined;
    const read = std.zon.parse.fromSlice(Config, .{ .gpa = gpa, .arena = arena, .source = source, .diagnostics = &wrong }) catch |err| {
        if (err == error.ParseZon and wrong.errors.len > 0) {
            const first = wrong.errors[0];
            const unknown = "unexpected enum literal "; // a programmer's word for a name
            const msg = first.msg;
            why.print("Line {d}: ", .{first.loc.line + 1}) catch {};
            if (std.mem.startsWith(u8, msg, unknown)) why.print("there is no {s}", .{msg[unknown.len..]}) catch {} else why.print("{s}", .{msg}) catch {};
            for (first.notes) |note| why.print("\n{s}", .{note.msg}) catch {};
        }
        return err;
    };

    for ([_]?[]const u8{ read.primary, read.secondary }) |own| if (own) |each| if (color(each) == null) {
        why.print("\"{s}\" isn't a colour. They look like \"#8ab8ff\".", .{each}) catch {};
        return error.Color;
    };
    for (std.enums.values(Piece)) |piece| if (read.count(piece) > 1) {
        why.print("The bar has {t} more than once.", .{piece}) catch {};
        return error.Twice;
    };
    return read;
}

/// The number in "#rrggbb".
pub fn color(str: []const u8) ?u24 {
    if (str.len != 7 or str[0] != '#') return null;
    for (str[1..]) |ch| if (!std.ascii.isHex(ch)) return null;
    return std.fmt.parseInt(u24, str[1..], 16) catch null;
}

test "the explained file says what applies without one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var buf: [600]u8 = undefined;
    var why: std.Io.Writer = .fixed(&buf);
    try std.testing.expectEqualDeep(Config{}, try parse(arena.allocator(), explained, &why));
    try std.testing.expectEqualDeep(Config{}, try parse(arena.allocator(), " \n", &why));
}

test "one line changes one thing, and mistakes say where they are" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var buf: [600]u8 = undefined;
    var why: std.Io.Writer = .fixed(&buf);

    const one = try parse(arena.allocator(), ".{ .right = .{.battery} }", &why);
    try std.testing.expectEqualSlices(Piece, &.{.battery}, one.right);
    try std.testing.expectEqualSlices(Piece, &.{ .clock, .music }, one.left);
    try std.testing.expect(one.has(.battery) and !one.has(.bluetooth));

    for ([_]struct { [:0]const u8, []const u8 }{
        .{ ".{\n    .right = .{.bluetoth},\n}", "Line 2: there is no 'bluetoth'" },
        .{ ".{\n    .primry = \"#8ab8ff\",\n}", "Line 2: unexpected field 'primry'" },
        .{ ".{\n    .primary = \"#8ab8ff\"\n    .clock_24h = true,\n}", "Line " },
        .{ ".{ .primary = \"blue\" }", "\"blue\" isn't a colour" },
        .{ ".{ .secondary = \"#12345g\" }", "\"#12345g\" isn't a colour" },
        .{ ".{ .left = .{.battery} }", "The bar has battery more than once" },
    }) |case| {
        why.end = 0;
        try std.testing.expect(std.meta.isError(parse(arena.allocator(), case[0], &why)));
        try std.testing.expectStringStartsWith(why.buffered(), case[1]);
    }
}
