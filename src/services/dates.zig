//! Gregorian and Ethiopian dates, both worked out from a day number: days
//! since 1970-01-01.
const std = @import("std");

pub const months = [_][]const u8{
    "January", "February", "March",     "April",   "May",      "June",
    "July",    "August",   "September", "October", "November", "December",
};

pub const eth_months = [_][]const u8{
    "Meskerem", "Tikimt", "Hidar", "Tahsas", "Tir",    "Yekatit", "Megabit",
    "Miazia",   "Genbot", "Sene",  "Hamle",  "Nehase", "Pagume",
};

/// Months and days count from 1.
pub const Date = struct { y: i64, m: u8, d: u8 };

pub fn fromDay(day: i64) Date {
    // Counted from 0000-03-01, so the leap day ends a year.
    const z = day + 719468;
    const era = @divFloor(z, 146097);
    const doe = @mod(z, 146097);
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const m = if (mp < 10) mp + 3 else mp - 9;
    return .{
        .y = yoe + era * 400 + @intFromBool(m <= 2),
        .m = @intCast(m),
        .d = @intCast(doy - @divFloor(153 * mp + 2, 5) + 1),
    };
}

/// The first day of a month.
pub fn toDay(year: i64, m: i64) i64 {
    const y = year - @intFromBool(m <= 2);
    const era = @divFloor(y, 400);
    const yoe = @mod(y, 400);
    const doy = @divFloor(153 * @mod(m + 9, 12) + 2, 5);
    return era * 146097 + yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy - 719468;
}

/// 1970-01-01 is this many days after the first day of Ethiopian year 0.
const ETH = 716732;

pub fn toEthiopian(day: i64) Date {
    // Four-year cycles of 1461 days; the leap day ends the third year.
    const r = @mod(day + ETH, 1461);
    const n = @mod(r, 365) + 365 * @divFloor(r, 1460);
    return .{
        .y = 4 * @divFloor(day + ETH, 1461) + @divFloor(r, 365) - @divFloor(r, 1460),
        .m = @intCast(@divFloor(n, 30) + 1),
        .d = @intCast(@mod(n, 30) + 1),
    };
}

/// The first day of an Ethiopian month. Month 14 is the first of the next year.
pub fn fromEthiopian(y: i64, m: i64) i64 {
    if (m == 14) return fromEthiopian(y + 1, 1);
    return 365 * y + @divFloor(y, 4) + 30 * (m - 1) - ETH;
}

test "Ethiopian dates around new year and the leap day, and back" {
    const cases = [_]struct { i64, Date }{
        .{ 20816, .{ .y = 2019, .m = 4, .d = 20 } }, // 2026-12-29
        .{ 20707, .{ .y = 2019, .m = 1, .d = 1 } }, // 2026-09-11
        .{ 21071, .{ .y = 2019, .m = 13, .d = 5 } }, // 2027-09-10
        .{ 21072, .{ .y = 2019, .m = 13, .d = 6 } }, // 2027-09-11, leap
        .{ 21073, .{ .y = 2020, .m = 1, .d = 1 } }, // 2027-09-12
    };
    for (cases) |k| {
        try std.testing.expectEqual(k[1], toEthiopian(k[0]));
        try std.testing.expectEqual(k[0], fromEthiopian(k[1].y, k[1].m) + k[1].d - 1);
    }
}

test "Gregorian dates there and back" {
    try std.testing.expectEqual(Date{ .y = 2026, .m = 12, .d = 29 }, fromDay(20816));
    var day: i64 = 0;
    while (day < 25000) : (day += 13) {
        const g = fromDay(day);
        try std.testing.expectEqual(day, toDay(g.y, g.m) + g.d - 1);
    }
}
