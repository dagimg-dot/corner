//! The session bus, and the system's, through libsystemd's sd-bus.
const std = @import("std");
const loop = @import("loop.zig");

pub const Bus = opaque {};
pub const Message = opaque {};
pub const Error = opaque {};
/// Returns below 0 for an error, 0 when it isn't for this handler, 1 when done.
pub const Handler = *const fn (*Message, ?*anyopaque, ?*Error) callconv(.c) c_int;

pub extern fn sd_bus_open_user(bus: *?*Bus) c_int;
extern fn sd_bus_open_system(bus: *?*Bus) c_int;
pub extern fn sd_bus_add_object(bus: *Bus, slot: ?*?*anyopaque, path: [*:0]const u8, handler: Handler, data: ?*anyopaque) c_int;
pub extern fn sd_bus_add_match(bus: *Bus, slot: ?*?*anyopaque, rule: [*:0]const u8, handler: Handler, data: ?*anyopaque) c_int;
pub extern fn sd_bus_request_name(bus: *Bus, name: [*:0]const u8, flags: u64) c_int;
pub extern fn sd_bus_call_method(bus: *Bus, dest: [*:0]const u8, path: [*:0]const u8, iface: [*:0]const u8, member: [*:0]const u8, err: ?*Error, reply: ?*?*Message, types: ?[*:0]const u8, ...) c_int;
pub extern fn sd_bus_call_method_async(bus: *Bus, slot: ?*?*anyopaque, dest: [*:0]const u8, path: [*:0]const u8, iface: [*:0]const u8, member: [*:0]const u8, done: ?Handler, data: ?*anyopaque, types: ?[*:0]const u8, ...) c_int;
pub extern fn sd_bus_emit_signal(bus: *Bus, path: [*:0]const u8, iface: [*:0]const u8, member: [*:0]const u8, types: ?[*:0]const u8, ...) c_int;
pub extern fn sd_bus_reply_method_return(m: *Message, types: ?[*:0]const u8, ...) c_int;
pub extern fn sd_bus_message_get_sender(m: *Message) ?[*:0]const u8;
pub extern fn sd_bus_message_get_path(m: *Message) ?[*:0]const u8;
pub extern fn sd_bus_message_is_method_call(m: *Message, iface: ?[*:0]const u8, member: ?[*:0]const u8) c_int;
pub extern fn sd_bus_message_is_method_error(m: *Message, name: ?[*:0]const u8) c_int;
pub extern fn sd_bus_message_read(m: *Message, types: [*:0]const u8, ...) c_int;
pub extern fn sd_bus_message_read_array(m: *Message, kind: u8, data: *?[*]const u8, size: *usize) c_int;
pub extern fn sd_bus_message_peek_type(m: *Message, kind: *u8, contents: ?*?[*:0]const u8) c_int;
pub extern fn sd_bus_message_enter_container(m: *Message, kind: u8, contents: ?[*:0]const u8) c_int;
pub extern fn sd_bus_message_exit_container(m: *Message) c_int;
pub extern fn sd_bus_message_skip(m: *Message, types: ?[*:0]const u8) c_int;
pub extern fn sd_bus_message_unref(m: ?*Message) ?*Message;
extern fn sd_bus_process(bus: *Bus, message: ?*?*Message) c_int;
extern fn sd_bus_get_fd(bus: *Bus) c_int;
extern fn sd_bus_flush(bus: *Bus) c_int;

/// Flags for `sd_bus_request_name`: let a newer program take the name, take it
/// from an older one, else wait for it.
pub const TAKE_TURNS = 1 | 2 | 4;

/// Null when there's no session bus.
pub var session: ?*Bus = null;
/// Null until `connectSystem`, and when there is none.
pub var system: ?*Bus = null;

pub fn connect() void {
    if (sd_bus_open_user(&session) < 0) {
        std.log.err("no session bus: no music and no messages", .{});
        session = null;
    }
}

/// Handles messages from now on.
pub fn start() !void {
    connect();
    if (session) |b| try loop.watch(sd_bus_get_fd(b), wake);
    // Before every sleep: a blocking call can leave messages behind that no
    // longer wake the socket.
    try loop.beforeSleep(process);
}

/// The one connection everybody shares. Needs `start`.
pub fn connectSystem() ?*Bus {
    if (system != null) return system;
    if (sd_bus_open_system(&system) < 0) system = null;
    const b = system orelse return null;
    loop.watch(sd_bus_get_fd(b), wake) catch {
        system = null;
    };
    return system;
}

fn wake(_: c_int) void {}

fn process(_: i64) i64 {
    drain(&session, "session");
    drain(&system, "system");
    return loop.NEVER;
}

fn drain(which: *?*Bus, name: []const u8) void {
    const b = which.* orelse return;
    while (true) {
        const r = sd_bus_process(b, null);
        if (r == 0) break;
        if (r < 0) {
            std.log.err("lost the {s} bus ({d})", .{ name, r });
            loop.unwatch(sd_bus_get_fd(b));
            which.* = null;
            return;
        }
    }
    _ = sd_bus_flush(b);
}

/// Goes through an a{sv}: `each` gets the message standing at the value and
/// returns whether it read it. Unread values are stepped over.
pub fn eachEntry(m: *Message, ctx: anytype, comptime each: fn (@TypeOf(ctx), *Message, []const u8) bool) c_int {
    var r = sd_bus_message_enter_container(m, 'a', "{sv}");
    if (r < 0) return r;
    while (true) {
        r = sd_bus_message_enter_container(m, 'e', "sv");
        if (r < 0) return r;
        if (r == 0) break;

        var key: [*:0]const u8 = "";
        r = sd_bus_message_read(m, "s", &key);
        if (r < 0) return r;
        if (!each(ctx, m, std.mem.span(key))) {
            r = sd_bus_message_skip(m, "v");
            if (r < 0) return r;
        }

        r = sd_bus_message_exit_container(m);
        if (r < 0) return r;
    }
    return sd_bus_message_exit_container(m);
}

/// Reads a variant when it holds a `T`; null leaves it unread. Text is only
/// valid as long as the message.
pub fn variant(m: *Message, comptime T: type) ?T {
    const types: []const [:0]const u8 = switch (T) {
        []const u8 => &.{ "s", "o" },
        i64 => &.{ "x", "t" },
        i32 => &.{ "i", "u" },
        u8 => &.{"y"},
        f64 => &.{"d"},
        bool => &.{"b"},
        else => @compileError("no variant for this type"),
    };
    var kind: u8 = 0;
    var holds: ?[*:0]const u8 = null;
    if (sd_bus_message_peek_type(m, &kind, &holds) <= 0 or kind != 'v') return null;
    const t = for (types) |t| {
        if (std.mem.eql(u8, t, std.mem.span(holds orelse return null))) break t;
    } else return null;

    if (sd_bus_message_enter_container(m, 'v', t) <= 0) return null;
    defer _ = sd_bus_message_exit_container(m);
    switch (T) {
        []const u8 => {
            var s: [*:0]const u8 = "";
            _ = sd_bus_message_read(m, t, &s);
            return std.mem.span(s);
        },
        bool => {
            var b: c_int = 0;
            _ = sd_bus_message_read(m, t, &b);
            return b != 0;
        },
        else => {
            var v: T = 0;
            _ = sd_bus_message_read(m, t, &v);
            return v;
        },
    }
}
