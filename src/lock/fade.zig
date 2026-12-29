//! The lock's picture on an ordinary surface above the desktop, fading. A lock's
//! own surfaces are gone the moment it opens.
const std = @import("std");
const wl = @import("platform").wl;
const globals = @import("platform").globals;
const canvas = @import("draw").canvas;
const surface = @import("draw").surface;
const Surface = surface.Surface;

const gpa = std.heap.c_allocator;
const SECONDS = 0.25;

pub const Fade = struct {
    on: Surface,
    picture: canvas.Picture,
    left: f32 = 1,

    /// Before the lock opens. `picture` has the output's pixels.
    pub fn create(output: *globals.Output, picture: canvas.Picture) !*Fade {
        const f = try gpa.create(Fade);
        errdefer gpa.destroy(f);
        f.* = .{ .on = undefined, .picture = picture };
        const all = wl.ANCHOR_TOP | wl.ANCHOR_BOTTOM | wl.ANCHOR_LEFT | wl.ANCHOR_RIGHT;
        try f.on.init(&view, .{ .name = "corner-lock", .output = output, .layer = .overlay, .anchor = all, .w = 0, .h = 0, .zone = -1 });
        f.on.setInput(.{ .x = 0, .y = 0, .w = 0, .h = 0 });
        return f;
    }

    pub fn destroy(f: *Fade) void {
        f.on.deinit();
        gpa.destroy(f);
    }
};

const view: surface.View = .{ .paint = paint, .step = step, .closed = closed };

fn paint(on: *Surface, pen: surface.Pen) void {
    const f: *Fade = @fieldParentPtr("on", on);
    if (f.picture.px.len != pen.cv.px.len) return;
    const k: @Vector(4, u16) = @splat(@intFromFloat(f.left * 256));
    for (pen.cv.px, f.picture.px) |*to, px| {
        const v: @Vector(4, u8) = @bitCast(px);
        to.* = @bitCast(@as(@Vector(4, u8), @truncate((@as(@Vector(4, u16), v) * k) >> @splat(8))));
    }
}

fn step(on: *Surface, dt: f32) bool {
    const f: *Fade = @fieldParentPtr("on", on);
    f.left = @max(f.left - dt / SECONDS, 0);
    return f.left > 0;
}

fn closed(on: *Surface) void {
    const f: *Fade = @fieldParentPtr("on", on);
    f.left = 0;
}
