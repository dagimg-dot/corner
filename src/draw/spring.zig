//! Movement: a value pulled to its target, keeping its speed when the target
//! changes halfway.

pub const Spring = struct {
    x: f32,
    v: f32 = 0,
    target: f32,
    /// How hard it pulls and how much it's braked. Bounces when brake² < 4 * pull.
    pull: f32 = 420,
    brake: f32 = 34,
    /// Closer than this counts as there.
    near: f32 = 0.05,

    pub fn at(x: f32) Spring {
        return .{ .x = x, .target = x };
    }

    /// From 0 to 1 and back without bouncing, in about a third of a second.
    pub const amount: Spring = .{ .x = 0, .target = 0, .pull = 289, .brake = 34, .near = 0.002 };

    /// For what follows the pointer from one place to the next, without bouncing.
    pub const place: Spring = .{ .x = 0, .target = 0, .pull = 420, .brake = 41 };

    pub fn jump(s: *Spring, x: f32) void {
        s.x = x;
        s.target = x;
        s.v = 0;
    }

    pub fn moving(s: *const Spring) bool {
        return s.x != s.target;
    }

    /// Moves on by `dt` seconds; true while it's still on its way.
    pub fn step(s: *Spring, dt: f32) bool {
        var left = dt;
        while (left > 0) {
            const h = @min(left, 0.004);
            s.v += (s.pull * (s.target - s.x) - s.brake * s.v) * h;
            s.x += s.v * h;
            left -= h;
        }
        if (@abs(s.target - s.x) < s.near and @abs(s.v) < s.near * 20) s.jump(s.target);
        return s.moving();
    }
};

test "a spring arrives, and the calm one never passes its target" {
    var s = Spring.amount;
    s.target = 1;
    var n: usize = 0;
    while (s.step(1.0 / 120.0)) : (n += 1) try @import("std").testing.expect(s.x <= 1.0001 and n < 200);
    try @import("std").testing.expectEqual(@as(f32, 1), s.x);
}
