//! The clock in glass: the date, the time below it and the Ethiopian date below
//! that, laid out like the login screen's.
const std = @import("std");
const canvas = @import("draw").canvas;
const text = @import("draw").text;
const glass = @import("glass.zig");

/// The box it needs, in points of a 945 points high screen.
pub const WIDTH = 440;
pub const HEIGHT = 216;
/// Where the top of that box belongs.
pub const TOP = 70;

const Line = struct {
    str: []const u8,
    size: f32,
    /// The middle of its capitals, from the top of the box.
    middle: f32,
    light: f32 = 0.29,
    rim: f32 = 0.7,
    thick: f32 = 7,
    shade: f32 = 0.32,
    rounding: f32 = 0,
    spacing: f32 = 0,
};

/// Small text needs far more light than the digits to stay readable.
fn small(str: []const u8, size: f32, middle: f32) Line {
    return .{ .str = str, .size = size, .middle = middle, .light = 0.62, .rim = 0, .thick = 0, .shade = 0.19 };
}

/// Draws it for a box of `w` x `h` pixels at (x, y) on the screen, around `center` in that box.
pub fn bake(gpa: std.mem.Allocator, back: glass.Back, pt: f32, x: f32, y: f32, w: usize, h: usize, center: f32, date: []const u8, time: []const u8, ethiopian: []const u8) !glass.Letters {
    const all = try gpa.alloc(u32, w * h);
    errdefer gpa.free(all);
    @memset(all, 0);
    var cv = canvas.Canvas.init(all, w, h);
    var rims: std.ArrayList(glass.Rim) = .empty;
    defer rims.deinit(gpa);

    const lines = [_]Line{
        small(date, 23, 30),
        .{ .str = time, .size = 118, .middle = 109, .rounding = 2, .spacing = -0.012 },
        small(ethiopian, 16, 185),
    };
    for (lines) |line| {
        const size = line.size * pt;
        const pad = glass.PAD * pt;
        const width = write(null, size, 0, 0, line) + 2 * pad;
        const lw = @min(@as(usize, @intFromFloat(@ceil(width))), w);
        const lh = @min(@as(usize, @intFromFloat(@ceil(size * 0.9 + 2 * pad))), h);
        const top = @as(usize, @intFromFloat(@round(@max(line.middle * pt - @as(f32, @floatFromInt(lh)) / 2, 0))));

        const drawn = try gpa.alloc(u32, lw * lh);
        defer gpa.free(drawn);
        @memset(drawn, 0);
        var ink = canvas.Canvas.init(drawn, lw, lh);
        _ = write(&ink, size, pad, @as(f32, @floatFromInt(lh)) / 2, line);
        const mask = try gpa.alloc(u8, drawn.len);
        defer gpa.free(mask);
        for (mask, drawn) |*to, px| to.* = @intCast(px >> 24);
        const left: usize = @intFromFloat(std.math.clamp(@round(center - inkMiddle(mask, lw)), 0, @as(f32, @floatFromInt(w - lw))));

        const fx: f32 = @floatFromInt(left);
        const fy: f32 = @floatFromInt(top);
        const sheet: glass.Glass = .{ .back = back, .pt = pt, .x = x + fx, .y = y + fy, .light = line.light, .rim = line.rim, .thick = line.thick * pt, .shade = line.shade, .bevel = 4.5 * pt };
        var letters = try glass.letters(gpa, &sheet, mask, lw, lh, line.rounding * pt);
        defer letters.deinit(gpa);

        cv.image(.{ .w = lw, .h = lh, .px = letters.base }, .{ .x = fx, .y = fy, .w = @floatFromInt(lw), .h = @floatFromInt(lh) }, 0);
        for (letters.rims) |r| {
            const at = (r.at / lw + top) * w + r.at % lw + left;
            if (at < all.len) try rims.append(gpa, .{ .at = @intCast(at), .outward = r.outward, .line = r.line });
        }
    }
    return .{ .base = all, .rims = try rims.toOwnedSlice(gpa) };
}

/// Halfway between the first and the last column with something in it.
fn inkMiddle(mask: []const u8, w: usize) f32 {
    var first = w;
    var end: usize = 0;
    for (mask, 0..) |m, i| if (m > 100) {
        first = @min(first, i % w);
        end = @max(end, i % w + 1);
    };
    return @as(f32, @floatFromInt(if (end == 0) w else first + end)) / 2;
}

test "a line is centered by its ink" {
    try std.testing.expectEqual(3, inkMiddle(&.{ 0, 0, 0, 255, 0, 0, 0, 0, 255, 0, 0, 0 }, 6));
    try std.testing.expectEqual(2, inkMiddle(&.{ 0, 0, 0, 0 }, 4));
}

/// Writes letter by letter, for the spacing; only measures without a canvas.
fn write(cv: ?*canvas.Canvas, size: f32, from: f32, middle: f32, line: Line) f32 {
    var x = from;
    var it = (std.unicode.Utf8View.init(line.str) catch return x).iterator();
    while (it.nextCodepointSlice()) |letter| {
        x = if (cv) |to| text.fonts.drawMid(to, .display, size, x, middle, letter, .hex(0xffffff), false) else x + text.fonts.width(.display, size, letter, false);
        x += line.spacing * size;
    }
    return x;
}
