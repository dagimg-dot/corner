//! The rows that lists of details are made of.
const surface = @import("draw").surface;
const Pen = surface.Pen;
const text = @import("draw").text;
const theme = @import("draw").theme;
const controls = @import("controls.zig");

pub const ROW: f32 = 40;
pub const HEADING: f32 = 30;
pub const FACT: f32 = 24;
const PAD: f32 = 10;

pub const Row = struct {
    icon: text.Icon,
    /// In use: its icon lights up.
    on: bool = false,
    text: []const u8,
    detail: []const u8 = "",
    /// The detail says what went wrong.
    failed: bool = false,
    mark: ?text.Icon = null,
    /// Words at the end that can be clicked on their own.
    button: ?struct { []const u8, *const fn (usize) void } = null,
    click: ?*const fn (usize) void = null,
    arg: usize = 0,
};

/// Draws a row `w` wide with its top at `y`. Returns where the next one starts.
pub fn row(p: Pen, y: f32, w: f32, r: Row) f32 {
    const t = theme.now();
    const cy = y + ROW / 2;
    if (r.click) |f| {
        const box: surface.Rect = .{ .x = 0, .y = y, .w = w, .h = ROW };
        if (p.hit(box, .{ .click = f, .arg = r.arg })) p.box(box, 5, t.hover);
    }
    p.icon(r.icon, 18, PAD + 9, cy, if (r.on) t.primary else t.on);

    var right = w - PAD;
    if (r.button) |b| right = controls.wordButton(p, b[0], 12.5, right, cy, t.on, b[1], r.arg) - 4;
    if (r.mark) |m| {
        p.icon(m, 15, right - 7.5, cy, if (r.on) t.primary else t.muted);
        right -= 15 + 8;
    }
    if (r.detail.len > 0) {
        p.writeEnd(.text, 12, right, cy, r.detail, if (r.failed) t.red else t.muted);
        right -= p.width(.text, 12, r.detail) + 10;
    }
    const x = PAD + 18 + 10;
    _ = p.writeFit(if (r.on) .semibold else .text, 13.5, x, cy, right - x, r.text, t.on);
    return y + ROW;
}

pub fn heading(p: Pen, y: f32, words: []const u8) f32 {
    _ = p.write(.semibold, 12.5, PAD, y + HEADING - 10, words, theme.now().muted);
    return y + HEADING;
}

pub fn fact(p: Pen, y: f32, w: f32, name: []const u8, value: []const u8) f32 {
    _ = p.write(.text, 13, PAD, y + FACT / 2, name, theme.now().muted);
    p.writeEnd(.text, 13, w - PAD, y + FACT / 2, value, theme.now().on);
    return y + FACT;
}
