//! Wayland, the bus, programs, the loop: what everything stands on.
pub const Aside = @import("aside.zig").Aside;
pub const c = @import("c.zig");
pub const config = @import("config.zig");
pub const dbus = @import("dbus.zig");
pub const format = @import("format.zig");
pub const globals = @import("globals.zig");
pub const job = @import("job.zig");
pub const keyboard = @import("keyboard.zig");
pub const loop = @import("loop.zig");
pub const state = @import("state.zig");
pub const utf8 = @import("utf8.zig");
pub const wl = @import("wl.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
