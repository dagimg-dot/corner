//! What panels are made of: buttons, sliders and lists that scroll.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Rect = surface.Rect;
const text = @import("draw").text;
const theme = @import("draw").theme;
const Color = @import("draw").canvas.Color;
const mpris = @import("services").mpris;

const KNOB = surface.KNOB;

/// Room to leave around a sheet: it moves by this much while it fades in.
pub const AROUND: f32 = 8;

/// What a menu or popup is drawn on.
pub fn sheet(p: Pen, r: Rect) void {
    p.box(r, 8, theme.now().surface);
}

/// An icon that can be clicked, `side` points square around (cx, cy).
pub fn iconButton(p: Pen, which: text.Icon, size: f32, side: f32, cx: f32, cy: f32, col: Color, click: *const fn (usize) void, arg: usize) void {
    const r: Rect = .{ .x = cx - side / 2, .y = cy - side / 2, .w = side, .h = side };
    if (p.hit(r, .{ .click = click, .arg = arg })) p.box(r, 5, theme.now().hover);
    p.icon(which, size, cx, cy, col);
}

/// Words that can be clicked. They end at `right`, and what lights up around
/// them reaches a little further. Returns where that starts.
pub fn wordButton(p: Pen, label: []const u8, size: f32, right: f32, cy: f32, col: Color, click: *const fn (usize) void, arg: usize) f32 {
    const w = p.width(.text, size, label) + 16;
    const r: Rect = .{ .x = right + 8 - w, .y = cy - 14, .w = w, .h = 28 };
    if (p.hit(r, .{ .click = click, .arg = arg })) p.box(r, 5, theme.now().hover);
    p.writeEnd(.text, size, right, cy, label, col);
    return r.x;
}

/// A slider `w` wide at `value` (0 to 1), its middle at `cy`.
pub fn slider(p: Pen, x: f32, cy: f32, w: f32, value: f32, move: *const fn (usize, f32, bool) void, arg: usize) void {
    const t = theme.now();
    const knob = x + KNOB + std.math.clamp(value, 0, 1) * (w - 2 * KNOB);
    _ = p.hit(.{ .x = x, .y = cy - 14, .w = w, .h = 28 }, .{ .slide = move, .arg = arg });
    p.box(.{ .x = x, .y = cy - 2, .w = w, .h = 4 }, 2, t.hover);
    p.box(.{ .x = x, .y = cy - 2, .w = knob - x, .h = 4 }, 2, t.primary);
    p.box(.{ .x = knob - KNOB, .y = cy - KNOB, .w = 2 * KNOB, .h = 2 * KNOB }, KNOB, t.primary);
}

/// How tall `choices` is.
pub const CHOICES: f32 = 38;

/// A few words side by side of which one is chosen, `w` wide with the top left
/// at the pen. A click gets the number of the word. They're equally wide, unless
/// one wouldn't fit: then each gets its word's width and an equal share of the rest.
/// `at` is the number of the chosen one; 0.5 is halfway from the first to the second.
pub fn choices(p: Pen, w: f32, words: []const []const u8, at: ?f32, back: Color, click: *const fn (usize) void) void {
    const t = theme.now();
    p.box(.{ .x = 0, .y = 0, .w = w, .h = CHOICES }, 5, back);

    const n: f32 = @floatFromInt(words.len);
    const room = w - 6 - 2 * (n - 1);
    var all: f32 = 0;
    var widest: f32 = 0;
    for (words) |word| {
        const one = p.width(.medium, 13, word);
        all += one;
        widest = @max(widest, one);
    }
    const equal = widest + 8 <= room / n;

    var places: [8]Rect = undefined;
    var lit: Rect = .{ .x = 0, .y = 3, .w = 0, .h = CHOICES - 6 };
    var x: f32 = 3;
    for (words, places[0..words.len], 0..) |word, *r, i| {
        const each = if (equal) room / n else p.width(.medium, 13, word) + (room - all) / n;
        r.* = .{ .x = x, .y = 3, .w = each, .h = CHOICES - 6 };
        x += each + 2;
        lit.x += r.x * nearness(at, i);
        lit.w += r.w * nearness(at, i);
    }
    if (at != null) p.box(lit, 3, t.hover);

    for (words, places[0..words.len], 0..) |word, r, i| {
        const over = p.hit(r, .{ .click = click, .arg = i });
        p.writeMid(.medium, 13, r.x + r.w / 2, r.y + r.h / 2, word, if (over) t.on else t.muted.mix(t.on, nearness(at, i)));
    }
}

/// 1 when the choice is on word `i`, less while it's on its way there.
fn nearness(at: ?f32, i: usize) f32 {
    return @max(1 - @abs((at orelse return 0) - @as(f32, @floatFromInt(i))), 0);
}

/// How wide `toggle` is.
pub const TOGGLE: f32 = 34;

/// A switch ending at `right`, its middle at `cy`.
pub fn toggle(p: Pen, right: f32, cy: f32, on: bool, click: *const fn (usize) void, arg: usize) void {
    const t = theme.now();
    const r: Rect = .{ .x = right - TOGGLE, .y = cy - 10, .w = TOGGLE, .h = 20 };
    const over = p.hit(.{ .x = r.x - 4, .y = cy - 14, .w = TOGGLE + 8, .h = 28 }, .{ .click = click, .arg = arg });

    const fill = if (on) t.primary else t.muted.alpha(0.35);
    p.box(r, 5, if (over) fill.mix(t.on, 0.15) else fill);
    p.box(.{ .x = if (on) right - 17 else r.x + 3, .y = cy - 7, .w = 14, .h = 14 }, 3, if (on) t.on_primary else t.on);
}

// What the buttons of a player do.
pub fn previous(_: usize) void {
    mpris.command("Previous");
}
pub fn playPause(_: usize) void {
    mpris.command("PlayPause");
}
pub fn next(_: usize) void {
    mpris.command("Next");
}

/// Something taller than its place, moved by the wheel or two fingers.
pub const Scroll = struct {
    y: f32 = 0,
    most: f32 = 0,

    pub fn by(s: *Scroll, amount: f32) void {
        s.y = std.math.clamp(s.y + amount, 0, s.most);
    }

    /// Call before drawing `content` points of height in `r`. Draw at the pen
    /// this returns, then `unclip` with the rest.
    pub fn begin(s: *Scroll, p: Pen, r: Rect, content: f32) struct { Pen, [4]f32 } {
        s.most = @max(content - r.h, 0);
        s.y = @min(s.y, s.most);

        if (s.most > 0) {
            const h = @max(r.h * r.h / content, 24);
            const y = r.y + (r.h - h) * s.y / s.most;
            p.box(.{ .x = r.x + r.w - 3, .y = y, .w = 3, .h = h }, 1.5, theme.now().muted.alpha(0.45));
        }
        return .{ p.at(r.x, r.y - s.y), p.clip(r) };
    }
};
