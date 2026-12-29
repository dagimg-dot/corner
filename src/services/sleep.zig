//! Locks the screen before the computer sleeps: when the lid closes, or anything
//! else asks for it. logind waits for whoever holds one of its "inhibitors", a
//! file descriptor. The lock inherits ours and lets go once every screen is
//! covered. If it can't lock it ends, and the descriptor with it.
const std = @import("std");
const c = @import("platform").c;
const dbus = @import("platform").dbus;
const job = @import("platform").job;

const LOGIND = "org.freedesktop.login1";
const PATH = "/org/freedesktop/login1";
const MANAGER = "org.freedesktop.login1.Manager";

var inhibitor: c_int = -1;

pub fn start() void {
    const b = dbus.connectSystem() orelse return std.log.err("no system bus: the screen won't lock before sleep", .{});
    _ = dbus.sd_bus_add_match(b, null, "type='signal',sender='" ++ LOGIND ++ "',interface='" ++ MANAGER ++ "',member='PrepareForSleep'", onSleep, null);
    hold();
}

fn hold() void {
    _ = dbus.sd_bus_call_method_async(dbus.system orelse return, null, LOGIND, PATH, MANAGER, "Inhibit", onInhibitor, null, "ssss", "sleep", "corner", "Lock before sleep", "delay");
}

fn onInhibitor(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    var fd: c_int = -1;
    if (dbus.sd_bus_message_is_method_error(m, null) > 0 or dbus.sd_bus_message_read(m, "h", &fd) <= 0) {
        std.log.err("logind won't wait for us: the screen may lock late before sleep", .{});
        return 1;
    }
    letGo();
    inhibitor = c.fcntl(fd, c.F_DUPFD_CLOEXEC, @as(c_int, 3)); // the message closes its own
    return 1;
}

fn onSleep(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    var going: c_int = 0;
    if (dbus.sd_bus_message_read(m, "b", &going) <= 0) return 0;
    if (going == 0) {
        hold(); // awake again: ready for the next time
        return 0;
    }

    if (inhibitor >= 0) _ = c.fcntl(inhibitor, c.F_SETFD, @as(c_int, 0));
    var buf: [12]u8 = undefined;
    job.launch(&.{ "/proc/self/exe", "lock", std.fmt.bufPrint(&buf, "{d}", .{inhibitor}) catch unreachable });
    letGo();
    return 0;
}

fn letGo() void {
    if (inhibitor >= 0) _ = c.close(inhibitor);
    inhibitor = -1;
}
