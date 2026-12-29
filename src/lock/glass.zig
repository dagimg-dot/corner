//! Liquid glass on the CPU: the Meniscus login theme's shaders, ported.
//!
//!  shape    A thin sheet, flat in the middle, its rim curved like a squircle.
//!  bending  Snell's law at that surface, a little different per colour.
//!  body     The sheet ADDS light to what's behind it. Mixing towards white
//!           would wash the colour out.
//!  rim      A hairline that catches a light and its bounce opposite.
//!
//! Text is baked once; only the rim depends on where the light is, so moving
//! the light repaints a few thousand pixels.
const std = @import("std");
const canvas = @import("draw").canvas;
const pixels = @import("draw").pixels;

const Picture = canvas.Picture;

/// Blue, green, red, alpha, 0 to 1: the order of the pixels in memory.
const V = @Vector(4, f32);
const V2 = @Vector(2, f32);

/// What's behind the glass: the wallpaper, small and therefore soft.
pub const Back = struct {
    picture: Picture,
    /// Its size next to the screen's.
    scale: f32,

    /// From a wallpaper of `w` x `h` pixels. Its pixels are the caller's to free.
    pub fn of(gpa: std.mem.Allocator, px: []const u32, w: usize, h: usize) !Back {
        const small = @min(w, 384);
        const high = @max(h * small / w, 1);
        const soft = try pixels.shrink(gpa, .{ .bytes = std.mem.sliceAsBytes(px), .w = w, .h = h, .stride = w * 4, .order = .bgra_premultiplied }, small, high);
        return .{ .picture = .{ .w = small, .h = high, .px = soft }, .scale = @as(f32, @floatFromInt(small)) / @as(f32, @floatFromInt(w)) };
    }
};

/// How far the shadow of letters reaches, in points.
pub const PAD = 16;

/// Lengths are in pixels.
pub const Glass = struct {
    back: Back,
    /// Pixels per point.
    pt: f32,
    /// Where the glass sits on the screen.
    x: f32,
    y: f32,

    light: f32 = 0.29,
    rim: f32 = 0.7,
    thick: f32,
    shade: f32 = 0.32,
    bevel: f32,

    fn behind(g: *const Glass, at: V2) V {
        const p = (at + V2{ g.x, g.y }) * s2(g.back.scale) - s2(0.5);
        const u = std.math.clamp(p[0], 0, @as(f32, @floatFromInt(g.back.picture.w - 1)));
        const v = std.math.clamp(p[1], 0, @as(f32, @floatFromInt(g.back.picture.h - 1)));
        return @as(V, g.back.picture.sample(u, v)) / s4(255);
    }

    /// How far the sheet shifts what's behind it, `x` of the way up its rim.
    fn bend(g: *const Glass, outward: V2, x: f32, index: f32) V2 {
        const q = 1 - std.math.clamp(x, 0.03, 1);
        const rest = 1 - q * q * q * q;
        const height = @sqrt(@sqrt(rest));
        const slope = q * q * q / (height * height * height) * g.thick / g.bevel;

        const nz = 1 / @sqrt(slope * slope + 1);
        const normal = outward * s2(slope * nz);
        const eta = 1 / index;
        const k = eta * nz - @sqrt(1 - eta * eta * (1 - nz * nz));
        return normal * s2(k / @max(eta - k * nz, 0.25) * g.thick * (height + 1));
    }

    /// The sheet without its rim. `x`: 0 at the outline, 1 where it's flat.
    fn body(g: *const Glass, at: V2, outward: V2, x: f32, down: f32) V {
        var c = g.behind(at);
        if (g.thick > 0 and x < 1) {
            c = g.behind(at + g.bend(outward, x, 1.50));
            c[2] += (g.behind(at + g.bend(outward, x, 1.45))[2] - c[2]) * 0.8;
            c[0] += (g.behind(at + g.bend(outward, x, 1.56))[0] - c[0]) * 0.8;
        }

        // Dark wallpaper gives the glass little to work with, so it adds more.
        const dark = 1 - smooth(0.02, 0.45, luma(c));
        return c + s4(g.light * (1.10 - 0.20 * down) * (1 + 0.65 * dark));
    }

    /// Shadow has to work harder over bright wallpaper.
    fn shadeFor(g: *const Glass, c: V) f32 {
        return g.shade * (0.7 + 1.2 * smooth(0.55, 0.90, luma(c)));
    }
};

/// How strongly a rim facing `outward` catches the light from `angle`.
fn glint(outward: V2, angle: f32) f32 {
    const f = outward[0] * @cos(angle) + outward[1] * @sin(angle);
    const lit = if (f > 0) 0.62 * std.math.pow(f32, f, 1.4) else 0.46 * std.math.pow(f32, -f, 1.8);
    return 0.16 + lit;
}

pub const Rim = struct { at: u32, outward: V2, line: f32 };

/// Letters of glass, ready but for the light on their rim.
pub const Letters = struct {
    base: []u32,
    rims: []Rim,

    pub fn deinit(self: *Letters, gpa: std.mem.Allocator) void {
        gpa.free(self.base);
        gpa.free(self.rims);
        self.* = undefined;
    }

    /// Writes them to `out` with the light coming from `angle` (radians).
    pub fn paint(self: *const Letters, out: []u32, angle: f32) void {
        @memcpy(out, self.base);
        for (self.rims) |r| out[r.at] = pack(unpack(out[r.at]) + s4(r.line * glint(r.outward, angle)) * V{ 1, 1, 1, 0 });
    }
};

const Mask = struct {
    a: []const u8,
    w: usize,
    h: usize,

    fn get(m: Mask, x: i32, y: i32) f32 {
        if (x < 0 or y < 0 or x >= m.w or y >= m.h) return 0;
        return @as(f32, @floatFromInt(m.a[@as(usize, @intCast(y)) * m.w + @as(usize, @intCast(x))])) / 255;
    }

    fn at(m: Mask, p: V2) f32 {
        const f = @floor(p);
        const x: i32 = @intFromFloat(f[0]);
        const y: i32 = @intFromFloat(f[1]);
        const t = p - f;
        const top = m.get(x, y) * (1 - t[0]) + m.get(x + 1, y) * t[0];
        const low = m.get(x, y + 1) * (1 - t[0]) + m.get(x + 1, y + 1) * t[0];
        return top * (1 - t[1]) + low * t[1];
    }
};

/// `n` points spread evenly over a disc of radius 1.
fn disc(comptime n: usize) [n]V2 {
    @setEvalBranchQuota(100_000);
    var out: [n]V2 = undefined;
    for (&out, 0..) |*p, i| {
        const a = 2.3999632 * @as(f32, @floatFromInt(i));
        const r = @sqrt((@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(n)));
        p.* = .{ @cos(a) * r, @sin(a) * r };
    }
    return out;
}

/// Four rings of 18 directions.
const rings = blk: {
    @setEvalBranchQuota(100_000);
    var out: [4][18]V2 = undefined;
    for (&out, 1..) |*ring, n| for (ring, 0..) |*d, i| {
        const a = 2 * std.math.pi * (@as(f32, @floatFromInt(i)) + 0.5 * @as(f32, @floatFromInt(n))) / 18.0;
        d.* = .{ @cos(a), @sin(a) };
    };
    break :blk out;
};

/// Glass in the shape of `mask`, one coverage byte per pixel. The mask needs an
/// empty border of `PAD` points for the shadow. `rounding` softens the corners of
/// the letters.
pub fn letters(gpa: std.mem.Allocator, g: *const Glass, coverage: []const u8, w: usize, h: usize, rounding: f32) !Letters {
    const m: Mask = .{ .a = coverage, .w = w, .h = h };
    const base = try gpa.alloc(u32, w * h);
    errdefer gpa.free(base);
    var rims: std.ArrayList(Rim) = .empty;
    defer rims.deinit(gpa);

    // The shadow is so soft that every fourth pixel is enough.
    const step = 4;
    const sw = w / step + 2;
    const soft = try gpa.alloc(f32, sw * (h / step + 2));
    defer gpa.free(soft);
    for (soft, 0..) |*s, i| {
        const p = V2{ @floatFromInt(i % sw * step), @as(f32, @floatFromInt(i / sw * step)) - 2.5 * g.pt };
        s.* = 0;
        for (comptime disc(40)) |d| s.* += m.at(p + d * s2(9 * g.pt)) / 40;
    }

    // Counts of covered pixels, to skip everything far from an outline.
    const sums = try gpa.alloc(u32, (w + 1) * (h + 1));
    defer gpa.free(sums);
    @memset(sums, 0);
    for (0..h) |y| for (0..w) |x| {
        const i = (y + 1) * (w + 1) + x + 1;
        sums[i] = coverage[y * w + x] + sums[i - 1] + sums[i - w - 1] - sums[i - w - 2];
    };
    const reach: usize = @intFromFloat(@ceil(@max(g.bevel, rounding)) + 1);

    for (0..h) |y| for (0..w) |x| {
        const i = y * w + x;
        const p = V2{ @floatFromInt(x), @floatFromInt(y) };
        const down = p[1] / @as(f32, @floatFromInt(h));
        const x0 = x -| reach;
        const y0 = y -| reach;
        const x1 = @min(x + reach + 1, w);
        const y1 = @min(y + reach + 1, h);
        const sum = sums[y1 * (w + 1) + x1] + sums[y0 * (w + 1) + x0] - sums[y0 * (w + 1) + x1] - sums[y1 * (w + 1) + x0];

        if (sum == 255 * (x1 - x0) * (y1 - y0)) {
            base[i] = pack(opaqued(g.body(p, .{ 0, 0 }, 1, down)));
            continue;
        }

        var cover: f32 = 0;
        var near: f32 = 0;
        var up: f32 = 0;
        var outward: V2 = .{ 0, 0 };
        if (sum > 0) {
            cover = m.at(p);
            if (rounding > 0) {
                // Surface tension: redraw the outline where a small disc is half
                // full. Straight edges stay put, corners pull in.
                var full = cover;
                for (comptime disc(24)) |d| full += m.at(p + d * s2(rounding));
                cover = std.math.clamp((full / 25 - 0.5) * 1.57 * rounding + 0.5, 0, 1);
            }

            // How much of a disc is inside the shape tells how far the outline
            // is, and its fuller side which way it lies.
            var full: f32 = 0;
            var slope: V2 = .{ 0, 0 };
            for (rings, 1..) |ring, n| {
                const r = @as(f32, @floatFromInt(n)) / 4;
                for (ring) |d| {
                    const s = m.at(p + d * s2(r * g.bevel)) * r;
                    full += s;
                    slope += d * s2(s);
                }
            }
            for (rings[3]) |d| near += m.at(p + d * s2(0.9 * g.pt)) / 18;
            up = std.math.clamp(full / 45 * 2 - 1, 0, 1);
            const len = @sqrt(@reduce(.Add, slope * slope));
            if (len > 1e-3) outward = -slope / s2(len);
        }

        const back = g.behind(p);
        const s = g.shadeFor(back) * (0.75 * between(soft, sw, x, y, step) + 0.40 * near) * (1 - cover);
        var c = back * back * s4(0.15 * s);
        c[3] = s;
        if (cover > 0) c += opaqued(g.body(p, outward, up, down)) * s4(cover);
        base[i] = pack(c);

        const line = g.rim * cover * smooth(0, 0.45, 1 - near);
        if (line > 0.004) try rims.append(gpa, .{ .at = @intCast(i), .outward = outward, .line = line });
    };
    return .{ .base = base, .rims = try rims.toOwnedSlice(gpa) };
}

/// Paints a rounded box of glass over `out`, `pad` pixels in from its edges:
/// that's where the shadow goes.
pub fn pane(g: *const Glass, out: []u32, w: usize, h: usize, pad: f32, radius: f32) void {
    const size = V2{ @floatFromInt(w), @floatFromInt(h) };
    const half = size * s2(0.5) - s2(pad);
    const r = @min(radius, half[0], half[1]);

    for (0..h) |y| for (0..w) |x| {
        const at = V2{ @floatFromInt(x), @floatFromInt(y) } + s2(0.5);
        const p = at - size * s2(0.5);
        const d = box(p, half, r);
        const cover = std.math.clamp(0.5 - d, 0, 1);

        const back = g.behind(at);
        const under = box(p - V2{ 0, 2 * g.pt }, half, r);
        const s = g.shadeFor(back) * 0.6 * @exp(-@max(under, 0) / (pad * 0.28)) * (1 - smooth(0, pad, under)) * (1 - cover);
        var c = back * back * s4(0.15 * s);
        c[3] = s;

        if (cover > 0) {
            const grad = V2{
                box(p + V2{ 0.75, 0 }, half, r) - box(p - V2{ 0.75, 0 }, half, r),
                box(p + V2{ 0, 0.75 }, half, r) - box(p - V2{ 0, 0.75 }, half, r),
            };
            const len = @sqrt(@reduce(.Add, grad * grad));
            const outward = if (len > 1e-3) grad / s2(len) else V2{ 0, 0 };
            const line = g.rim * smooth(-1.1 * g.pt, -0.2 * g.pt, d);
            const lit = g.body(at, outward, @max(-d / g.bevel, 0), at[1] / size[1]) + s4(line * glint(outward, above));
            c += opaqued(lit) * s4(cover);
        }
        out[y * w + x] = pack(c);
    };
}

/// Where the light rests: above, a little to the left.
pub const above: f32 = -2.2;

fn box(p: V2, half: V2, r: f32) f32 {
    const q = @abs(p) - half + s2(r);
    const o = @max(q, s2(0));
    return @sqrt(@reduce(.Add, o * o)) + @min(@max(q[0], q[1]), 0) - r;
}

/// The value at (x, y) in a grid that has one for every `step` pixels.
fn between(grid: []const f32, w: usize, x: usize, y: usize, step: usize) f32 {
    const i = y / step * w + x / step;
    const u = @as(f32, @floatFromInt(x % step)) / @as(f32, @floatFromInt(step));
    const v = @as(f32, @floatFromInt(y % step)) / @as(f32, @floatFromInt(step));
    const top = grid[i] * (1 - u) + grid[i + 1] * u;
    const low = grid[i + w] * (1 - u) + grid[i + w + 1] * u;
    return top * (1 - v) + low * v;
}

fn smooth(from: f32, to: f32, x: f32) f32 {
    const t = std.math.clamp((x - from) / (to - from), 0, 1);
    return t * t * (3 - 2 * t);
}

fn luma(c: V) f32 {
    return 0.114 * c[0] + 0.587 * c[1] + 0.299 * c[2];
}

fn opaqued(c: V) V {
    var out = @min(c, s4(1));
    out[3] = 1;
    return out;
}

fn s2(x: f32) V2 {
    return @splat(x);
}

fn s4(x: f32) V {
    return @splat(x);
}

fn pack(c: V) u32 {
    const bytes: @Vector(4, u8) = @intFromFloat(@min(@max(c, s4(0)), s4(1)) * s4(255) + s4(0.5));
    return @bitCast(bytes);
}

fn unpack(px: u32) V {
    const bytes: @Vector(4, u8) = @bitCast(px);
    return @as(V, @floatFromInt(bytes)) / s4(255);
}

test "glass adds light, casts a shadow around it, and its rim follows the light" {
    const gpa = std.testing.allocator;
    const w = 120;
    const grey: [4]u32 = @splat(0xff606060);
    const g: Glass = .{ .back = .{ .picture = .{ .w = 2, .h = 2, .px = &grey }, .scale = 2.0 / 120.0 }, .pt = 1, .x = 0, .y = 0, .thick = 7, .bevel = 4.5 };

    var mask: [w * w]u8 = @splat(0);
    for (30..90) |y| @memset(mask[y * w + 30 .. y * w + 90], 255);
    var glyphs = try letters(gpa, &g, &mask, w, w, 2);
    defer glyphs.deinit(gpa);
    var top: [w * w]u32 = undefined;
    var bottom: [w * w]u32 = undefined;
    glyphs.paint(&top, -std.math.pi / 2.0);
    glyphs.paint(&bottom, std.math.pi / 2.0);

    const middle = 60 * w + 60;
    try std.testing.expect(top[middle] & 0xff > 0x60 + 40 and top[middle] >> 24 == 255);
    try std.testing.expectEqual(0, top[0]);
    try std.testing.expect(top[92 * w + 60] >> 24 > 0 and top[92 * w + 60] >> 24 < 128);
    try std.testing.expect(top[30 * w + 60] & 0xff > bottom[30 * w + 60] & 0xff);
    try std.testing.expectEqual(top[middle], bottom[middle]);

    var sheet: [w * w]u32 = undefined;
    pane(&g, &sheet, w, w, 18, 8);
    try std.testing.expect(sheet[middle] & 0xff > 0x60 + 40 and sheet[0] >> 24 == 0);
}
