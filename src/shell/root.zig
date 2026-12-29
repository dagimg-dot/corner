//! The parts of the shell.
pub const bar = @import("bar.zig");
pub const osd = @import("osd.zig");
pub const panels = @import("panels.zig");
pub const power = @import("power.zig");
pub const toasts = @import("toasts.zig");
pub const wallpaper = @import("wallpaper.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
