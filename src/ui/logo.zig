//! Corner's mark: a big piece that never moves, and a small one that says what
//! is going on. It's drawn where there is nothing else to show, or not yet.
const std = @import("std");
const canvas = @import("draw").canvas;
const surface = @import("draw").surface;
const Pen = surface.Pen;
const theme = @import("draw").theme;

// On a square of 96: a quarter of a circle around the bottom right corner, and
// what a circle this much larger leaves of the rest.
const WHOLE: f32 = 96;
const CUT: f32 = 106;

pub const Pose = enum {
    here,
    /// Something is turned off.
    off,
    /// Flying off, again and again.
    looking,
    /// Nothing is close enough.
    far,
    moon,
    record,
};

/// The mark `side` wide from (x, y) on. `away` is how far the small piece is
/// from its place, up and to the left.
pub fn draw(p: Pen, pose: Pose, x: f32, y: f32, side: f32, away: f32, big: canvas.Color, small: canvas.Color, behind: canvas.Color) void {
    const q: Mark = .{ .p = p, .x = x, .y = y, .k = side / WHOLE };
    const square = [4]f32{ 0, 0, WHOLE, WHOLE };
    q.part(square, .{ WHOLE, WHOLE, WHOLE }, null, big);

    switch (pose) {
        .here, .record => q.small(away, 1, small.alpha(1 - away / FAR)),
        .off => q.small(0, 1, big.alpha(0.2)),
        .far => q.small(14, 0.5, small),
        .moon => q.part(.{ -16, -16, 28, 28 }, .{ 6, 6, 22 }, .{ 17.5, -2, 17 }, small),
        .looking => {
            // It lights up in its place, waits, and goes.
            const at = time / LASTS;
            const gone = std.math.clamp((at - 0.45) / 0.55, 0, 1);
            q.small(20 * gone, 1, small.alpha(@min(at / 0.25, 1) * (1 - gone)));
        },
    }
    if (pose == .record) {
        for ([_]f32{ 80, 66, 52 }) |r| q.part(square, .{ WHOLE, WHOLE, r + 0.8 }, .{ WHOLE, WHOLE, r - 0.8 }, behind.alpha(0.28));
        q.part(square, .{ WHOLE, WHOLE, 24 }, null, small);
    }
}

/// The mark on its way from a whole square, at 0, to its two pieces, at 1.
pub fn drawCut(p: Pen, side: f32, cut: f32, big: canvas.Color, small: canvas.Color) void {
    const square: surface.Rect = .{ .x = 0, .y = 0, .w = side, .h = side };
    p.cut(square, .{ .x = side, .y = side, .r = side }, null, big);
    p.cut(square, null, .{ .x = side, .y = side, .r = side * (1 + cut * (CUT / WHOLE - 1)) }, small);
}

/// The mark over a whole picture: the big piece rises from its corner, the small
/// one is the rest.
pub fn fill(cv: *canvas.Canvas, small: canvas.Color, between: canvas.Color, big: canvas.Color) void {
    const w: f32 = @floatFromInt(cv.w);
    const h: f32 = @floatFromInt(cv.h);
    const side = @min(w, h);
    cv.fillRect(.{ .x = 0, .y = 0, .w = w, .h = h }, 0, small);
    for ([_]f32{ side * CUT / WHOLE, side }, [_]canvas.Color{ between, big }) |r, col| {
        cv.cut(.{ .x = w - r, .y = h - r, .w = r, .h = r }, .{ .x = w, .y = h, .r = r }, null, col);
    }
}

/// From where the small piece comes when it drops into its place.
const FAR: f32 = 22;

const Mark = struct {
    p: Pen,
    x: f32,
    y: f32,
    k: f32,

    /// The part of a box (left, top, right, bottom) in one circle and outside another.
    fn part(q: Mark, box: [4]f32, in: ?[3]f32, out: ?[3]f32, col: canvas.Color) void {
        q.p.cut(
            .{ .x = q.x + box[0] * q.k, .y = q.y + box[1] * q.k, .w = (box[2] - box[0]) * q.k, .h = (box[3] - box[1]) * q.k },
            if (in) |c| q.circle(c) else null,
            if (out) |c| q.circle(c) else null,
            col,
        );
    }

    fn circle(q: Mark, c: [3]f32) canvas.Circle {
        return .{ .x = q.x + c[0] * q.k, .y = q.y + c[1] * q.k, .r = c[2] * q.k };
    }

    fn small(q: Mark, away: f32, size: f32, col: canvas.Color) void {
        const corner = WHOLE * size - away;
        q.part(.{ -away, -away, corner, corner }, null, .{ corner, corner, CUT * size }, col);
    }
};

/// One round of `looking`, in seconds.
const LASTS: f32 = 1.3;
/// Where it is: everything that looks moves together.
var time: f32 = 0;

/// Moves `looking` on. For the `step` of what shows it, which goes on for as long.
pub fn look(dt: f32) bool {
    time = @mod(time + dt, LASTS);
    return true;
}

pub const Empty = struct {
    pose: Pose = .here,
    side: f32 = 52,
    /// From 1, far off, to 0, in its place.
    away: f32 = 0,
    words: []const u8,
    more: []const u8 = "",
    /// Shows a button that turns it on.
    turn_on: ?*const fn (usize) void = null,
    /// What it's drawn on.
    behind: canvas.Color,
};

const GAP: f32 = 18;
const LINE: f32 = 18;
const BUTTON: f32 = 32;

/// The mark with its words, in the middle of a place `w` by `h`.
pub fn empty(p: Pen, w: f32, h: f32, o: Empty) void {
    const t = theme.now();
    const tall = o.side + GAP + LINE + (if (o.more.len > 0) LINE + 4 else 0) + (if (o.turn_on != null) GAP + BUTTON else 0);
    const mid = w / 2;
    var y = p.snap((h - tall) / 2);
    draw(p, o.pose, p.snap(mid - o.side / 2), y, o.side, o.away * FAR, t.on, t.primary, o.behind);

    y += o.side + GAP;
    const alone = o.more.len == 0;
    p.writeMid(if (alone) .text else .medium, 14, mid, y + LINE / 2, o.words, if (alone) t.muted else t.on);
    y += LINE;
    if (!alone) {
        p.writeMid(.text, 13, mid, y + 4 + LINE / 2, o.more, t.muted);
        y += LINE + 4;
    }
    if (o.turn_on) |click| {
        const r: surface.Rect = .{ .x = mid - 40, .y = y + GAP, .w = 80, .h = BUTTON };
        p.box(r, 5, if (p.hit(r, .{ .click = click })) t.primary.mix(t.on, 0.15) else t.primary);
        p.writeMid(.semibold, 13, mid, r.y + BUTTON / 2, "Turn on", t.on_primary);
    }
}
