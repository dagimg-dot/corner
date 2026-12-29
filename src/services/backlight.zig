//! Notices when something changes the screen's brightness.
const std = @import("std");
const c = @import("platform").c;
const loop = @import("platform").loop;
const machine = @import("machine.zig");

pub var changed: *const fn () void = loop.nothing;

pub fn start() !void {
    const fd = c.inotify_init1(c.O_NONBLOCK | c.O_CLOEXEC);
    if (fd < 0) return error.Inotify;
    errdefer _ = c.close(fd);

    inline for (machine.BACKLIGHTS) |name| {
        if (c.inotify_add_watch(fd, "/sys/class/backlight/" ++ name ++ "/brightness", c.IN_MODIFY) >= 0) return loop.watch(fd, read);
    }
    return error.NoBacklight;
}

fn read(fd: c_int) void {
    var events: [1024]u8 = undefined;
    while (c.read(fd, &events, events.len) > 0) {}
    changed();
}
