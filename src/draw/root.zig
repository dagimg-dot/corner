//! Shapes, text, pictures, colours, movement, and the surfaces they go on.
pub const canvas = @import("canvas.zig");
pub const input = @import("input.zig");
pub const pics = @import("pics.zig");
pub const pixels = @import("pixels.zig");
pub const spring = @import("spring.zig");
pub const surface = @import("surface.zig");
pub const text = @import("text.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
