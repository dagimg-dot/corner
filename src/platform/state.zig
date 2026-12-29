//! What the shell remembers between logins, one "key value" per line in
//! ~/.local/state/corner/state: "wallpaper:eDP-1 /path", "location 9.0 38.7",
//! "night auto".
const std = @import("std");
const c = @import("c.zig");

const gpa = std.heap.c_allocator;

extern fn rename(from: [*:0]const u8, to: [*:0]const u8) c_int;

const O_WRONLY_CREAT_TRUNC = 0o1 | 0o100 | 0o1000;

var text: []u8 = "";

pub fn load() void {
    var pb: [256]u8 = undefined;
    var buf: [8192]u8 = undefined;
    const all = c.readSmall(path(&pb, "") orelse return, &buf) orelse return;
    text = gpa.dupe(u8, all) catch "";
}

pub fn get(key: []const u8) ?[]const u8 {
    return find(text, key);
}

fn find(all: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, all, '\n');
    while (lines.next()) |line| {
        if (line.len > key.len and line[key.len] == ' ' and std.mem.startsWith(u8, line, key)) return line[key.len + 1 ..];
    }
    return null;
}

/// Changes one line and saves; the old file stays whole if that fails.
pub fn set(key: []const u8, value: []const u8) void {
    const next = with(text, key, value) catch return;
    gpa.free(text);
    text = next;

    save() catch |err| std.log.err("can't save the shell's state: {t}", .{err});
}

fn with(all: []const u8, key: []const u8, value: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, all, '\n');
    while (lines.next()) |line| {
        if (find(line, key) == null) try out.print(gpa, "{s}\n", .{line});
    }
    try out.print(gpa, "{s} {s}\n", .{ key, value });
    return out.toOwnedSlice(gpa);
}

fn save() !void {
    var pb: [256]u8 = undefined;
    var nb: [256]u8 = undefined;
    const file = path(&pb, "") orelse return error.NoHome;
    const new = path(&nb, ".new") orelse return error.NoHome;

    const slash = std.mem.lastIndexOfScalar(u8, std.mem.span(file), '/').?;
    var dir: [256]u8 = undefined;
    _ = c.mkdir(try std.mem.printSentinel(&dir, "{s}", .{file[0..slash]}, 0), 0o700);

    const fd = c.open(new, O_WRONLY_CREAT_TRUNC | c.O_CLOEXEC, @as(c_uint, 0o600));
    if (fd < 0) return error.Open;
    const n = c.write(fd, text.ptr, text.len);
    _ = c.close(fd);
    if (n != text.len or rename(new, file) != 0) return error.Write;
}

fn path(buf: []u8, end: []const u8) ?[*:0]const u8 {
    const home = c.getenv("HOME") orelse return null;
    return std.mem.printSentinel(buf, "{s}/.local/state/corner/state{s}", .{ home, end }, 0) catch null;
}

test "a line is found whole, replaced, and the others stay" {
    const all = "wallpaper /a b.png\nwallpaper:eDP-1 /c.png\nnight off\n";
    try std.testing.expectEqualStrings("/a b.png", find(all, "wallpaper").?);
    try std.testing.expectEqualStrings("/c.png", find(all, "wallpaper:eDP-1").?);
    try std.testing.expectEqual(null, find(all, "nigh"));

    const next = try with(all, "wallpaper:eDP-1", "/d.png");
    defer gpa.free(next);
    try std.testing.expectEqualStrings("wallpaper /a b.png\nnight off\nwallpaper:eDP-1 /d.png\n", next);
}
