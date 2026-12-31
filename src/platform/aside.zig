//! Files that take their time to answer: a battery needs a few ms, and a frame
//! has eight. They are read beside the loop, so that no movement waits for them.
const std = @import("std");
const c = @import("c.zig");
const loop = @import("loop.zig");

/// `read` runs on a thread of its own, so it may only touch what it is given.
/// What it returns goes through a pipe to `got`, which the loop calls.
pub fn Aside(comptime Given: type, comptime T: type, comptime read: fn (Given) T, comptime got: fn (T) void) type {
    // Up to this size a pipe takes it in one piece.
    comptime std.debug.assert(@sizeOf(T) <= 4096);

    return struct {
        var pipe: ?[2]c_int = null;
        var waiting = false;

        /// Does nothing while the last answer is still on its way.
        pub fn ask(given: Given) void {
            if (waiting) return;
            start(given) catch |err| return std.log.warn("can't read beside the loop: {t}", .{err});
            waiting = true;
        }

        fn start(given: Given) !void {
            if (pipe == null) {
                var ends: [2]c_int = undefined;
                if (c.pipe2(&ends, c.O_CLOEXEC | c.O_NONBLOCK) != 0) return error.Pipe;
                try loop.watch(ends[0], ready);
                pipe = ends;
            }
            const thread = try std.Thread.spawn(.{}, run, .{ given, pipe.?[1] });
            thread.detach();
        }

        fn run(given: Given, to: c_int) void {
            const answer = read(given);
            _ = c.write(to, @ptrCast(&answer), @sizeOf(T));
        }

        fn ready(from: c_int) void {
            var answer: T = undefined;
            if (c.read(from, @ptrCast(&answer), @sizeOf(T)) != @sizeOf(T)) return;

            waiting = false;
            got(answer);
        }
    };
}

test "a slow answer holds nobody up, and comes to the loop" {
    const t = struct {
        var answer: ?u32 = null;

        fn read(given: u32) u32 {
            _ = c.poll(&.{}, 0, 100); // a slow file
            return given * 2;
        }

        fn got(x: u32) void {
            answer = x;
        }
    };
    const slow = Aside(u32, u32, t.read, t.got);

    const from = c.monoMs();
    slow.ask(21);
    slow.ask(50); // too early: the first is still on its way
    try std.testing.expect(c.monoMs() - from < 50 and t.answer == null);
    while (t.answer == null) try loop.turn();
    try std.testing.expectEqual(42, t.answer);

    t.answer = null;
    slow.ask(4);
    while (t.answer == null) try loop.turn();
    try std.testing.expectEqual(8, t.answer);
}
