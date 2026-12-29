//! The parts of the shell.
pub const wallpaper = @import("wallpaper.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
