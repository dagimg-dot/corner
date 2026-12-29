//! The time and the day, from libc.
const c = @import("platform").c;
const config = @import("platform").config;
const loop = @import("platform").loop;
const dates = @import("dates.zig");

pub var now: Clock = undefined;
/// Called when the minute turned.
pub var changed: *const fn () void = loop.nothing;

pub fn start() !void {
    now = .read();
    try loop.every(3, look);
}

fn look() void {
    const before = now.minute;
    now = .read();
    if (now.minute != before) changed();
}

pub const Ethiopian = struct { day: u8, month: []const u8, year: i64 };

pub const Clock = struct {
    /// Minutes since 1970.
    minute: i64,
    tm: c.tm,

    pub fn read() Clock {
        return at(c.time(null));
    }

    pub fn at(seconds: i64) Clock {
        var tm: c.tm = undefined;
        _ = c.localtime_r(&seconds, &tm);
        return .{ .minute = @divFloor(seconds, 60), .tm = tm };
    }

    /// `fmt` through strftime into `buf`.
    pub fn format(self: *const Clock, fmt: [*:0]const u8, buf: []u8) []const u8 {
        return buf[0..c.strftime(buf.ptr, buf.len, fmt, &self.tm)];
    }

    /// "2:05 PM", or "14:05" for who wants 24 hours.
    pub fn time(self: *const Clock, buf: []u8) []const u8 {
        return self.format(if (config.now.clock_24h) "%H:%M" else "%-I:%M %p", buf);
    }

    /// Days since 1970-01-01 where the clock is.
    pub fn day(self: *const Clock) i64 {
        return @divFloor(self.minute * 60 + self.tm.gmtoff, 86400);
    }

    pub fn ethiopian(self: *const Clock) Ethiopian {
        const e = dates.toEthiopian(self.day());
        return .{ .day = e.d, .month = dates.eth_months[e.m - 1], .year = e.y };
    }
};

test "the Ethiopian date turns at local midnight" {
    var k: Clock = .at(1798491600); // 2026-12-28 21:00 UTC
    k.tm.gmtoff = 3 * 3600;
    const e = k.ethiopian();
    try @import("std").testing.expectEqualStrings("Tahsas", e.month);
    try @import("std").testing.expectEqual(20, e.day);
    try @import("std").testing.expectEqual(2019, e.year);

    k.minute -= 1;
    try @import("std").testing.expectEqual(19, k.ethiopian().day);
}
