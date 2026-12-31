//! The login screen's power button, a round glass in the corner. A click opens it
//! to sleep, restart and shut down, as far as this computer can do them now.
const std = @import("std");
const c = @import("platform").c;
const job = @import("platform").job;
const loop = @import("platform").loop;
const canvas = @import("draw").canvas;
const surface = @import("draw").surface;
const Spring = @import("draw").spring.Spring;
const login = @import("login.zig");
const part = @import("part.zig");
const Base = part.Base;
const Part = part.Part;
const Surface = surface.Surface;
const Pen = surface.Pen;

const gpa = std.heap.c_allocator;
const white: canvas.Color = .hex(0xffffff);

/// How long it stays open, in ms, and how long opening takes, in seconds.
const PATIENCE = 5000;
const OPENING = 0.15;

const Action = struct {
    name: []const u8,
    w: f32,
    verb: []const u8,
    doing: []const u8,
    failed: []const u8,
};

/// In the order of `ASK`.
const actions = [_]Action{
    .{ .name = "Sleep", .w = 60, .verb = "suspend", .doing = "Going to sleep", .failed = "The computer couldn't go to sleep." },
    .{ .name = "Restart", .w = 70, .verb = "reboot", .doing = "Restarting", .failed = "The computer couldn't restart." },
    .{ .name = "Shut down", .w = 88, .verb = "poweroff", .doing = "Shutting down", .failed = "The computer couldn't be shut down." },
};

/// Asks logind what can be done, a line for each.
const ASK =
    \\for what in Suspend Reboot PowerOff; do
    \\    busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager Can$what || echo
    \\done
;

const Can = [actions.len]bool;

var can: Can = @splat(false);
var shown: ?*Power = null;
/// When it closes again.
var closes_at: ?i64 = null;
/// What the computer is about to do.
var doing: ?usize = null;

pub const Power = struct {
    piece: Part,
    round: part.Pane,
    /// Not there while nothing can be done.
    wide: ?part.Pane = null,
    /// From round to wide, 0 to 1.
    open: f32 = 0,
    /// Under the pointer. It glides from one name to the next.
    light: struct { shown: Spring = .amount, middle: Spring = .place, wide: Spring = .place } = .{},

    const SIDE = 34;
    /// Between the glass and what's in it.
    const PAD = 4;
    /// The longest `doing` needs this much.
    const LEAST = 112;
    const LONGEST = blk: {
        var sum: f32 = PAD + SIDE;
        for (actions) |a| sum += a.w;
        break :blk sum;
    };

    /// From the edges of the screen to the glass.
    const MARGIN = 20;
    const W = LONGEST + 2 * part.PANE_PAD;
    const H = SIDE + 2 * part.PANE_PAD;
    const ROUND: canvas.Rect = .{ .x = W - part.PANE_PAD - SIDE, .y = part.PANE_PAD, .w = SIDE, .h = SIDE };

    pub fn create(base: *Base) !*Power {
        const p = try gpa.create(Power);
        errdefer gpa.destroy(p);
        p.* = .{ .piece = undefined, .round = undefined };

        const edge = @as(f32, @floatFromInt(base.root.w)) / 2 / base.unit();
        try p.piece.create(base, &view, .{ .x = edge - MARGIN + part.PANE_PAD - W, .y = MARGIN - part.PANE_PAD, .w = W, .h = H });
        errdefer p.piece.destroy();
        p.round = try p.piece.smoked(ROUND, SIDE / 2);

        p.fit();
        p.piece.show();
        shown = p;
        ask();
        return p;
    }

    pub fn destroy(p: *Power) void {
        shown = null;
        gpa.free(p.round.px);
        if (p.wide) |w| gpa.free(w.px);
        p.piece.destroy();
        gpa.destroy(p);
    }

    /// Makes the glass as wide as what can be done.
    fn fit(p: *Power) void {
        if (p.wide) |w| gpa.free(w.px);
        p.wide = if (roomFor(can) == 0) null else p.piece.smoked(wideFor(can), SIDE / 2) catch null;
    }

    fn wideFor(which: Can) canvas.Rect {
        const w = PAD + roomFor(which) + SIDE;
        return .{ .x = ROUND.x + SIDE - w, .y = ROUND.y, .w = w, .h = SIDE };
    }
};

/// How wide the names are together. 0 when nothing can be done.
fn roomFor(which: Can) f32 {
    var sum: f32 = 0;
    for (actions, which) |a, yes| {
        if (yes) sum += a.w;
    }
    return if (sum == 0) 0 else @max(sum, Power.LEAST);
}

/// Closes it when nothing was clicked for a while. Returns in how many ms to call again.
pub fn tick(ms: i64) i64 {
    const at = closes_at orelse return loop.NEVER;
    if (ms < at) return at - ms;
    closes_at = null;
    draw();
    return loop.NEVER;
}

fn draw() void {
    if (shown) |p| p.piece.on.draw();
}

fn ask() void {
    _ = job.run(&.{ "sh", "-c", ASK }, "", told, 0);
}

fn told(_: usize, _: bool, said: []const u8) void {
    const now = parse(said);
    if (std.mem.eql(bool, &now, &can)) return;
    can = now;
    const p = shown orelse return;
    p.fit();
    draw();
}

/// Only a plain yes counts: the others want a password, or can't be done.
fn parse(said: []const u8) Can {
    var out: Can = @splat(false);
    var lines = std.mem.splitScalar(u8, said, '\n');
    for (&out) |*yes| yes.* = std.mem.eql(u8, lines.next() orelse "", "s \"yes\"");
    return out;
}

fn toggle(_: usize) void {
    if (closes_at == null) {
        closes_at = c.monoMs() + PATIENCE;
        ask(); // it may have changed
    } else closes_at = null;
    draw();
}

fn act(i: usize) void {
    closes_at = null;
    doing = i;
    _ = job.run(&.{ "systemctl", actions[i].verb }, "", answered, i);
    draw();
}

/// After a restart or shutdown that works we're gone soon. Sleep comes back here.
fn answered(i: usize, ok: bool, _: []const u8) void {
    if (ok and !std.mem.eql(u8, actions[i].verb, "suspend")) return;
    doing = null;
    if (!ok) login.complain(actions[i].failed);
    draw();
}

const view: surface.View = .{ .paint = paint, .step = step, .closed = part.never };

fn step(on: *Surface, dt: f32) bool {
    const p: *Power = @fieldParentPtr("piece", @as(*Part, @fieldParentPtr("on", on)));
    const to = goal();
    p.open = if (to > p.open) @min(p.open + dt / OPENING, to) else @max(p.open - dt / OPENING, to);

    var moving = p.open != to;
    for ([_]*Spring{ &p.light.shown, &p.light.middle, &p.light.wide }) |v| if (v.step(dt)) {
        moving = true;
    };
    return moving;
}

fn goal() f32 {
    return if (doing != null or closes_at != null) 1 else 0;
}

fn paint(on: *Surface, view_pen: Pen) void {
    const p: *Power = @fieldParentPtr("piece", @as(*Part, @fieldParentPtr("on", on)));
    const wide = p.wide orelse return;
    const pen = part.layout(view_pen, &p.piece);
    const cy = Power.ROUND.y + Power.SIDE / 2;
    p.light.shown.target = 0;

    pen.cv.fade = 1 - p.open;
    if (p.open < 1) p.round.draw(pen, 0);
    pen.cv.fade = p.open;
    if (p.open > 0 or goal() == 1) { // at once, so that no quick click is lost
        wide.draw(pen, 0);
        paintActions(p, view_pen, cy);
    }

    pen.cv.fade = 1;
    if (doing == null and part.hit(view_pen, &p.piece, Power.ROUND, .{ .click = toggle })) pointAt(p, Power.ROUND);
    pen.icon(.power, 17, Power.ROUND.x + Power.SIDE / 2, cy, white);
    paintLight(p, pen);
}

fn paintActions(p: *Power, view_pen: Pen, cy: f32) void {
    const pen = part.layout(view_pen, &p.piece);
    const box = Power.wideFor(can);
    const room = roomFor(can);
    if (doing) |i| return pen.writeMid(.semibold, 13, box.x + Power.PAD + room / 2, cy, actions[i].doing, white);

    // What's left over when there are few goes to each alike.
    var used: f32 = 0;
    var n: f32 = 0;
    for (actions, can) |a, yes| {
        if (!yes) continue;
        used += a.w;
        n += 1;
    }

    var x = box.x + Power.PAD;
    for (actions, can, 0..) |a, yes, i| {
        if (!yes) continue;
        const r: canvas.Rect = .{ .x = x, .y = box.y, .w = a.w + (room - used) / n, .h = Power.SIDE };
        x += r.w;
        if (goal() == 1 and part.hit(view_pen, &p.piece, r, .{ .click = act, .arg = i })) pointAt(p, r);
        pen.writeMid(.semibold, 13, r.x + r.w / 2, cy, a.name, white);
    }
}

fn pointAt(p: *Power, r: canvas.Rect) void {
    const l = &p.light;
    l.middle.target = r.x + r.w / 2;
    l.wide.target = r.w;
    l.shown.target = 1;

    // The first one appears in its place.
    if (l.shown.x > 0) return;
    l.middle.jump(l.middle.target);
    l.wide.jump(l.wide.target);
}

/// White on white, so it can go over the names.
fn paintLight(p: *Power, pen: Pen) void {
    const l = &p.light;
    const in = 4;
    const h = Power.SIDE - 2 * in;

    // On a name it's gone as soon as the glass is.
    pen.cv.fade = if (l.middle.x < Power.ROUND.x) @min(l.shown.x, p.open) else l.shown.x;
    pen.box(.{ .x = l.middle.x - l.wide.x / 2 + in / 2, .y = Power.ROUND.y + in, .w = l.wide.x - in, .h = h }, h / 2, white.alpha(0.16));
    pen.cv.fade = 1;
}

test "only what logind allows without a password" {
    try std.testing.expectEqual(Can{ true, true, true }, parse("s \"yes\"\ns \"yes\"\ns \"yes\"\n"));
    try std.testing.expectEqual(Can{ false, false, true }, parse("s \"na\"\ns \"challenge\"\ns \"yes\"\n"));
    try std.testing.expectEqual(Can{ false, true, false }, parse("\ns \"yes\"\n\n")); // a call that failed
    try std.testing.expectEqual(Can{ false, false, false }, parse(""));
}
