//! The CPU renderer: anti-aliased shapes from signed distance fields, drawn
//! into a premultiplied ARGB8888 buffer (what wl_shm's ARGB8888 is). Every
//! coordinate is in buffer pixels; callers multiply logical points by the
//! output scale. Each shape walks only the pixels of its bounding box.
const std = @import("std");

pub const Color = struct {
    r: f32,
    g: f32,
    b: f32,
    a: f32 = 1,

    pub fn hex(v: u24) Color {
        return .{
            .r = @as(f32, @floatFromInt((v >> 16) & 0xff)) / 255,
            .g = @as(f32, @floatFromInt((v >> 8) & 0xff)) / 255,
            .b = @as(f32, @floatFromInt(v & 0xff)) / 255,
        };
    }

    fn pack(c: Color) u32 {
        const r: u32 = @intFromFloat(c.r * 255 + 0.5);
        const g: u32 = @intFromFloat(c.g * 255 + 0.5);
        const b: u32 = @intFromFloat(c.b * 255 + 0.5);
        return 0xff000000 | (r << 16) | (g << 8) | b;
    }

    pub fn alpha(c: Color, a: f32) Color {
        return .{ .r = c.r, .g = c.g, .b = c.b, .a = c.a * a };
    }

    pub fn mix(x: Color, y: Color, t: f32) Color {
        return .{ .r = x.r + (y.r - x.r) * t, .g = x.g + (y.g - x.g) * t, .b = x.b + (y.b - x.b) * t, .a = x.a + (y.a - x.a) * t };
    }
};

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn contains(r: Rect, px: f32, py: f32) bool {
        return px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h;
    }
};

pub const Circle = struct { x: f32, y: f32, r: f32 };

pub const Canvas = struct {
    px: []u32,
    w: usize,
    h: usize,
    /// Pixels outside this box (x0, y0, x1, y1) are never touched.
    clip: [4]f32,
    /// Everything is drawn this opaque: how a whole group of shapes fades.
    fade: f32 = 1,

    pub fn init(px: []u32, w: usize, h: usize) Canvas {
        return .{ .px = px, .w = w, .h = h, .clip = .{ 0, 0, @floatFromInt(w), @floatFromInt(h) } };
    }

    /// The pixel rows/columns a shape spanning x0..x1, y0..y1 may cover.
    fn span(self: *const Canvas, x0: f32, y0: f32, x1: f32, y1: f32) ?[4]usize {
        const a = @max(@floor(x0) - 1, self.clip[0]);
        const b = @max(@floor(y0) - 1, self.clip[1]);
        const c = @min(@ceil(x1) + 1, self.clip[2]);
        const d = @min(@ceil(y1) + 1, self.clip[3]);
        if (c <= a or d <= b) return null;
        return .{ @intFromFloat(a), @intFromFloat(b), @intFromFloat(c), @intFromFloat(d) };
    }

    /// Source-over of `col` at `cov` coverage onto pixel `i`.
    inline fn blend(self: *Canvas, i: usize, col: Color, cov: f32) void {
        const sa = col.a * cov * self.fade;
        if (sa <= 0.002) return;
        const d = self.px[i];
        const inv = 1 - sa;
        const da: f32 = @floatFromInt(d >> 24);
        const dr: f32 = @floatFromInt((d >> 16) & 0xff);
        const dg: f32 = @floatFromInt((d >> 8) & 0xff);
        const db: f32 = @floatFromInt(d & 0xff);
        const oa = sa * 255 + da * inv;
        const orr = col.r * sa * 255 + dr * inv;
        const og = col.g * sa * 255 + dg * inv;
        const ob = col.b * sa * 255 + db * inv;
        self.px[i] = (@as(u32, @intFromFloat(@min(oa + 0.5, 255))) << 24) |
            (@as(u32, @intFromFloat(@min(orr + 0.5, 255))) << 16) |
            (@as(u32, @intFromFloat(@min(og + 0.5, 255))) << 8) |
            @as(u32, @intFromFloat(@min(ob + 0.5, 255)));
    }

    /// A box with its own radius per corner: top-left, top-right,
    /// bottom-right, bottom-left.
    pub fn roundRect(self: *Canvas, r: Rect, radii: [4]f32, col: Color) void {
        const s = self.span(r.x, r.y, r.x + r.w, r.y + r.h) orelse return;
        const hw = r.w * 0.5;
        const hh = r.h * 0.5;
        const cx = r.x + hw;
        const cy = r.y + hh;
        const lim = @min(hw, hh);

        const widest = @min(lim, @max(radii[0], radii[1], radii[2], radii[3])) + 1;
        const beside_corners = inside(r, widest, s);
        const beside_edges = inside(r, 1, s);
        const solid = col.a * self.fade == 1;
        const full = col.pack();

        for (s[1]..s[3]) |y| {
            const py = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            const row = y * self.w;

            // Away from the corners and edges a solid box needs no maths.
            const inner = if (@abs(py) <= hh - widest) beside_edges else beside_corners;
            var x = s[0];
            while (x < s[2]) : (x += 1) {
                if (x == inner[0] and inner[1] > x and @abs(py) <= hh - 1) {
                    if (solid) {
                        @memset(self.px[row + inner[0] .. row + inner[1]], full);
                    } else for (inner[0]..inner[1]) |k| self.blend(row + k, col, 1);
                    x = inner[1];
                    if (x >= s[2]) break;
                }
                const px = @as(f32, @floatFromInt(x)) + 0.5 - cx;
                const rad = @min(lim, if (px < 0) (if (py < 0) radii[0] else radii[3]) else (if (py < 0) radii[1] else radii[2]));
                const cov = std.math.clamp(0.5 - sdBox(px, py, hw, hh, rad), 0, 1);
                if (cov > 0) self.blend(row + x, col, cov);
            }
        }
    }

    /// The columns of `s` that lie at least `by` inside the left and right of `r`.
    fn inside(r: Rect, by: f32, s: [4]usize) [2]usize {
        const from: f32 = @floatFromInt(s[0]);
        const to: f32 = @floatFromInt(s[2]);
        const x0 = std.math.clamp(@ceil(r.x + by), from, to);
        const x1 = std.math.clamp(@floor(r.x + r.w - by), x0, to);
        return .{ @intFromFloat(x0), @intFromFloat(x1) };
    }

    pub fn fillRect(self: *Canvas, r: Rect, rad: f32, col: Color) void {
        self.roundRect(r, .{ rad, rad, rad, rad }, col);
    }

    /// The first `share` (0 to 1) of a circle, clockwise from the top, with round
    /// ends. `radius` is that of the middle of the line, `w` its width.
    pub fn ring(self: *Canvas, cx: f32, cy: f32, radius: f32, w: f32, share: f32, col: Color) void {
        const out = radius + w / 2;
        const s = self.span(cx - out, cy - out, cx + out, cy + out) orelse return;
        if (share <= 0) return;
        const turn = @min(share, 1) * std.math.tau;
        const end = [2]f32{ radius * @sin(turn), -radius * @cos(turn) };

        for (s[1]..s[3]) |y| {
            const py = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            for (s[0]..s[2]) |x| {
                const px = @as(f32, @floatFromInt(x)) + 0.5 - cx;
                var d = @abs(std.math.hypot(px, py) - radius);
                if (d > w / 2 + 0.5) continue;
                if (share < 1 and turnOf(px, py) * std.math.tau > turn)
                    d = @min(std.math.hypot(px, py + radius), std.math.hypot(px - end[0], py - end[1]));
                const cov = std.math.clamp(0.5 + w / 2 - d, 0, 1);
                if (cov > 0) self.blend(y * self.w + x, col, cov);
            }
        }
    }

    /// The part of `r` that is inside `in` and outside `out`.
    pub fn cut(self: *Canvas, r: Rect, in: ?Circle, out: ?Circle, col: Color) void {
        const s = self.span(r.x, r.y, r.x + r.w, r.y + r.h) orelse return;
        for (s[1]..s[3]) |y| {
            const py = @as(f32, @floatFromInt(y)) + 0.5;
            for (s[0]..s[2]) |x| {
                const px = @as(f32, @floatFromInt(x)) + 0.5;
                var d = @max(@abs(px - r.x - r.w / 2) - r.w / 2, @abs(py - r.y - r.h / 2) - r.h / 2);
                if (in) |c| d = @max(d, std.math.hypot(px - c.x, py - c.y) - c.r);
                if (out) |c| d = @max(d, c.r - std.math.hypot(px - c.x, py - c.y));
                const cov = std.math.clamp(0.5 - d, 0, 1);
                if (cov > 0) self.blend(y * self.w + x, col, cov);
            }
        }
    }

    /// Source-over of a premultiplied pixel at `cov` coverage onto pixel `i`.
    inline fn over(self: *Canvas, i: usize, src: [4]f32, cov: f32) void {
        const k = cov * self.fade;
        const inv = 1 - src[3] / 255 * k;
        const d = self.px[i];
        var out: u32 = 0;
        inline for (0..4) |ch| {
            const below: f32 = @floatFromInt((d >> (8 * ch)) & 0xff);
            out |= @as(u32, @intFromFloat(@min(src[ch] * k + below * inv + 0.5, 255))) << (8 * ch);
        }
        self.px[i] = out;
    }

    /// A picture filling `r`, its overhang cut off evenly, with round corners.
    pub fn image(self: *Canvas, pic: Picture, r: Rect, rad: f32) void {
        const s = self.span(r.x, r.y, r.x + r.w, r.y + r.h) orelse return;
        const w: f32 = @floatFromInt(pic.w);
        const h: f32 = @floatFromInt(pic.h);
        const k = @min(w / r.w, h / r.h);
        const ox = (w - r.w * k) / 2 - 0.5;
        const oy = (h - r.h * k) / 2 - 0.5;

        for (s[1]..s[3]) |y| {
            const py = @as(f32, @floatFromInt(y)) + 0.5 - r.y;
            const v = std.math.clamp(py * k + oy, 0, h - 1);
            for (s[0]..s[2]) |x| {
                const px = @as(f32, @floatFromInt(x)) + 0.5 - r.x;
                const cov = std.math.clamp(0.5 - sdBox(px - r.w / 2, py - r.h / 2, r.w / 2, r.h / 2, rad), 0, 1);
                if (cov > 0) self.over(y * self.w + x, pic.sample(std.math.clamp(px * k + ox, 0, w - 1), v), cov);
            }
        }
    }

    /// A one-byte coverage mask (a glyph) with its top-left at (x, y).
    pub fn mask(self: *Canvas, bits: []const u8, mw: usize, mh: usize, x: i32, y: i32, col: Color) void {
        const s = self.span(@floatFromInt(x), @floatFromInt(y), @floatFromInt(x + @as(i32, @intCast(mw))), @floatFromInt(y + @as(i32, @intCast(mh)))) orelse return;
        for (0..mh) |my| {
            const py = y + @as(i32, @intCast(my));
            if (py < s[1] or py >= s[3]) continue;
            for (0..mw) |mx| {
                const px = x + @as(i32, @intCast(mx));
                const v = bits[my * mw + mx];
                if (v == 0 or px < s[0] or px >= s[2]) continue;
                self.blend(@as(usize, @intCast(py)) * self.w + @as(usize, @intCast(px)), col, lifted[v]);
            }
        }
    }
};

/// Glyph coverage, lifted so stems keep their weight after sRGB blending.
const lifted = blk: {
    @setEvalBranchQuota(100_000);
    var table: [256]f32 = undefined;
    for (&table, 0..) |*v, i| v.* = std.math.pow(f32, @as(f32, @floatFromInt(i)) / 255, 0.8);
    break :blk table;
};

/// Premultiplied ARGB8888 pixels.
pub const Picture = struct {
    w: usize,
    h: usize,
    px: []const u32,

    /// The part that isn't see-through; all of it when nothing is there.
    pub fn ink(p: Picture) Rect {
        var x0: usize = p.w;
        var y0: usize = p.h;
        var x1: usize = 0;
        var y1: usize = 0;
        for (0..p.h) |y| for (0..p.w) |x| if (p.px[y * p.w + x] >> 24 > 40) {
            x0 = @min(x0, x);
            y0 = @min(y0, y);
            x1 = @max(x1, x + 1);
            y1 = @max(y1, y + 1);
        };
        if (x1 == 0) return .{ .x = 0, .y = 0, .w = @floatFromInt(p.w), .h = @floatFromInt(p.h) };
        return .{ .x = @floatFromInt(x0), .y = @floatFromInt(y0), .w = @floatFromInt(x1 - x0), .h = @floatFromInt(y1 - y0) };
    }

    /// Blue, green, red, alpha (0 to 255) between the four pixels around (x, y).
    pub fn sample(p: Picture, x: f32, y: f32) [4]f32 {
        const x0: usize = @intFromFloat(x);
        const y0: usize = @intFromFloat(y);
        const x1 = @min(x0 + 1, p.w - 1);
        const y1 = @min(y0 + 1, p.h - 1);
        const fx = x - @floor(x);
        const fy = y - @floor(y);
        var out: [4]f32 = undefined;
        inline for (0..4) |ch| {
            const at = struct {
                fn at(v: u32) f32 {
                    return @floatFromInt((v >> (8 * ch)) & 0xff);
                }
            }.at;
            const top = at(p.px[y0 * p.w + x0]) * (1 - fx) + at(p.px[y0 * p.w + x1]) * fx;
            const low = at(p.px[y1 * p.w + x0]) * (1 - fx) + at(p.px[y1 * p.w + x1]) * fx;
            out[ch] = top * (1 - fy) + low * fy;
        }
        return out;
    }
};

/// How far around a circle (x, y) is from its middle: 0 at the top, 0.25 at the right.
pub fn turnOf(x: f32, y: f32) f32 {
    const turn = std.math.atan2(x, -y) / std.math.tau;
    return if (turn < 0) turn + 1 else turn;
}

/// Signed distance from (px, py) to a box of half-size hw × hh with corner
/// radius r, centered on the origin (negative inside).
pub fn sdBox(px: f32, py: f32, hw: f32, hh: f32, r: f32) f32 {
    const qx = @abs(px) - (hw - r);
    const qy = @abs(py) - (hh - r);
    const ox = @max(qx, 0);
    const oy = @max(qy, 0);
    return @sqrt(ox * ox + oy * oy) + @min(@max(qx, qy), 0) - r;
}

test "a filled box covers its inside fully and its outside not at all" {
    var buf: [16 * 16]u32 = @splat(0);
    var cv = Canvas.init(&buf, 16, 16);
    cv.fillRect(.{ .x = 4, .y = 4, .w = 8, .h = 8 }, 0, Color.hex(0xffffff));
    try std.testing.expectEqual(@as(u32, 0xffffffff), buf[8 * 16 + 8]);
    try std.testing.expectEqual(@as(u32, 0), buf[1 * 16 + 1]);
}

test "a ring goes clockwise from the top and stops where it should" {
    const at = struct {
        fn at(px: []const u32, x: usize, y: usize) u32 {
            return px[y * 41 + x] >> 24;
        }
    }.at;
    var buf: [41 * 41]u32 = @splat(0);
    var cv = Canvas.init(&buf, 41, 41);
    cv.ring(20.5, 20.5, 16, 4, 0.5, Color.hex(0xffffff));
    for ([_][2]usize{ .{ 20, 4 }, .{ 36, 20 }, .{ 20, 36 } }) |p| try std.testing.expectEqual(255, at(&buf, p[0], p[1]));
    for ([_][2]usize{ .{ 4, 20 }, .{ 20, 20 }, .{ 9, 9 } }) |p| try std.testing.expectEqual(0, at(&buf, p[0], p[1]));

    cv.ring(20.5, 20.5, 16, 4, 1, Color.hex(0xffffff));
    try std.testing.expectEqual(255, at(&buf, 4, 20));
    try std.testing.expectApproxEqAbs(0.75, turnOf(-3, 0), 0.001);
}

test "a wide rounded box is solid inside, with its corners cut" {
    var buf: [40 * 12]u32 = @splat(0);
    var cv = Canvas.init(&buf, 40, 12);
    const col = Color.hex(0x10131b);
    cv.fillRect(.{ .x = 1, .y = 1, .w = 38, .h = 10 }, 4, col);
    for (5..35) |x| for (1..11) |y| try std.testing.expectEqual(@as(u32, 0xff10131b), buf[y * 40 + x]);
    for ([_]usize{ 1 * 40 + 1, 1 * 40 + 38, 10 * 40 + 1, 0, 11 * 40 + 20 }) |i| try std.testing.expect(buf[i] >> 24 < 128);
}

test "the shortcuts in a box change no pixel" {
    const w = 64;
    const col = Color.hex(0x10131b);
    const radii = [4]f32{ 9, 4.5, 0, 14 };
    for ([_]f32{ 1, 0.5 }) |fade| for ([_]f32{ 0, 0.3, 5.5 }) |off| for ([_]f32{ 50, 20.4, 3 }) |wide| for ([_]f32{ 50, 20.7, 3 }) |high| {
        var fast: [w * w]u32 = @splat(0x80402010);
        var slow = fast;
        var a: Canvas = .init(&fast, w, w);
        var b: Canvas = .init(&slow, w, w);
        a.fade = fade;
        b.fade = fade;

        const r: Rect = .{ .x = 2 + off, .y = 3 + off, .w = wide, .h = high };
        a.roundRect(r, radii, col);
        for (0..w) |y| for (0..w) |x| {
            const px = @as(f32, @floatFromInt(x)) + 0.5 - r.x - r.w / 2;
            const py = @as(f32, @floatFromInt(y)) + 0.5 - r.y - r.h / 2;
            const rad = if (px < 0) (if (py < 0) radii[0] else radii[3]) else (if (py < 0) radii[1] else radii[2]);
            b.blend(y * w + x, col, std.math.clamp(0.5 - sdBox(px, py, r.w / 2, r.h / 2, @min(rad, r.w / 2, r.h / 2)), 0, 1));
        };
        // The two add up a position in another order, which may round differently.
        for (fast, slow) |f, s| for (std.mem.asBytes(&f), std.mem.asBytes(&s)) |i, j| try std.testing.expect(@max(i, j) - @min(i, j) <= 1);
    };
}

test "a picture fills its box, and drawing stays inside the clip" {
    var buf: [16 * 16]u32 = @splat(0);
    var cv = Canvas.init(&buf, 16, 16);
    cv.clip = .{ 0, 0, 8, 16 };
    const pic: Picture = .{ .w = 2, .h = 1, .px = &.{ 0xff102030, 0xff102030 } };
    cv.image(pic, .{ .x = 2, .y = 2, .w = 12, .h = 12 }, 0);
    try std.testing.expectEqual(@as(u32, 0xff102030), buf[8 * 16 + 7]);
    try std.testing.expectEqual(@as(u32, 0), buf[8 * 16 + 8]);

    cv.fillRect(.{ .x = 0, .y = 0, .w = 16, .h = 16 }, 2, Color.hex(0xffffff));
    try std.testing.expectEqual(@as(u32, 0xffffffff), buf[8 * 16 + 7]);
    try std.testing.expectEqual(@as(u32, 0), buf[8 * 16 + 9]);
}

test "the visible part of a picture" {
    var px: [16]u32 = @splat(0);
    px[1 * 4 + 1] = 0xff000000;
    px[2 * 4 + 1] = 0xff000000;
    const pic: Picture = .{ .w = 4, .h = 4, .px = &px };
    try std.testing.expectEqual(Rect{ .x = 1, .y = 1, .w = 1, .h = 2 }, pic.ink());
    px = @splat(0);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 4, .h = 4 }, pic.ink());
}

test "a corner cut from a square: two pieces that don't touch" {
    var px: [96 * 96]u32 = @splat(0);
    var cv: Canvas = .init(&px, 96, 96);
    const square: Rect = .{ .x = 0, .y = 0, .w = 96, .h = 96 };
    cv.cut(square, .{ .x = 96, .y = 96, .r = 96 }, null, .hex(0xffffff));
    cv.cut(square, null, .{ .x = 96, .y = 96, .r = 106 }, .hex(0xff0000));

    try std.testing.expectEqual(0xffffffff, px[95 * 96 + 95]);
    try std.testing.expectEqual(0xffff0000, px[0]);
    // On the diagonal the gap lies from 21 to 28 pixels in.
    try std.testing.expectEqual(0xffff0000, px[20 * 96 + 20]);
    for (22..27) |i| try std.testing.expectEqual(0, px[i * 96 + i]);
    try std.testing.expectEqual(0xffffffff, px[29 * 96 + 29]);
}
