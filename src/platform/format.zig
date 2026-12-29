//! Numbers the way people read them.
const std = @import("std");

/// Bytes in a second: "2.4 KB/s", "340 KB/s" or "1.2 MB/s".
pub fn speed(buf: []u8, bytes: f32) []const u8 {
    var n = bytes / 1000;
    if (n < 0.05) return "0 KB/s";

    const units = [_][]const u8{ "KB/s", "MB/s", "GB/s" };
    var unit: usize = 0;
    // What would round to 1000 is the next unit's.
    while (n >= 999.5 and unit + 1 < units.len) : (unit += 1) n /= 1000;

    return (if (n < 9.95)
        std.fmt.bufPrint(buf, "{d:.1} {s}", .{ n, units[unit] })
    else
        std.fmt.bufPrint(buf, "{d:.0} {s}", .{ n, units[unit] })) catch "";
}

/// How far a song is: "3:07", or "1:02:09" for long ones.
pub fn songTime(buf: []u8, seconds: i64) []const u8 {
    const s: u64 = @intCast(@max(seconds, 0));
    return (if (s >= 3600)
        std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ s / 3600, s / 60 % 60, s % 60 })
    else
        std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ s / 60, s % 60 })) catch "";
}

/// Of a level from 0 to 1.
pub fn percent(buf: []u8, level: f32) []const u8 {
    return std.fmt.bufPrint(buf, "{d}%", .{@as(u32, @intFromFloat(@round(level * 100)))}) catch "";
}

test "speeds keep their detail, also right where the unit changes" {
    var buf: [16]u8 = undefined;
    for ([_]struct { f32, []const u8 }{
        .{ 0, "0 KB/s" },
        .{ 12, "0 KB/s" },
        .{ 2_400, "2.4 KB/s" },
        .{ 9_940, "9.9 KB/s" },
        .{ 9_960, "10 KB/s" },
        .{ 340_200, "340 KB/s" },
        .{ 999_400, "999 KB/s" },
        .{ 999_600, "1.0 MB/s" },
        .{ 1_234_000, "1.2 MB/s" },
        .{ 250_000_000, "250 MB/s" },
        .{ 3_400_000_000, "3.4 GB/s" },
    }) |case| try std.testing.expectEqualStrings(case[1], speed(&buf, case[0]));
}

test "song times" {
    var buf: [16]u8 = undefined;
    for ([_]struct { i64, []const u8 }{
        .{ -3, "0:00" },
        .{ 64, "1:04" },
        .{ 3599, "59:59" },
        .{ 3600, "1:00:00" },
        .{ 3729, "1:02:09" },
    }) |case| try std.testing.expectEqualStrings(case[1], songTime(&buf, case[0]));
}
