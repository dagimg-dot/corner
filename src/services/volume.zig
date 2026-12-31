//! The default sink's volume, from `c/volume.c` (libpulse on its own thread).
//! Changes arrive as a count on an eventfd the main loop polls.
const std = @import("std");
const c = @import("platform").c;
const loop = @import("platform").loop;

extern fn jd_volume_start(fd: c_int) c_int;
extern fn jd_volume_get(v: *f32, muted: *c_int, ready: *c_int, output: *u32) void;
extern fn jd_volume_set(v: f32) void;
extern fn jd_volume_toggle_mute() void;
extern fn jd_volume_reconnect() void;
extern fn eventfd(initval: c_uint, flags: c_int) c_int;

const EFD_NONBLOCK: c_int = 0o4000;
const EFD_CLOEXEC: c_int = 0o2000000;

pub var state: struct {
    ready: bool = false,
    level: f32 = 0,
    muted: bool = false,
    /// Which output that is the level of.
    output: u32 = 0,
} = .{};
/// Called when it's different.
pub var changed: *const fn () void = loop.nothing;

pub fn start() !void {
    const fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (fd < 0) return error.EventFd;
    if (jd_volume_start(fd) < 0) return std.log.warn("no thread for PulseAudio: no volume", .{});
    try loop.watch(fd, ready);
    try loop.every(3, reconnect);
}

fn ready(fd: c_int) void {
    var b: [8]u8 = undefined;
    _ = c.read(fd, &b, b.len);
    var v: f32 = 0;
    var m: c_int = 0;
    var r: c_int = 0;
    var o: u32 = 0;
    jd_volume_get(&v, &m, &r, &o);
    if ((r != 0) == state.ready and (m != 0) == state.muted and o == state.output and @abs(v - state.level) <= 0.001) return;
    state = .{ .ready = r != 0, .level = v, .muted = m != 0, .output = o };
    changed();
}

/// Tries again when the sound server went away (a PipeWire restart).
fn reconnect() void {
    if (!state.ready) jd_volume_reconnect();
}

/// From 0 to 1. Shown at once, without waiting for the sound server.
pub fn set(to: f32) void {
    state.level = std.math.clamp(to, 0, 1);
    jd_volume_set(state.level);
    changed();
}

pub fn toggleMute() void {
    jd_volume_toggle_mute();
}
