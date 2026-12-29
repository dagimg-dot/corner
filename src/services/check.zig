//! Is it my Wi-Fi or my provider? How long the router and the internet take to
//! answer, and how much is going through. It asks only when told to, one round
//! per `look`, and keeps nothing after `forget`.
const std = @import("std");
const c = @import("platform").c;
const job = @import("platform").job;
const network = @import("network.zig");

const script = @embedFile("check.sh");

/// In ms. A router in the same home answers in a few; past this the Wi-Fi is in the way.
const ROUTER_SLOW = 50;
/// What may come on top of the router's time before the internet counts as slow.
const INTERNET_SLOW = 200;
/// Pings in a round, as in check.sh.
const TRIES = 3;

pub const Link = enum { none, wifi, cable };

/// The last three rounds of one side, oldest first; null is a ping that never came back.
const Answers = struct {
    const KEPT = 3 * TRIES;
    ms: [KEPT]?f32 = @splat(null),
    len: usize = 0,

    fn add(a: *Answers, ms: ?f32) void {
        if (a.len == KEPT) {
            std.mem.copyForwards(?f32, a.ms[0 .. KEPT - 1], a.ms[1..]);
            a.len -= 1;
        }
        a.ms[a.len] = ms;
        a.len += 1;
    }

    /// The one in the middle of those that came, so a single slow one doesn't count.
    fn usual(a: *const Answers) ?f32 {
        var came: [KEPT]f32 = undefined;
        var n: usize = 0;
        for (a.ms[0..a.len]) |ms| if (ms) |v| {
            came[n] = v;
            n += 1;
        };
        std.mem.sort(f32, came[0..n], {}, std.sort.asc(f32));
        return if (n == 0) null else came[n / 2];
    }

    /// Nothing in the last two rounds.
    fn silent(a: *const Answers) bool {
        for (a.ms[a.len -| 2 * TRIES..a.len]) |ms| if (ms != null) return false;
        return true;
    }

    /// A third or more never came back; one round is too little to say.
    fn patchy(a: *const Answers) bool {
        var lost: usize = 0;
        for (a.ms[0..a.len]) |ms| lost += @intFromBool(ms == null);
        return a.len >= 2 * TRIES and 3 * lost >= a.len;
    }
};

pub const Seen = struct {
    /// A round has come back.
    looked: bool = false,
    /// There is a way to the internet, and it goes through a VPN.
    way: bool = false,
    vpn: bool = false,
    /// The Wi-Fi or cable behind it.
    link: Link = .none,
    router_known: bool = false,
    router: Answers = .{},
    internet: Answers = .{},
    /// Tells another network from the same one.
    route: u64 = 0,
    device_buf: [15]u8 = undefined,
    device_len: usize = 0,

    pub fn device(s: *const Seen) []const u8 {
        return s.device_buf[0..s.device_len];
    }
};

pub const Leg = struct {
    state: enum { unknown, good, slow, patchy, dead } = .unknown,
    ms: u32 = 0,
};

pub const Report = struct {
    /// From here to the router, and from there on.
    router: Leg = .{},
    internet: Leg = .{},
    words: []const u8,
};

pub var seen: Seen = .{};
/// Bytes a second, down and up; null until there are two counts to compare.
pub var rate: ?[2]u64 = null;

var counted: ?struct { ms: i64, bytes: [2]u64 } = null;
/// The round on its way.
var running: ?c_int = null;
/// Goes up with each `forget`, so an answer that comes too late is dropped.
var round: usize = 0;

/// One round: the route, then three pings to the router and three to the internet.
/// The traffic is counted every time, however long the pings take.
pub fn look() void {
    count();
    if (running != null) return;
    // `timeout` puts the round in a group of its own and passes a TERM on to all
    // of it, pings included: from `forget`, or from the kernel when the shell ends.
    running = job.run(&.{ "setpriv", "--pdeathsig", "TERM", "timeout", "8", "sh", "-c", script }, "", got, round);
}

pub fn forget() void {
    if (running) |pid| _ = c.kill(pid, c.SIGTERM);
    running = null;
    round +%= 1;
    seen = .{};
    rate = null;
    counted = null;
}

fn got(asked: usize, ok: bool, out: []const u8) void {
    if (asked != round) return;
    running = null;
    if (!ok) return;
    const before = seen.route;
    take(&seen, out);
    // Another device's count is no base for this one.
    if (seen.route != before) forgetRate();
    // The first count, as soon as it's known what to count.
    if (counted == null) count();
    network.changed();
}

/// Adds what a round of check.sh printed.
fn take(s: *Seen, out: []const u8) void {
    var next: Seen = .{ .looked = true };
    var route: std.hash.Wyhash = .init(0);
    var heard: [2][TRIES]?f32 = @splat(@splat(null));
    var n: [2]usize = .{ 0, 0 };

    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const first = words.next() orelse continue;
        if (std.mem.eql(u8, first, "@way")) {
            route.update(line);
            _ = words.next() orelse continue;
            next.way = true;
            next.vpn = std.mem.eql(u8, words.next() orelse "", "vpn");
        } else if (std.mem.eql(u8, first, "@link")) {
            route.update(line);
            const name = words.next() orelse continue;
            if (name.len > next.device_buf.len or std.mem.findScalar(u8, name, '/') != null or name[0] == '.') continue;
            @memcpy(next.device_buf[0..name.len], name);
            next.device_len = name.len;
            next.link = if (std.mem.eql(u8, words.next() orelse "", "wifi")) .wifi else .cable;
            next.router_known = words.next() != null;
        } else {
            const side: usize = if (std.mem.eql(u8, first, "router")) 0 else if (std.mem.eql(u8, first, "internet")) 1 else continue;
            const at = std.mem.find(u8, line, "time=") orelse continue;
            const ms = std.fmt.parseFloat(f32, std.mem.sliceTo(line[at + 5 ..], ' ')) catch continue;
            if (!(ms >= 0 and ms < 60_000) or n[side] == TRIES) continue;
            heard[side][n[side]] = ms;
            n[side] += 1;
        }
    }

    next.route = route.final();
    if (next.route == s.route) {
        next.router = s.router;
        next.internet = s.internet;
    }
    if (next.router_known) for (heard[0]) |ms| next.router.add(ms);
    if (next.way) for (heard[1]) |ms| next.internet.add(ms);
    s.* = next;
}

/// How much went through the Wi-Fi or cable since the last count.
fn count() void {
    const bytes = [2]u64{
        counter("rx_bytes") orelse return forgetRate(),
        counter("tx_bytes") orelse return forgetRate(),
    };
    const ms = c.monoMs();
    if (counted) |before| {
        // Too short a while says nothing.
        if (ms - before.ms < 500) return;
        const passed: u64 = @intCast(ms - before.ms);
        rate = .{ (bytes[0] -| before.bytes[0]) *| 1000 / passed, (bytes[1] -| before.bytes[1]) *| 1000 / passed };
    }
    counted = .{ .ms = ms, .bytes = bytes };
}

fn forgetRate() void {
    rate = null;
    counted = null;
}

fn counter(name: []const u8) ?u64 {
    if (seen.device_len == 0) return null;
    var path: [96]u8 = undefined;
    var buf: [32]u8 = undefined;
    const all = c.readSmall(std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/statistics/{s}", .{ seen.device(), name }, 0) catch return null, &buf) orelse return null;
    return std.fmt.parseInt(u64, std.mem.trimEnd(u8, all, "\n"), 10) catch null;
}

/// "340 KB/s" or "1.2 MB/s".
pub fn speed(buf: []u8, bytes: u64) []const u8 {
    const kb = (bytes +| 500) / 1000;
    return (if (kb < 1000)
        std.fmt.bufPrint(buf, "{d} KB/s", .{kb})
    else
        std.fmt.bufPrint(buf, "{d:.1} MB/s", .{@as(f64, @floatFromInt(kb)) / 1000})) catch "";
}

fn whole(ms: f32) u32 {
    return @intFromFloat(@max(@round(ms), 1));
}

/// What it all means, in one sentence.
pub fn report(s: *const Seen, wifi_on: bool, connected: bool, buf: []u8) Report {
    if (!s.looked) return .{ .words = "Checking…" };
    if (!s.way and s.link == .none) return .{ .words = if (connected)
        "This network has no way to the internet"
    else if (!wifi_on) "Wi-Fi is off" else "Not connected" };

    const mine = if (s.link == .cable) "cable" else "Wi-Fi";
    const far = if (s.vpn) "the VPN" else "the internet";
    const far_first = if (s.vpn) "The VPN" else "The internet";
    const say = struct {
        fn say(into: []u8, comptime format: []const u8, args: anytype) []const u8 {
            return std.fmt.bufPrint(into, format, args) catch "";
        }
    }.say;

    const internet = if (s.way and !s.internet.silent()) s.internet.usual() else null;
    var router = if (s.router_known and !s.router.silent()) s.router.usual() else null;
    // The router's time is inside the internet's. One that is only slow to
    // answer for itself isn't a slow Wi-Fi.
    if (router) |*r| if (internet) |i| {
        r.* = @min(r.*, i);
    };
    var legs: Report = .{ .words = "" };
    if (router) |ms| legs.router = .{ .state = if (ms >= ROUTER_SLOW) .slow else .good, .ms = whole(ms) };

    const total = internet orelse {
        legs.internet.state = .dead;
        if (!s.router_known) {
            legs.words = say(buf, "{s} does not answer", .{far_first});
        } else if (router == null) {
            // What is behind a silent router can't be told.
            legs.router.state = .dead;
            legs.internet.state = .unknown;
            legs.words = "The router does not answer";
        } else legs.words = say(buf, "The router answers, but {s} does not", .{far});
        return legs;
    };

    // Some routers never answer pings: with the internet there, that's no fault.
    const beyond = total - (router orelse 0);
    if (legs.router.state == .good and s.router.patchy() and s.internet.patchy()) legs.router.state = .patchy;
    legs.internet = .{ .ms = whole(beyond), .state = if (beyond >= INTERNET_SLOW) .slow else if (s.internet.patchy() and legs.router.state != .patchy) .patchy else .good };

    legs.words = if (legs.router.state == .slow)
        say(buf, "Your {s} is slow: the router takes {d} ms", .{ mine, legs.router.ms })
    else if (legs.router.state == .patchy)
        say(buf, "Your {s} keeps dropping out", .{mine})
    else if (legs.internet.state == .slow)
        (if (router != null) say(buf, "Your {s} is fine, {s} is slow", .{ mine, far }) else say(buf, "{s} is slow", .{far_first}))
    else if (legs.internet.state == .patchy)
        (if (router != null) say(buf, "Your {s} is fine, {s} drops out", .{ mine, far }) else say(buf, "{s} drops out", .{far_first}))
    else if (s.vpn) "Everything is fine, through your VPN" else if (s.link == .cable) "Everything is fine, on a cable" else "Everything is fine";
    return legs;
}

/// A round as check.sh prints it: null for a side that stayed silent.
fn printed(buf: []u8, router: ?f32, internet: ?f32) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll("@way wlan0 wifi\n@link wlan0 wifi 192.168.1.1\n") catch unreachable;
    for (0..TRIES) |_| {
        if (router) |ms| w.print("router 64 bytes from 192.168.1.1: icmp_seq=1 ttl=64 time={d} ms\n", .{ms}) catch unreachable;
        if (internet) |ms| w.print("internet 64 bytes from 1.1.1.1: icmp_seq=1 ttl=57 time={d} ms\n", .{ms}) catch unreachable;
    }
    return w.buffered();
}

test "the sentence for each way a connection fails" {
    const cases = [_]struct { ?f32, ?f32, []const u8 }{
        .{ 2.4, 31, "Everything is fine" },
        .{ 180, 210, "Your Wi-Fi is slow: the router takes 180 ms" },
        .{ 3, 420, "Your Wi-Fi is fine, the internet is slow" },
        .{ 3, null, "The router answers, but the internet does not" },
        .{ null, null, "The router does not answer" },
        .{ null, 40, "Everything is fine" },
        .{ null, 900, "The internet is slow" },
        // Slow to answer for itself only.
        .{ 120, 30, "Everything is fine" },
    };
    var buf: [512]u8 = undefined;
    var words: [80]u8 = undefined;
    for (cases) |case| {
        var s: Seen = .{};
        take(&s, printed(&buf, case[0], case[1]));
        try std.testing.expectEqualStrings(case[2], report(&s, true, true, &words).words);
    }
}

test "several answers decide, and another network starts over" {
    var buf: [512]u8 = undefined;
    var words: [80]u8 = undefined;
    var s: Seen = .{};
    try std.testing.expectEqualStrings("Checking…", report(&s, true, true, &words).words);

    // One slow answer among good ones changes no time; lost ones show.
    take(&s, printed(&buf, 3, 30));
    take(&s,
        \\@way wlan0 wifi
        \\@link wlan0 wifi 192.168.1.1
        \\router 64 bytes from 192.168.1.1: icmp_seq=1 ttl=64 time=900 ms
        \\internet From 192.168.1.7 icmp_seq=1 Destination Host Unreachable
    );
    const r = report(&s, true, true, &words);
    try std.testing.expectEqual(.patchy, r.router.state);
    try std.testing.expectEqual(3, r.router.ms);
    try std.testing.expectEqual(27, r.internet.ms);
    try std.testing.expectEqualStrings("Your Wi-Fi keeps dropping out", r.words);

    // Two silent rounds and it's gone.
    take(&s, printed(&buf, 3, null));
    take(&s, printed(&buf, 3, null));
    try std.testing.expectEqual(.dead, report(&s, true, true, &words).internet.state);

    take(&s, "@way eth0 cable\n@link eth0 cable 10.0.0.1\n");
    try std.testing.expectEqual(3, s.internet.len);
    try std.testing.expectEqualStrings("eth0", s.device());
}

test "no way out: off, not connected, and a network that leads nowhere" {
    var words: [80]u8 = undefined;
    var s: Seen = .{};
    take(&s, "");
    try std.testing.expectEqualStrings("Wi-Fi is off", report(&s, false, false, &words).words);
    try std.testing.expectEqualStrings("Not connected", report(&s, true, false, &words).words);
    try std.testing.expectEqualStrings("This network has no way to the internet", report(&s, true, true, &words).words);

    take(&s, "@way wg0 vpn\n@link ../etc wifi 1\n");
    try std.testing.expectEqual(0, s.device_len);
    try std.testing.expectEqualStrings("The VPN does not answer", report(&s, true, true, &words).words);
}

test "speeds in plain numbers" {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("0 KB/s", speed(&buf, 12));
    try std.testing.expectEqualStrings("340 KB/s", speed(&buf, 340_200));
    try std.testing.expectEqualStrings("1.2 MB/s", speed(&buf, 1_234_000));
}
