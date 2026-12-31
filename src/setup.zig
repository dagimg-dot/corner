//! `corner login setup` and `corner login undo`. All they need is in the program, so
//! they work without the source code, and undoing works from the installed copy.
const std = @import("std");

pub const What = enum { setup, undo };

/// Hands over to the script: what it says and how it ends is the answer.
pub fn run(io: std.Io, what: What) !noreturn {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const program = buf[0..try std.process.executablePath(io, &buf)];
    return std.process.replace(io, .{ .argv = &.{
        "/bin/sh",
        "-c",
        @embedFile("setup/setup.sh"),
        "corner",
        @tagName(what),
        program,
        @embedFile("setup/start.sh"),
        @embedFile("setup/niri.kdl"),
        @embedFile("shell/share.sh"),
    } });
}

/// For who starts the login screen by hand.
pub fn explain(io: std.Io) noreturn {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const program = buf[0 .. std.process.executablePath(io, &buf) catch 0];
    std.debug.print(
        \\This is the screen for logging in. Only greetd can start it, when the computer
        \\starts. Everything else in Corner works without it.
        \\
        \\To use it:
        \\  1. Install the greetd package.
        \\  2. Run: sudo {s} login setup
        \\  3. Restart the computer.
        \\
        \\To go back to the login screen you had: sudo {s} login undo
        \\To lock the screen now: corner lock
        \\
    , .{ program, program });
    std.process.exit(1);
}
