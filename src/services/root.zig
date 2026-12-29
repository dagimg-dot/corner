//! What goes on in the system. They never draw: they keep state and say when it changed.
pub const activity = @import("activity.zig");
pub const audio = @import("audio.zig");
pub const backlight = @import("backlight.zig");
pub const bluetooth = @import("bluetooth.zig");
pub const check = @import("check.zig");
pub const clock = @import("clock.zig");
pub const dates = @import("dates.zig");
pub const earbuds = @import("earbuds.zig");
pub const machine = @import("machine.zig");
pub const messages = @import("messages.zig");
pub const mpris = @import("mpris.zig");
pub const network = @import("network.zig");
pub const night = @import("night.zig");
pub const niri = @import("niri.zig");
pub const sleep = @import("sleep.zig");
pub const tray = @import("tray.zig");
pub const upower = @import("upower.zig");
pub const volume = @import("volume.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
