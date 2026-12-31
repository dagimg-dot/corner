//! The event loop. A part of the program says once what it waits for: a file
//! descriptor, or a time. Everything runs on this one thread, but for slow files:
//! see aside.zig.
const std = @import("std");
const c = @import("c.zig");
const wl = @import("wl.zig");
const globals = @import("globals.zig");

const gpa = std.heap.c_allocator;

const Watch = struct { fd: c_int, events: c_short, ready: *const fn (c_int) void };
const Repeat = struct { seconds: i64, last: i64, f: *const fn () void };

var watches: std.ArrayList(Watch) = .empty;
var repeats: std.ArrayList(Repeat) = .empty;
var sleepers: std.ArrayList(*const fn (i64) i64) = .empty;

/// For the hooks nobody listens to.
pub fn nothing() void {}

/// Calls `ready` whenever `fd` has something to read, or was closed.
pub fn watch(fd: c_int, ready: *const fn (c_int) void) !void {
    try watchFor(fd, c.POLLIN, ready);
}

/// The same for another event: a socket that is connecting becomes writable.
pub fn watchFor(fd: c_int, events: c_short, ready: *const fn (c_int) void) !void {
    try watches.append(gpa, .{ .fd = fd, .events = events, .ready = ready });
}

pub fn unwatch(fd: c_int) void {
    for (watches.items, 0..) |w, i| if (w.fd == fd) {
        _ = watches.swapRemove(i);
        return;
    };
}

/// Calls `f` on whole multiples of `seconds`, so a clock turns on the minute.
pub fn every(seconds: i64, f: *const fn () void) !void {
    try repeats.append(gpa, .{ .seconds = seconds, .last = @divFloor(c.time(null), seconds), .f = f });
}

/// What `beforeSleep` functions return when they don't need to be called.
pub const NEVER = std.math.maxInt(i32);

/// Calls `f` before every sleep, with the time in ms. It returns in how many
/// ms it wants to be called again at the latest.
pub fn beforeSleep(f: *const fn (i64) i64) !void {
    try sleepers.append(gpa, f);
}

/// Runs until the compositor goes away.
pub fn run() !void {
    while (true) try turn();
}

/// Sleeps once, until something happens, and handles that.
pub fn turn() !void {
    var wait: i64 = NEVER;
    const ms = c.monoMs();
    for (sleepers.items) |f| wait = @min(wait, f(ms));
    const now = c.time(null);
    for (repeats.items) |r| wait = @min(wait, (r.seconds - @mod(now, r.seconds)) * 1000);

    const display = globals.display;
    if (display) |d| {
        while (wl.wl_display_prepare_read(d) != 0) _ = wl.wl_display_dispatch_pending(d);
        _ = wl.wl_display_flush(d);
    }

    // A copy: the functions called below may add and remove watches.
    var fds_buf: [64]c.pollfd = undefined;
    fds_buf[0] = .{ .fd = if (display) |d| wl.wl_display_get_fd(d) else -1, .events = c.POLLIN };
    // Those that don't fit get their turn when others are done.
    const n: usize = @min(watches.items.len, fds_buf.len - 1);
    for (watches.items[0..n], fds_buf[1..][0..n]) |w, *f| f.* = .{ .fd = w.fd, .events = w.events };
    const fds = fds_buf[0 .. n + 1];
    const r = c.poll(fds.ptr, fds.len, @intCast(@max(wait, 0)));

    if (display) |d| {
        if (r > 0 and fds[0].revents & c.POLLIN != 0) {
            if (wl.wl_display_read_events(d) < 0) return error.DisplayLost;
        } else wl.wl_display_cancel_read(d);
        if (wl.wl_display_dispatch_pending(d) < 0) {
            std.log.err("Wayland protocol error {d}", .{wl.wl_display_get_error(d)});
            return error.ProtocolError;
        }
        if (r > 0 and fds[0].revents & (c.POLLHUP | c.POLLERR) != 0) return error.DisplayLost;
    }
    if (r < 0) return; // a signal

    for (repeats.items) |*p| {
        const at = @divFloor(c.time(null), p.seconds);
        if (at != p.last) {
            p.last = at;
            p.f();
        }
    }
    for (fds[1..]) |f| if (f.revents != 0) {
        for (watches.items) |w| if (w.fd == f.fd) break w.ready(f.fd);
    };
}
