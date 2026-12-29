//! A box with facts in it: its name, a value, and usually a chart below them.
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Color = @import("draw").canvas.Color;
const theme = @import("draw").theme;

/// Inside a card, on every side, and between the title and what's below it.
pub const PAD: f32 = 12;
pub const LINE: f32 = 16;

pub fn box(p: Pen, w: f32, h: f32) void {
    p.box(.{ .x = 0, .y = 0, .w = w, .h = h }, 5, theme.now().raised);
}

/// Its name at the start of the first line, `w` wide, and its value at the end.
pub fn title(p: Pen, w: f32, name: []const u8, value: []const u8) void {
    _ = p.write(.semibold, 13, PAD, PAD + LINE / 2, name, theme.now().on);
    p.writeEnd(.text, 13, PAD + w, PAD + LINE / 2, value, theme.now().on);
}

/// What is still empty in a chart. Mixed here: a solid colour is far quicker to
/// draw than one that lets the box shine through.
pub fn empty() Color {
    return theme.now().raised.mix(theme.now().on, 0.12);
}
