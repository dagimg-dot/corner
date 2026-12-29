//! What goes on in the system. They never draw: they keep state and say when it changed.
pub const clock = @import("clock.zig");
pub const dates = @import("dates.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
