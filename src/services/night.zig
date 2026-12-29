//! Night light: wlsunset warms the screen, this decides when it runs.
const std = @import("std");
const c = @import("platform").c;
const job = @import("platform").job;
const state = @import("platform").state;

const WARM = "4000";

pub const Mode = enum { off, auto, on };

var mode: Mode = .off;
var place: [2]f64 = .{ 0, 0 };
var pid: ?c_int = null;
/// Tells the end of the wlsunset now running from that of one we replaced.
var run_count: usize = 0;

const SIGTERM: c_int = 15;

/// At login. A forced "on" was for that evening only, so it isn't remembered.
pub fn start() void {
    const where = state.get("location") orelse return std.log.err("no location saved: night light stays off", .{});
    var it = std.mem.tokenizeScalar(u8, where, ' ');
    for (&place) |*p| p.* = std.fmt.parseFloat(f64, it.next() orelse return) catch return;

    apply(if (std.mem.eql(u8, state.get("night") orelse "auto", "off")) .off else .auto);
}

/// The screen goes back by itself when wlsunset ends.
fn stop() void {
    if (pid) |p| _ = c.kill(p, SIGTERM);
    pid = null;
}

pub fn active() bool {
    return mode == .on or (mode == .auto and isNight(c.time(null), place));
}

pub fn label() []const u8 {
    return if (active()) "On" else if (mode == .auto) "After sunset" else "Off";
}

/// Clicking the switch: off by day means "on now", off by night means "back to the schedule".
pub fn toggle() void {
    apply(after(mode, isNight(c.time(null), place)));
    state.set("night", if (mode == .off) "off" else "auto");
}

fn after(now: Mode, night: bool) Mode {
    const warm = now == .on or (now == .auto and night);
    if (warm) return if (night) .off else .auto;
    return if (night) .auto else .on;
}

fn apply(next: Mode) void {
    stop();
    mode = next;
    if (mode == .off) return;

    run_count += 1;
    var lat: [16]u8 = undefined;
    var lon: [16]u8 = undefined;
    pid = job.run(&.{
        // Ends with us, also when we crash: two of them would fight over the screen.
        "setpriv", "--pdeathsig",                                              "TERM", "wlsunset",
        "-l",      std.fmt.bufPrint(&lat, "{d:.3}", .{place[0]}) catch return, "-L",   std.fmt.bufPrint(&lon, "{d:.3}", .{place[1]}) catch return,
        "-t",      WARM,
        // wlsunset wants the day warmer than the night; one kelvin apart is "always warm".
                                                              "-T",   if (mode == .on) "4001" else "6500",
    }, "", ended, run_count);
}

/// If it stopped by itself, the switch says so, and the next click tries again.
fn ended(which: usize, _: bool, _: []const u8) void {
    if (which != run_count) return;
    pid = null;
    mode = .off;
}

/// Whether the sun is down at `where` (degrees north, east), within a few minutes.
fn isNight(unix: i64, where: [2]f64) bool {
    const rad = std.math.pi / 180.0;
    const days = @as(f64, @floatFromInt(unix)) / 86400.0 - 10957.5; // since noon, 1 January 2000

    const mean = (357.529 + 0.98560028 * days) * rad;
    const longitude = (280.459 + 0.98564736 * days + 1.915 * @sin(mean) + 0.020 * @sin(2 * mean)) * rad;
    const tilt = 23.439 * rad;
    const declination = std.math.asin(@sin(tilt) * @sin(longitude));
    const ascension = std.math.atan2(@cos(tilt) * @sin(longitude), @cos(longitude));

    const sidereal = (280.46062 + 360.98564737 * days + where[1]) * rad;
    const lat = where[0] * rad;
    const height = @sin(lat) * @sin(declination) + @cos(lat) * @cos(declination) * @cos(sidereal - ascension);
    return height < @sin(-0.833 * rad);
}

test "a click always changes what the screen looks like now" {
    for (std.enums.values(Mode)) |m| for ([_]bool{ false, true }) |night| {
        const next = after(m, night);
        const was = m == .on or (m == .auto and night);
        try std.testing.expectEqual(!was, next == .on or (next == .auto and night));
    };
    try std.testing.expectEqual(.auto, after(.on, false)); // by day: back to the schedule, not off for good
}

test "the sun over Addis Ababa on 29 December 2026" {
    const addis = [2]f64{ 9.03, 38.74 };
    const midnight = 1798491600; // 00:00 there
    const minute = 60;
    // Sunrise 6:40, sunset 18:16.
    try std.testing.expect(isNight(midnight, addis));
    try std.testing.expect(isNight(midnight + (6 * 60 + 32) * minute, addis));
    try std.testing.expect(!isNight(midnight + (6 * 60 + 48) * minute, addis));
    try std.testing.expect(!isNight(midnight + (18 * 60 + 8) * minute, addis));
    try std.testing.expect(isNight(midnight + (18 * 60 + 24) * minute, addis));
}
