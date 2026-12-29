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
        const x0 = std.math.clamp(@ceil(r.x + widest), @as(f32, @floatFromInt(s[0])), @as(f32, @floatFromInt(s[2])));
        const x1 = std.math.clamp(@floor(r.x + r.w - widest), x0, @as(f32, @floatFromInt(s[2])));
        const inner = [2]usize{ @intFromFloat(x0), @intFromFloat(x1) };
        const solid = col.a * self.fade == 1;
        const full = col.pack();

        for (s[1]..s[3]) |y| {
            const py = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            const row = y * self.w;

            // Away from the corners and edges a solid box needs no maths.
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

    pub fn fillRect(self: *Canvas, r: Rect, rad: f32, col: Color) void {
        self.roundRect(r, .{ rad, rad, rad, rad }, col);
    }

    /// The outline of a rounded box, `sw` pixels wide, centered on its edge.
    pub fn strokeRect(self: *Canvas, r: Rect, rad: f32, sw: f32, col: Color) void {
        const s = self.span(r.x - sw, r.y - sw, r.x + r.w + sw, r.y + r.h + sw) orelse return;
        const hw = r.w * 0.5;
        const hh = r.h * 0.5;
        const cx = r.x + hw;
        const cy = r.y + hh;
        const rr = @min(rad, @min(hw, hh));
        for (s[1]..s[3]) |y| {
            const py = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            for (s[0]..s[2]) |x| {
                const px = @as(f32, @floatFromInt(x)) + 0.5 - cx;
                const d = @abs(sdBox(px, py, hw, hh, rr)) - sw * 0.5;
                const cov = std.math.clamp(0.5 - d, 0, 1);
                if (cov > 0) self.blend(y * self.w + x, col, cov);
            }
        }
    }

    /// The soft dark edge that lifts a rounded box off what's behind it. The light
    /// comes from above: it grows down the sides, and nothing is darker over the top.
    pub fn shadow(self: *Canvas, box: Rect, rad: f32, blur: f32, strength: f32) void {
        const h = @max(box.h - blur, @min(box.h, 2 * rad));
        const r: Rect = .{ .x = box.x, .y = box.y + box.h - h, .w = box.w, .h = h };
        const s = self.span(r.x - blur, r.y - blur, r.x + r.w + blur, r.y + r.h + blur) orelse return;
        const hw = r.w * 0.5;
        const hh = r.h * 0.5;
        const black: Color = .{ .r = 0, .g = 0, .b = 0 };

        for (s[1]..s[3]) |y| {
            const py = @as(f32, @floatFromInt(y)) + 0.5 - r.y - hh;
            var x = s[0];
            while (x < s[2]) : (x += 1) {
                const px = @as(f32, @floatFromInt(x)) + 0.5 - r.x - hw;
                // The box covers its own middle: jump over it.
                if (px > -hw + rad and px < hw - rad and @abs(py) < hh - rad) {
                    x += @intFromFloat(hw - rad - px);
                    continue;
                }

                const t = 1 - @max(sdBox(px, py, hw, hh, rad), 0) / blur;
                if (t > 0) self.blend(y * self.w + x, black, strength * t * t * t);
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

test "a wide rounded box is solid inside, with its corners cut" {
    var buf: [40 * 12]u32 = @splat(0);
    var cv = Canvas.init(&buf, 40, 12);
    const col = Color.hex(0x10131b);
    cv.fillRect(.{ .x = 1, .y = 1, .w = 38, .h = 10 }, 4, col);
    for (5..35) |x| for (1..11) |y| try std.testing.expectEqual(@as(u32, 0xff10131b), buf[y * 40 + x]);
    for ([_]usize{ 1 * 40 + 1, 1 * 40 + 38, 10 * 40 + 1, 0, 11 * 40 + 20 }) |i| try std.testing.expect(buf[i] >> 24 < 128);
}

test "a shadow falls down and sideways, never up" {
    var px: [60 * 60]u32 = @splat(0);
    var cv: Canvas = .init(&px, 60, 60);
    cv.shadow(.{ .x = 20, .y = 20, .w = 20, .h = 20 }, 4, 10, 0.5);
    for (px[0 .. 20 * 60]) |v| try std.testing.expectEqual(0, v);
    try std.testing.expect(px[42 * 60 + 30] > 0);
    try std.testing.expect(px[36 * 60 + 17] > 0);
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
