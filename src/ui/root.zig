//! Pieces that more than one part of the shell is made of.
pub const cards = @import("cards.zig");
pub const controls = @import("controls.zig");
pub const rows = @import("rows.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
