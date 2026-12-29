//! Everything goes black around Corner's mark, twice a session: at login the
//! corner is cut from a whole square and the desktop appears behind it, at the
//! end the square closes again.
const std = @import("std");
const c = @import("platform").c;
const wl = @import("platform").wl;
const globals = @import("platform").globals;
const job = @import("platform").job;
const loop = @import("platform").loop;
const surface = @import("draw").surface;
const Surface = surface.Surface;
const Pen = surface.Pen;
const theme = @import("draw").theme;
const logo = @import("ui").logo;

const gpa = std.heap.c_allocator;

const SIDE = 112;

// In ms from the start: the cut opens at login, and closes at the end. Only then
// is the command given: the system takes the desktop away at once.
const CUT = [2]f32{ 300, 800 };
const LIFT = 850;
const CLOSE = [2]f32{ 450, 850 };
const LEAVE = 1050;
/// How long it takes to become clear again.
const CLEAR = 500;
/// The computer is still on: something keeps it, maybe a question behind this.
const STUCK = 10_000;
const NOT_YET = std.math.maxInt(i64);

const Screen = struct { black: Surface, mark: Surface };

const black_view: surface.View = .{ .paint = paintBlack, .step = step, .closed = closed };
const mark_view: surface.View = .{ .paint = paintMark, .step = step, .closed = closed };

var screens: std.ArrayList(*Screen) = .empty;
var is_up = false;
/// At the end instead of at login: what to run then.
var leave: ?[]const []const u8 = null;
/// Null until it's on screen.
var began: ?i64 = null;
/// When it starts to clear.
var lift_at: i64 = NOT_YET;
var lifting = false;

/// Up at login, before there is a screen: not when the shell only started again.
pub fn start() !void {
    try loop.beforeSleep(tick);
    is_up = isLogin() catch |err| return std.log.warn("no login animation: {t}", .{err});
}

/// Whether this is the first shell of this session, which it's from now on not.
fn isLogin() !bool {
    const session = std.mem.span(c.getenv("NIRI_SOCKET") orelse return false);
    var pb: [256]u8 = undefined;
    const dir = c.getenv("XDG_RUNTIME_DIR") orelse return false;
    const display = c.getenv("WAYLAND_DISPLAY") orelse return false;
    const path = try std.mem.printSentinel(&pb, "{s}/corner-session-{s}", .{ dir, std.fs.path.basename(std.mem.span(display)) }, 0);
    var buf: [256]u8 = undefined;
    if (c.readSmall(path, &buf)) |last| if (std.mem.eql(u8, last, session)) return false;
    try c.replaceFile(path, session);
    return true;
}

/// Closes over the desktop, then runs `command`, which ends the session.
pub fn close(command: []const []const u8) void {
    if (leave != null) return;
    clear();
    is_up = true;
    leave = command;
    began = c.monoMs();
    for (globals.outputs.items) |o| ensure(o);
}

/// Covers an output while it's up.
pub fn ensure(o: *globals.Output) void {
    if (!is_up) return;
    for (screens.items) |s| if (s.black.output == o) return;
    add(o) catch |err| std.log.err("curtain: {t}", .{err});
}

fn add(o: *globals.Output) !void {
    try screens.ensureUnusedCapacity(gpa, 1);
    const s = try gpa.create(Screen);
    errdefer gpa.destroy(s);
    const all = wl.ANCHOR_TOP | wl.ANCHOR_BOTTOM | wl.ANCHOR_LEFT | wl.ANCHOR_RIGHT;
    try s.black.init(&black_view, .{ .name = "corner-curtain", .output = o, .layer = .overlay, .anchor = all, .w = 0, .h = 0, .zone = -1, .flat = true });
    errdefer s.black.deinit();
    try s.mark.init(&mark_view, .{ .name = "corner-curtain-mark", .output = o, .layer = .overlay, .anchor = 0, .w = SIDE, .h = SIDE, .zone = -1 });

    // At login the desktop is already there to use.
    if (leave == null) for ([_]*Surface{ &s.black, &s.mark }) |on| on.setInput(.{ .x = 0, .y = 0, .w = 0, .h = 0 });
    screens.appendAssumeCapacity(s);
}

/// Its output went away.
pub fn forget(o: *globals.Output) void {
    for (screens.items, 0..) |s, i| if (s.black.output == o) return take(i);
}

fn closed(on: *Surface) void {
    forget(on.output);
}

fn take(i: usize) void {
    const s = screens.swapRemove(i);
    s.mark.deinit();
    s.black.deinit();
    gpa.destroy(s);
}

fn clear() void {
    while (screens.items.len > 0) take(0);
    is_up = false;
    leave = null;
    began = null;
    lift_at = NOT_YET;
    lifting = false;
}

fn tick(ms: i64) i64 {
    if (!is_up) return loop.NEVER;
    const from = began orelse return loop.NEVER;
    if (leave) |command| if (lift_at == NOT_YET) {
        if (ms < from + LEAVE) return from + LEAVE - ms;
        lift_at = ms + STUCK;
        _ = job.run(command, "", left, 0);
    };

    if (ms < lift_at) return lift_at - ms;
    if (ms >= lift_at + CLEAR) {
        clear();
        return loop.NEVER;
    }
    if (!lifting) {
        lifting = true;
        for (screens.items) |s| {
            s.black.draw();
            s.mark.draw();
        }
    }
    return lift_at + CLEAR - ms;
}

/// The command is done. When it didn't work the desktop comes back.
fn left(_: usize, ok: bool, _: []const u8) void {
    if (!ok) lift_at = c.monoMs();
}

// ---- drawing ----

fn step(_: *Surface, _: f32) bool {
    const from = began orelse return true;
    return lifting or c.monoMs() < from + LEAVE;
}

/// How far `ms` is from the first to the second, from 0 to 1.
fn share(ms: i64, first: f32, second: f32) f32 {
    return std.math.clamp((@as(f32, @floatFromInt(ms)) - first) / (second - first), 0, 1);
}

/// Slow at both ends.
fn smooth(x: f32) f32 {
    return x * x * (3 - 2 * x);
}

fn paintBlack(_: *Surface, p: Pen) void {
    const now = c.monoMs();
    if (began == null) {
        began = now;
        lift_at = now + LIFT;
    }
    const come = if (leave != null) smooth(share(now - began.?, 0, 300)) else 1;
    p.box(.{ .x = 0, .y = 0, .w = 1, .h = 1 }, 0, .{ .r = 0, .g = 0, .b = 0, .a = come * (1 - smooth(share(now - lift_at, 0, CLEAR))) });
}

fn paintMark(_: *Surface, p: Pen) void {
    const now = c.monoMs();
    const at = now - (began orelse return);
    p.cv.fade = share(at, 50, 300) * (1 - share(now - lift_at, 0, CLEAR * 0.6));
    const cut = if (leave != null) 1 - smooth(share(at, CLOSE[0], CLOSE[1])) else 1 - std.math.pow(f32, 1 - share(at, CUT[0], CUT[1]), 3);
    logo.drawCut(p, SIDE, cut, .hex(0xffffff), theme.dark.primary);
}

test "the square is cut at login, and whole at the end before the command" {
    try std.testing.expectEqual(1, share(LIFT, CUT[0], CUT[1]));
    try std.testing.expectEqual(1, share(LEAVE, CLOSE[0], CLOSE[1]));
    try std.testing.expectEqual(0, share(-5, 0, 300));
}
