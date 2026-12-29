//! Pixels as everything here keeps them: 32 bits, blue in the lowest byte,
//! alpha in the highest, colours already multiplied by alpha.
const std = @import("std");

/// Blue, green, red and alpha to a pixel.
pub fn premultiply(bgra: [4]u8) u32 {
    const a: u32 = bgra[3];
    var out = a << 24;
    for (bgra[0..3], 0..) |v, i| out |= (v * a + 127) / 255 << @intCast(8 * i);
    return out;
}

pub const Source = struct {
    bytes: []const u8,
    w: usize,
    h: usize,
    /// Bytes from one row to the next.
    stride: usize,
    order: enum { bgra_premultiplied, rgba, rgb },
};

/// Averages a picture down to `w` x `h`. The sizes in `src` must be right.
pub fn shrink(gpa: std.mem.Allocator, src: Source, w: usize, h: usize) ![]u32 {
    const size: usize = if (src.order == .rgb) 3 else 4;
    const out = try gpa.alloc(u32, w * h);
    for (0..h) |y| for (0..w) |x| {
        const x0 = x * src.w / w;
        const x1 = @max(x0 + 1, (x + 1) * src.w / w);
        const y0 = y * src.h / h;
        const y1 = @max(y0 + 1, (y + 1) * src.h / h);

        var sum: [4]usize = @splat(0);
        for (y0..y1) |sy| for (x0..x1) |sx| {
            for (src.bytes[sy * src.stride + sx * size ..][0..size], 0..) |b, i| sum[i] += b;
        };
        const n = (x1 - x0) * (y1 - y0);
        var v: [4]u8 = undefined;
        for (&v, sum) |*to, s| to.* = @intCast(s / n);

        out[y * w + x] = switch (src.order) {
            .bgra_premultiplied => @bitCast(v),
            .rgba => premultiply(.{ v[2], v[1], v[0], v[3] }),
            .rgb => premultiply(.{ v[2], v[1], v[0], 255 }),
        };
    };
    return out;
}

test "premultiplied pixels" {
    try std.testing.expectEqual(@as(u32, 0xff102030), premultiply(.{ 0x30, 0x20, 0x10, 0xff }));
    try std.testing.expectEqual(@as(u32, 0x80_80_00_40), premultiply(.{ 0x80, 0, 0xff, 0x80 }));
    try std.testing.expectEqual(@as(u32, 0), premultiply(.{ 9, 9, 9, 0 }));
}

test "shrinking averages, and steps over the end of each row" {
    const px = try shrink(std.testing.allocator, .{ .bytes = &.{ 10, 0, 0, 30, 0, 0, 9, 9 }, .w = 2, .h = 1, .stride = 8, .order = .rgb }, 1, 1);
    defer std.testing.allocator.free(px);
    try std.testing.expectEqual(@as(u32, 0xff140000), px[0]);
}
