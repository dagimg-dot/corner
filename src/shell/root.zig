//! The parts of the shell.
pub const power = @import("power.zig");
pub const wallpaper = @import("wallpaper.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
