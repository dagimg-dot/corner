//! `corner lock`: the lock screen, a program of its own. The compositor
//! shows nothing but our surfaces until we say the password was right. If we
//! crash it stays locked, and a new `corner lock` takes over.
//!
//! Every screen gets the wallpaper and the glass clock. The one with the
//! keyboard also gets the password field and the music.
//!
//! `corner login` is the same screen before anyone is logged in, with a power
//! button and no music. greetd starts it, in a niri with nothing else in it: see
//! src/setup.
const std = @import("std");
const c = @import("platform").c;
const wl = @import("platform").wl;
const globals = @import("platform").globals;
const job = @import("platform").job;
const loop = @import("platform").loop;
const input = @import("draw").input;
const keyboard = @import("platform").keyboard;
const canvas = @import("draw").canvas;
const custom = @import("draw").custom;
const text = @import("draw").text;
const pics = @import("draw").pics;
const surface = @import("draw").surface;
const dbus = @import("platform").dbus;
const mpris = @import("services").mpris;
const clock = @import("services").clock;
const state = @import("platform").state;
const config = @import("platform").config;
const auth = @import("auth.zig");
const glass = @import("glass.zig");
const glassclock = @import("glassclock.zig");
const part = @import("part.zig");
const login = @import("login.zig");
const Song = @import("song.zig").Song;
const power = @import("power.zig");
const Fade = @import("fade.zig").Fade;
const Surface = surface.Surface;
const Pen = surface.Pen;

const log = std.log.scoped(.lock);
const gpa = std.heap.c_allocator;

/// Until the wallpaper is there, or when there is none.
const plain: canvas.Color = .hex(0x10131b);

var manager: ?*wl.Proxy = null;
var lock: *wl.Proxy = undefined;
var screens: std.ArrayList(*Screen) = .empty;
/// The screen with the keyboard.
var active: ?*Screen = null;
/// The password was right: the picture is fading from the desktop.
var opening = false;
/// Put the computer to sleep once every screen is covered.
var then_sleep = false;
/// What keeps the computer from sleeping until then: see `services/sleep.zig`.
var holding: c_int = -1;

const Screen = struct {
    base: part.Base,
    role: *wl.Proxy,
    wallpaper: ?*pics.Pic = null,
    /// Here, and kept until it has been painted.
    fresh: ?*pics.Pic = null,
    /// The size and scale the wallpaper was asked for, and when.
    asked: [3]u32 = .{ 0, 0, 0 },
    asked_ms: i64 = 0,
    /// The parts are there, over the wallpaper or a plain colour.
    built: bool = false,

    clock: part.Part = undefined,
    letters: ?glass.Letters = null,
    /// Seconds since the clock appeared: the light comes round once.
    shown: f32 = 0,

    login: ?*login.Login = null,
    song: ?*Song = null,
    power: ?*power.Power = null,
    fade: ?*Fade = null,

    fn create(output: *globals.Output) !void {
        const s = try gpa.create(Screen);
        errdefer gpa.destroy(s);
        s.* = .{ .base = .{ .root = undefined }, .role = undefined };
        try s.base.root.create(&root_view, output);
        errdefer s.base.root.deinit();
        try screens.ensureUnusedCapacity(gpa, 1);
        s.role = getLockSurface(lock, s.base.root.proxy, output.proxy) orelse return error.LockSurface;
        wl.listen(s.role, &role_listener, s);
        screens.appendAssumeCapacity(s);
    }

    fn destroy(s: *Screen) void {
        if (active == s) active = null;
        if (s.fade) |f| f.destroy();
        s.clear();
        pics.drop(s.wallpaper);
        pics.drop(s.fresh);
        if (s.base.back) |b| gpa.free(b.picture.px);
        wl.destroy(s.role, 0);
        s.base.root.deinit();
        _ = screens.swapRemove(std.mem.indexOfScalar(*Screen, screens.items, s).?);
        gpa.destroy(s);
    }

    /// Gets everything on the screen that isn't yet: a lock without a password
    /// field would be a trap, so what failed is tried again and nothing waits
    /// long for a picture. Returns in how many ms to call again.
    fn update(s: *Screen, ms: i64) !i64 {
        if (s.base.root.w == 0) return loop.NEVER;
        s.fit(ms);

        const patience = s.asked_ms + 700 - ms;
        if (s.wallpaper) |w| {
            if (w.state == .loading) {
                if (!s.built and patience > 0) return patience;
            } else {
                pics.drop(s.fresh);
                s.fresh = w;
                s.wallpaper = null;
                s.built = false;
            }
        }
        if (!s.built) try s.build();
        if (s.letters == null) try s.bakeClock();
        if (active == s) try s.activate();
        return loop.NEVER;
    }

    /// Asks for the wallpaper, again when the screen changed its size or scale.
    fn fit(s: *Screen, ms: i64) void {
        const root = &s.base.root;
        const want = [3]u32{ root.w, root.h, root.scale120 };
        if (std.mem.eql(u32, &want, &s.asked)) return;
        s.asked = want;
        s.asked_ms = ms;
        s.built = false;
        pics.drop(s.wallpaper);

        var key: [48]u8 = undefined;
        const own = std.fmt.bufPrint(&key, "wallpaper:{s}", .{root.output.nameText()}) catch "";
        s.wallpaper = pics.get(&.{ state.get(own) orelse "", state.get("wallpaper") orelse "" }, part.pixels(root.w, root.scale()), part.pixels(root.h, root.scale()), .cover);
    }

    /// Draws the wallpaper, or a plain colour, and clears the rest away.
    fn build(s: *Screen) !void {
        s.clear();
        const back: glass.Back = if (if (s.fresh) |f| f.picture() else null) |p| try .of(gpa, p.px, p.w, p.h) else try .of(gpa, &.{0xff10131b}, 1, 1);
        if (s.base.back) |b| gpa.free(b.picture.px);
        s.base.back = back;
        s.built = true;
        s.base.root.draw();
    }

    fn clear(s: *Screen) void {
        s.deactivate();
        if (s.letters) |*l| {
            l.deinit(gpa);
            s.clock.destroy();
        }
        s.letters = null;
    }

    fn bakeClock(s: *Screen) !void {
        const first = s.letters == null;
        if (first) try s.clock.create(&s.base, &clock_view, .{ .x = -glassclock.WIDTH / 2, .y = glassclock.TOP, .w = glassclock.WIDTH, .h = glassclock.HEIGHT });
        errdefer if (first) s.clock.destroy();

        const k = s.base.root.scale();
        const p = &s.clock;
        var a: [64]u8 = undefined;
        var b: [16]u8 = undefined;
        var e: [48]u8 = undefined;
        const baked = try glassclock.bake(gpa, s.base.back.?, s.base.unit() * k, p.r.x * k, p.r.y * k, part.pixels(p.on.w, k), part.pixels(p.on.h, k), (p.from + glassclock.WIDTH / 2 * s.base.unit()) * k, clock.now.format("%A, %B %-d", &a), clock.now.format(if (config.now.clock_24h) "%H:%M" else "%-I:%M", &b), ethiopian(&e));
        if (s.letters) |*l| l.deinit(gpa);
        s.letters = baked;
        if (first) p.show() else p.on.draw();
    }

    fn activate(s: *Screen) !void {
        if (s.login != null) return;
        s.login = try .create(&s.base);
        if (auth.at_login) s.power = power.Power.create(&s.base) catch null;
        s.updateSong();
    }

    fn deactivate(s: *Screen) void {
        if (s.login) |l| l.destroy();
        if (s.song) |m| m.destroy();
        if (s.power) |p| p.destroy();
        s.login = null;
        s.song = null;
        s.power = null;
    }

    fn updateSong(s: *Screen) void {
        const p = mpris.current();
        if (p == null or p.?.status == .stopped or p.?.title.len == 0) {
            if (s.song) |m| m.destroy();
            s.song = null;
        } else if (s.song) |m| m.update() else if (s.login != null) {
            s.song = Song.create(&s.base) catch null;
        }
    }

    /// Copies the parts onto the wallpaper, to fade as one picture.
    fn flatten(s: *Screen) ?canvas.Picture {
        const under = part.onScreen(&s.base.root) orelse return null;
        var cv = canvas.Canvas.init(@constCast(under.px), under.w, under.h);
        const parts = [_]?*part.Part{ if (s.letters != null) &s.clock else null, if (s.login) |l| &l.piece else null, if (s.song) |m| &m.piece else null, if (s.power) |p| &p.piece else null };
        for (parts) |maybe| {
            const p = maybe orelse continue;
            const pic = part.onScreen(&p.on) orelse continue;
            const k = p.on.scale();
            cv.image(pic, .{ .x = p.r.x * k, .y = p.r.y * k, .w = @floatFromInt(pic.w), .h = @floatFromInt(pic.h) }, 0);
        }
        return under;
    }
};

fn ethiopian(buf: []u8) []const u8 {
    const day = clock.now.ethiopian();
    return std.fmt.bufPrint(buf, "{s} {d}, {d}", .{ day.month, day.day, day.year }) catch "";
}

// ---- wallpaper ----

const root_view: surface.View = .{ .paint = paintRoot, .key = login.onKey, .closed = part.never };

fn paintRoot(on: *Surface, pen: Pen) void {
    const s: *Screen = @fieldParentPtr("base", @as(*part.Base, @fieldParentPtr("root", on)));
    if (s.fresh) |f| {
        defer {
            pics.drop(f);
            s.fresh = null;
        }
        if (f.picture()) |p| if (p.px.len == pen.cv.px.len) return @memcpy(pen.cv.px, p.px);
    }

    // Asked to draw again meanwhile: what's on the screen will do.
    const all: canvas.Rect = .{ .x = 0, .y = 0, .w = @floatFromInt(pen.cv.w), .h = @floatFromInt(pen.cv.h) };
    for (&on.buffers) |*b| if (b.px.len > 0 and b.px.ptr != pen.cv.px.ptr) {
        return pen.cv.image(.{ .w = b.w, .h = b.h, .px = b.px }, all, 0);
    };
    pen.cv.fillRect(all, 0, plain);
}

// ---- clock ----

const clock_view: surface.View = .{ .paint = paintClock, .step = stepClock, .closed = part.never };
/// Seconds the light takes to come round.
const SWEEP = 2;

fn screenOf(on: *Surface) *Screen {
    return @fieldParentPtr("clock", @as(*part.Part, @fieldParentPtr("on", on)));
}

fn paintClock(on: *Surface, pen: Pen) void {
    const s = screenOf(on);
    const l = s.letters orelse return;
    if (l.base.len != pen.cv.px.len) return;
    const left = 1 - @min(s.shown / SWEEP, 1);
    l.paint(pen.cv.px, glass.above + 3.4 * left * left * left);
}

fn stepClock(on: *Surface, dt: f32) bool {
    const s = screenOf(on);
    if (s.shown >= SWEEP) return false;
    s.shown += dt;
    return true;
}

// ---- the program ----

/// `what` is what follows "lock" on the command line, or "sleep".
/// A number is a descriptor to close once every screen is covered. The checker comes through
/// here so that a mistake in finding it ends in "already locked", never in the
/// success that opens the screen.
pub fn main(what: ?[]const u8) !void {
    if (what) |w| {
        if (std.mem.eql(u8, w, "check-password")) std.process.exit(auth.main());
        then_sleep = std.mem.eql(u8, w, "sleep");
        holding = std.fmt.parseInt(c_int, w, 10) catch -1;
        // Not for the programs we start: they would hold it up too.
        if (holding >= 0) _ = c.fcntl(holding, c.F_SETFD, c.FD_CLOEXEC);
    }
    try show();
}

/// `what` is what follows "login" on the command line.
pub fn greet(what: ?[]const u8) !void {
    auth.at_login = true;
    if (what) |w| if (std.mem.eql(u8, w, "check-password")) std.process.exit(auth.main());

    if (c.getenv("GREETD_SOCK") == null) return error.NotStartedByGreetd;
    if (auth.user() == null) return error.NobodyToLogIn;
    try show();
}

/// Until the password was right.
fn show() !void {
    auth.guard(&login.password);
    state.load();
    _ = config.load(); // a mistake in it leaves what we had: nothing may stop the lock
    text.fonts = try .init(gpa);

    try clock.start();
    try loop.beforeSleep(catchUp);

    globals.other = onGlobal;
    input.start();
    custom.changed = pictureCame;
    custom.apply();
    custom.readIcons();
    try globals.connect();
    if (part.subcompositor == null) return error.NoSubsurfaces;

    // From here on nothing may fail for good: the screen is locked.
    lock = doLock(manager orelse return error.NoSessionLock) orelse return error.Lock;
    wl.listen(lock, &lock_listener, null);
    globals.output_ready = outputReady;
    globals.output_gone = outputGone;
    for (globals.outputs.items) |o| outputReady(o);

    login.accepted = open;
    pics.changed = pictureCame;
    clock.changed = minuteTurned;
    mpris.changed = songChanged;
    if (!auth.at_login) {
        dbus.start() catch |err| log.warn("no session bus: {t}", .{err});
        mpris.start();
    }
    while (!(opening and faded())) try loop.turn();
}

/// Runs before every sleep, for what has no call of its own.
fn catchUp(ms: i64) i64 {
    if (opening) return loop.NEVER;
    var wait = power.tick(ms);
    for (screens.items) |s| {
        if (&s.base.root == surface.keyboard_on and active != s) {
            if (active) |old| old.deactivate();
            active = s;
        }
        wait = @min(wait, s.update(ms) catch |err| again: {
            log.err("can't draw {s}: {t}", .{ s.base.root.output.nameText(), err });
            break :again 1000;
        });
        if (s.song) |m| wait = @min(wait, m.tick());
    }

    const seen = struct {
        var caps = false;
        var layout: ?[*]const u8 = null;
    };
    const caps = keyboard.capsLock();
    const layout: ?[*]const u8 = if (keyboard.layout()) |name| name.ptr else null;
    if (caps != seen.caps or layout != seen.layout) login.draw();
    seen.caps = caps;
    seen.layout = layout;
    return wait;
}

fn outputReady(o: *globals.Output) void {
    if (opening) return;
    for (screens.items) |s| if (s.base.root.output == o) return;
    Screen.create(o) catch |err| log.err("can't cover {s}: {t}", .{ o.nameText(), err });
}

fn outputGone(o: *globals.Output) void {
    for (screens.items) |s| if (s.base.root.output == o) return s.destroy();
}

/// The photo or a cover; a wallpaper is noticed by `catchUp`.
fn pictureCame() void {
    login.draw();
    songChanged();
}

fn minuteTurned() void {
    for (screens.items) |s| if (s.letters != null) s.bakeClock() catch {};
}

fn songChanged() void {
    if (active) |s| s.updateSong();
}

/// The password was right.
fn open() void {
    opening = true;
    for (screens.items) |s| {
        const picture = s.flatten() orelse continue;
        s.fade = Fade.create(s.base.root.output, picture) catch null; // then it just disappears
    }
    _ = wl.wl_display_roundtrip(globals.display.?); // they get their sizes, and draw
    _ = wl.wl_display_roundtrip(globals.display.?); // they're up before the lock goes
    wl.destroy(lock, 2); // unlock_and_destroy
    _ = wl.wl_display_roundtrip(globals.display.?);
}

fn faded() bool {
    for (screens.items) |s| if (s.fade) |f| if (f.left > 0) return false;
    return true;
}

// ---- ext-session-lock-v1 ----

extern const ext_session_lock_manager_v1_interface: wl.Interface;
extern const ext_session_lock_v1_interface: wl.Interface;
extern const ext_session_lock_surface_v1_interface: wl.Interface;

fn onGlobal(registry: *wl.Proxy, name: u32, iface: []const u8, _: u32) void {
    if (std.mem.eql(u8, iface, "ext_session_lock_manager_v1")) {
        manager = wl.bind(registry, name, &ext_session_lock_manager_v1_interface, 1);
    } else if (std.mem.eql(u8, iface, "wl_subcompositor")) {
        part.subcompositor = wl.bind(registry, name, &part.wl_subcompositor_interface, 1);
    }
}

fn doLock(from: *wl.Proxy) ?*wl.Proxy {
    var a = [_]wl.Arg{.{ .n = 0 }};
    return wl.req(from, 1, &ext_session_lock_v1_interface, &a);
}

fn getLockSurface(from: *wl.Proxy, on: *wl.Proxy, output: *wl.Proxy) ?*wl.Proxy {
    var a = [_]wl.Arg{ .{ .n = 0 }, .{ .o = on }, .{ .o = output } };
    return wl.req(from, 1, &ext_session_lock_surface_v1_interface, &a);
}

const LockListener = extern struct {
    locked: *const fn (?*anyopaque, *wl.Proxy) callconv(.c) void,
    finished: *const fn (?*anyopaque, *wl.Proxy) callconv(.c) void,
};
const RoleListener = extern struct {
    configure: *const fn (?*anyopaque, *wl.Proxy, u32, u32, u32) callconv(.c) void,
};
const lock_listener: LockListener = .{ .locked = onLocked, .finished = onFinished };
const role_listener: RoleListener = .{ .configure = onConfigure };

/// Every screen is covered. Opening the lock before this is a protocol error.
fn onLocked(_: ?*anyopaque, _: *wl.Proxy) callconv(.c) void {
    login.ready = true;
    if (holding >= 0) _ = c.close(holding);
    if (then_sleep) job.launch(&.{ "systemctl", "suspend" });
}

/// Another lock screen is up, or the compositor ended ours.
fn onFinished(_: ?*anyopaque, _: *wl.Proxy) callconv(.c) void {
    log.err("{s}", .{if (login.ready) "the compositor ended the lock" else "already locked"});
    std.process.exit(1);
}

fn onConfigure(data: ?*anyopaque, role: *wl.Proxy, serial: u32, w: u32, h: u32) callconv(.c) void {
    const s: *Screen = @ptrCast(@alignCast(data.?));
    var a = [_]wl.Arg{.{ .u = serial }};
    _ = wl.req(role, 1, null, &a);
    s.base.root.w = w; // drawn when the wallpaper for it is there
    s.base.root.h = h;
}

test {
    _ = &main; // reaches every file, and with that every test
}
