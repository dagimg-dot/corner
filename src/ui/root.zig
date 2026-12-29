//! Pieces that more than one part of the shell is made of.
pub const card = @import("card.zig");
pub const controls = @import("controls.zig");
pub const logo = @import("logo.zig");
pub const rows = @import("rows.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
