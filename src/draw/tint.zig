//! Colours taken from an app's icon, made readable on the card they colour.
const std = @import("std");
const canvas = @import("canvas.zig");
const Color = canvas.Color;
const theme = @import("theme.zig");

pub const Tint = struct {
    fill: Color,
    quiet: Color,
    soft: Color,
    faint: Color,
    text: Color,
    accent: Color,
    on_accent: Color,
};

/// The strongest colour of a picture; null when it's grey.
pub fn main(pic: canvas.Picture) ?Color {
    var sum: [3]f32 = @splat(0);
    var total: f32 = 0;
    var seen: f32 = 0;
    for (pic.px) |px| {
        const a = @as(f32, @floatFromInt(px >> 24)) / 255;
        if (a == 0) continue;
        // Back from premultiplied.
        const col = [3]f32{ part(px >> 16) / a, part(px >> 8) / a, part(px) / a };
        const high = @max(col[0], col[1], col[2]);
        const low = @min(col[0], col[1], col[2]);
        const strength = if (high > 0) (high - low) / high else 0;
        const weight = a * strength * strength * high;
        for (&sum, col) |*s, v| s.* += v * weight;
        total += weight;
        seen += a;
    }
    if (seen == 0 or total / seen < 0.06) return null;
    return .{ .r = @min(sum[0] / total, 1), .g = @min(sum[1] / total, 1), .b = @min(sum[2] / total, 1) };
}

fn part(v: u32) f32 {
    return @as(f32, @floatFromInt(v & 0xff)) / 255;
}

/// Everything a card on `under` needs, in the colours of `base`.
pub fn on(under: Color, base: Color) Tint {
    const t = theme.now();
    const dark = theme.is_dark;
    const fill = under.mix(base, if (dark) 0.13 else 0.09);

    const accent = readable(base, fill, 5, dark);
    return .{
        .fill = fill,
        .quiet = fill.mix(t.on, 0.12),
        .soft = fill.mix(t.on, 0.68),
        .faint = fill.mix(t.on, 0.5),
        .text = t.on,
        .accent = accent,
        .on_accent = ink(accent),
    };
}

/// `col`, moved towards white or black until its contrast with `under` is `least`.
pub fn readable(col: Color, under: Color, least: f32, to_white: bool) Color {
    var out = col;
    var step: f32 = 1;
    while (step <= 20 and contrast(out, under) < least) : (step += 1) {
        out = col.mix(if (to_white) .hex(0xffffff) else .hex(0x000000), step / 20);
    }
    return out;
}

/// The colour for text on `col`.
pub fn ink(col: Color) Color {
    const black: Color = .hex(0x0a0c12);
    const white: Color = .hex(0xffffff);
    return if (contrast(col, black) >= contrast(col, white)) black else white;
}

fn luminance(col: Color) f32 {
    const f = struct {
        fn linear(v: f32) f32 {
            return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
        }
    }.linear;
    return 0.2126 * f(col.r) + 0.7152 * f(col.g) + 0.0722 * f(col.b);
}

pub fn contrast(a: Color, b: Color) f32 {
    const la = luminance(a);
    const lb = luminance(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

test "a colour is found, grey is none, and any colour ends up readable" {
    const blue = main(.{ .w = 2, .h = 2, .px = &.{ 0xff2aabee, 0xffffffff, 0xff2aabee, 0 } }).?;
    try std.testing.expect(blue.b > 0.8 and blue.r < 0.3);
    try std.testing.expectEqual(null, main(.{ .w = 1, .h = 2, .px = &.{ 0xff808080, 0xffffffff } }));

    defer theme.is_dark = true;
    for ([_]bool{ true, false }) |dark| {
        theme.is_dark = dark;
        for ([_]Color{ .hex(0x000080), .hex(0xffff00), .hex(0xff7869), .hex(0x1db954) }) |base| {
            const t = on(theme.now().surface, base);
            try std.testing.expect(contrast(t.accent, t.fill) >= 5);
            try std.testing.expect(contrast(t.on_accent, t.accent) >= 4.5);
        }
    }
}
