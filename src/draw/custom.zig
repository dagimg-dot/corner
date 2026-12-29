//! The person's own font and icons, in place of the built-in ones. They're found
//! and read in the background: until then, and when that fails, what was there
//! shows. So a bad font or picture can't stop anything, least of all the lock.
const std = @import("std");
const platform = @import("platform");
const config = platform.config;
const job = platform.job;
const loop = platform.loop;
const icons = @import("icons.zig");
const pics = @import("pics.zig");
const text = @import("text.zig");

const Icon = icons.Icon;

/// Called when the text or the icons look different, or something can't be used.
pub var changed: *const fn () void = loop.nothing;
/// Why the font, or one of the pictures, isn't used; null when all is well.
pub var font_problem: ?[]const u8 = null;
pub var icon_problem: ?[]const u8 = null;

var font_buf: [300]u8 = undefined;
var icon_buf: [300]u8 = undefined;

/// Takes what the settings say. Again after each change.
pub fn apply() void {
    if (text.fonts.icon_style != config.now.icons) {
        text.fonts.icon_style = config.now.icons;
        text.fonts.forget();
    }
    findFont();
}

// ---- the font ----

/// Which search is the newest; an older one's answer doesn't count.
var search: usize = 0;
var asked_buf: [128]u8 = undefined;
var asked: []const u8 = "Geist";

/// Prints the family, the number in the file and the file, for each weight.
const find =
    \\for weight in 80 100 180; do
    \\    timeout 5 fc-match -f '%{family}\n%{index}\n%{file}\n' ":family=$1:weight=$weight:slant=0:variable=false" || exit 1
    \\done
;

fn findFont() void {
    const name = config.now.font;
    if (font_problem == null and std.mem.eql(u8, name, asked)) return;
    search += 1;
    font_problem = null;
    asked = std.mem.print(&asked_buf, "{s}", .{name}) catch return refuse("The font's name is too long.", .{});

    if (std.ascii.eqlIgnoreCase(name, "Geist")) return text.fonts.use(null) catch unreachable; // it's built in
    _ = job.run(&.{ "sh", "-c", find, "font", asked }, "", found, search);
}

fn found(which: usize, ok: bool, out: []const u8) void {
    if (which != search) return;
    defer changed();
    if (!ok) return refuse("Fonts can't be looked up: fc-match doesn't work.", .{});

    var buf: [3][1024]u8 = undefined;
    const files = read(out, asked, &buf) orelse return refuse("There is no font called \"{s}\" on this computer.", .{asked});
    text.fonts.use(files) catch |err| switch (err) {
        error.Unreadable => refuse("The font \"{s}\" can't be read.", .{asked}),
        error.NoLetters => refuse("The font \"{s}\" has no Latin letters.", .{asked}),
    };
}

fn refuse(comptime why: []const u8, values: anytype) void {
    font_problem = std.mem.print(&font_buf, why, values) catch "The font can't be used.";
    std.log.err("{s}", .{font_problem.?});
}

/// The files in what `find` printed; null when they're of another font, which
/// is what it answers for a name it doesn't know.
fn read(out: []const u8, name: []const u8, buf: *[3][1024]u8) ?[3]text.File {
    var lines = std.mem.splitScalar(u8, out, '\n');
    var files: [3]text.File = undefined;
    for (&files, buf) |*file, *path| {
        var names = std.mem.splitScalar(u8, lines.next() orelse return null, ',');
        while (!std.ascii.eqlIgnoreCase(names.next() orelse return null, name)) {}
        const index = std.fmt.parseInt(c_long, lines.next() orelse return null, 10) catch return null;
        file.* = .{ .path = std.mem.printSentinel(path, "{s}", .{lines.next() orelse return null}, 0) catch return null, .index = index };
    }
    return files;
}

test "a font counts only when it's the one that was asked for" {
    var buf: [3][1024]u8 = undefined;
    const out = "Noto Sans CJK JP,Noto Sans CJK JP Medium\n0\n/a.ttc\nNoto Sans CJK JP\n65536\n/b c.ttc\nNoto Sans CJK JP\n65536\n/b c.ttc\n";
    const files = read(out, "noto sans cjk jp", &buf).?;
    try std.testing.expectEqualStrings("/a.ttc", files[0].path);
    try std.testing.expectEqualStrings("/b c.ttc", files[2].path);
    try std.testing.expectEqual(65536, files[2].index);

    for ([_][]const u8{ "Noto Sans", "", "Inter" }) |other| try std.testing.expectEqual(null, read(out, other, &buf));
    try std.testing.expectEqual(null, read("Inter\n0\n/a.ttf\n", "Inter", &buf));
    try std.testing.expectEqual(null, read("", "Inter", &buf));
}

// ---- the icons ----

const Kind = enum { svg, png };
const Mask = [icons.LARGE * icons.LARGE]u8;

/// The pictures still to read, one after another so that many don't slow everything down.
var waiting: std.EnumArray(Icon, ?Kind) = .initFill(null);
var reading: ?Icon = null;
/// The folder changed while one was being read.
var stale = false;
var masks: std.EnumArray(Icon, Mask) = .initUndefined();

/// Looks through the folder. Again after each change in it.
pub fn readIcons() void {
    if (reading != null) {
        stale = true;
        return;
    }
    icon_problem = null;
    waiting = .initFill(null);

    var pb: [256]u8 = undefined;
    if (config.iconPath(&pb, "")) |path| if (std.c.opendir(path)) |folder| {
        defer _ = std.c.closedir(folder);
        while (std.c.readdir(folder)) |entry| wait(std.mem.span(@as([*:0]const u8, @ptrCast(&entry.name))));
    };

    for (std.enums.values(Icon)) |which| if (waiting.get(which) == null) text.fonts.own_icons.set(which, null);
    next();
}

fn wait(name: []const u8) void {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return;
    const kind = std.meta.stringToEnum(Kind, name[dot + 1 ..]) orelse return;
    if (dot == 0 or name[0] == '.') return; // an editor's
    const which = std.meta.stringToEnum(Icon, name[0..dot]) orelse return complain("{s}: no icon has this name.", .{name});
    if (waiting.get(which) != .svg) waiting.set(which, kind); // a drawing is sharper
}

fn next() void {
    for (std.enums.values(Icon)) |which| {
        const kind = waiting.get(which) orelse continue;
        waiting.set(which, null);

        var nb: [64]u8 = undefined;
        var pb: [256]u8 = undefined;
        const name = std.mem.print(&nb, "{t}.{t}", .{ which, kind }) catch unreachable;
        const path = config.iconPath(&pb, name) orelse continue;
        reading = which;
        _ = job.run(&.{ "sh", "-c", pics.script, "icon", std.fmt.comptimePrint("{d}x{d}", .{ icons.LARGE, icons.LARGE }), "contain", path }, "", came, 0);
        return;
    }
    text.fonts.forget();
    changed();
}

fn came(_: usize, _: bool, bgra: []const u8) void {
    const which = reading.?;
    reading = null;
    if (stale) {
        stale = false;
        return readIcons();
    }

    const mask = masks.getPtr(which);
    if (bgra.len == mask.len * 4) {
        for (mask, 0..) |*to, i| to.* = bgra[i * 4 + 3];
        text.fonts.own_icons.set(which, mask);
    } else {
        text.fonts.own_icons.set(which, null);
        complain("{t}: this picture can't be read.", .{which});
    }
    next();
}

fn complain(comptime why: []const u8, values: anytype) void {
    icon_problem = std.mem.print(&icon_buf, why, values) catch "One of the pictures can't be used.";
    std.log.err("icons: {s}", .{icon_problem.?});
}

test "files are told apart by name, and a drawing wins over a picture" {
    defer waiting = .initFill(null);
    defer icon_problem = null;
    for ([_][]const u8{ "bell.svg", "bell.png", "sun.png", ".moon.svg.swp", ".svg", "notes.txt", "README" }) |name| wait(name);
    try std.testing.expectEqual(.svg, waiting.get(.bell));
    try std.testing.expectEqual(.png, waiting.get(.sun));
    try std.testing.expectEqual(null, waiting.get(.moon));
    try std.testing.expectEqual(null, icon_problem);
}
