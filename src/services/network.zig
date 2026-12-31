//! Wi-Fi: how strong it is, which networks there are, joining and leaving.
//! NetworkManager does the work, asked through nmcli.
const std = @import("std");
const Aside = @import("platform").Aside;
const c = @import("platform").c;
const loop = @import("platform").loop;
const job = @import("platform").job;

const gpa = std.heap.c_allocator;
const script = @embedFile("wifi.sh");

pub const Network = struct {
    name: []const u8,
    used: bool,
    /// Percent.
    signal: u8,
    mhz: u32,
    speed: []const u8,
    locked: bool,
    /// The saved connection's id; empty for a new network.
    saved: []const u8 = "",
    /// A guest could join with a code: not a company network, not the old WEP.
    shareable: bool = true,
};

pub const State = struct {
    on: bool = true,
    address: []const u8 = "",
    /// The one in use first, then the saved ones, then by signal.
    networks: []Network = &.{},

    pub fn current(s: State) ?Network {
        return if (s.networks.len > 0 and s.networks[0].used) s.networks[0] else null;
    }
};

/// From 0 to 1; null when not connected.
pub var signal: ?f32 = null;
/// From the last `refresh`.
pub var state: State = .{};
/// What's going on with a network, by its name.
pub var joining: []const u8 = "";
pub var failed: []const u8 = "";
pub var problem: []const u8 = "";

/// The QR code a guest joins the network in use with. It holds the password:
/// `unshare` wipes it.
pub const Code = struct {
    /// More squares a side than the longest name and password need.
    pub const MOST = 65;
    side: usize = 0,
    dark: [MOST * MOST]bool = undefined,
    name_buf: [64]u8 = undefined,
    name_len: usize = 0,

    pub fn name(q: *const Code) []const u8 {
        return q.name_buf[0..q.name_len];
    }
};
pub var code: Code = .{};
/// The last try to make one didn't work.
pub var share_failed = false;
/// Goes up with each `unshare`, so a code that comes too late is dropped.
var shares: usize = 0;

/// Until when a look around may still find more, on `monoMs`.
var looks_until: i64 = 0;

/// Called when any of it is different.
pub var changed: *const fn () void = loop.nothing;

/// Holds `state`; replaced as a whole.
var arena: std.heap.ArenaAllocator = .init(gpa);
var name_buf: [64]u8 = undefined;

pub fn start() !void {
    gotSignal(readSignal({}));
    try loop.every(3, look);
}

fn look() void {
    Aside(void, ?f32, readSignal, gotSignal).ask({});
}

fn readSignal(_: void) ?f32 {
    var buf: [512]u8 = undefined;
    return parseSignal(c.readSmall("/proc/net/wireless", &buf) orelse return null);
}

fn gotSignal(now: ?f32) void {
    const before = signal;
    signal = now;
    if (signal != before) changed();
}

fn parseSignal(all: []const u8) ?f32 {
    // Two heading lines, then "wlan0: 0000   58.  -52. ...": quality is out of 70.
    var lines = std.mem.splitScalar(u8, all, '\n');
    _ = lines.next();
    _ = lines.next();
    var it = std.mem.tokenizeAny(u8, lines.next() orelse return null, " .");
    _ = it.next();
    _ = it.next();
    const quality = std.fmt.parseInt(u8, it.next() orelse return null, 10) catch return null;
    return if (quality == 0) null else @as(f32, @floatFromInt(quality)) / 70;
}

/// Asks for the networks again; `changed` follows.
pub fn refresh() void {
    _ = job.run(&.{ "sh", "-c", script }, "", gotState, 0);
}

/// Looks around for networks first, which takes a few seconds.
pub fn rescan() void {
    looks_until = c.monoMs() + 6000;
    _ = job.run(&.{ "nmcli", "device", "wifi", "rescan" }, "", done, 0);
}

pub fn looking() bool {
    return state.on and c.monoMs() < looks_until;
}

fn done(_: usize, _: bool, _: []const u8) void {
    refresh();
}

fn gotState(_: usize, ok: bool, out: []const u8) void {
    if (!ok) return;
    var next: std.heap.ArenaAllocator = .init(gpa);
    const parsed = parse(next.allocator(), out) catch return next.deinit();
    arena.deinit();
    arena = next;
    state = parsed;
    // The code is for one network only.
    const still = if (state.current()) |n| std.mem.eql(u8, n.name, code.name()) else false;
    if (code.side > 0 and !still) unshare();
    changed();
}

/// Splits at the first colon; nmcli writes "a:b" as "a\:b". Removes the backslashes.
fn field(a: std.mem.Allocator, rest: *[]const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < rest.len and rest.*[i] != ':') : (i += 1) {
        if (rest.*[i] == '\\' and i + 1 < rest.len) i += 1;
        try out.append(a, rest.*[i]);
    }
    rest.* = rest.*[@min(i + 1, rest.len)..];
    return out.items;
}

fn parse(a: std.mem.Allocator, out: []const u8) !State {
    var s: State = .{};
    var list: std.ArrayList(Network) = .empty;
    var saved: std.StringHashMapUnmanaged([]const u8) = .empty;
    var part: []const u8 = "";
    var uuid: []const u8 = "";

    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    while (lines.next()) |line| {
        var rest = line;
        if (line[0] == '@') {
            part = line;
        } else if (std.mem.eql(u8, part, "@radio")) {
            s.on = std.mem.eql(u8, line, "enabled");
        } else if (std.mem.eql(u8, part, "@address")) {
            s.address = try a.dupe(u8, std.mem.sliceTo(line, '/'));
        } else if (std.mem.eql(u8, part, "@saved")) {
            const key = try field(a, &rest);
            const value = try field(a, &rest);
            if (std.mem.eql(u8, key, "connection.uuid")) uuid = value else try saved.put(a, value, uuid);
        } else if (std.mem.eql(u8, part, "@networks")) {
            var n: Network = .{
                .used = std.mem.eql(u8, try field(a, &rest), "*"),
                .signal = std.fmt.parseInt(u8, try field(a, &rest), 10) catch 0,
                .mhz = std.fmt.parseInt(u32, std.mem.sliceTo(try field(a, &rest), ' '), 10) catch 0,
                .speed = try field(a, &rest),
                .locked = false,
                .name = "",
            };
            const security = try field(a, &rest);
            n.locked = security.len > 0 and !std.mem.eql(u8, security, "--");
            n.shareable = std.mem.find(u8, security, "802.1X") == null and std.mem.find(u8, security, "WEP") == null;
            n.name = try field(a, &rest);
            if (n.name.len == 0) continue;

            // One row for a network with several access points: the strongest.
            for (list.items) |*known| {
                if (!std.mem.eql(u8, known.name, n.name)) continue;
                if (n.used or (!known.used and n.signal > known.signal)) known.* = n;
                break;
            } else try list.append(a, n);
        }
    }

    for (list.items) |*n| n.saved = saved.get(n.name) orelse "";
    std.mem.sort(Network, list.items, {}, before_);
    s.networks = list.items;
    return s;
}

fn before_(_: void, a: Network, b: Network) bool {
    if (a.used != b.used) return a.used;
    if ((a.saved.len > 0) != (b.saved.len > 0)) return a.saved.len > 0;
    if (a.signal != b.signal) return a.signal > b.signal;
    return std.mem.lessThan(u8, a.name, b.name);
}

/// Joins a network. `password` is only needed for a new one that is locked,
/// and only ever goes to nmcli's stdin.
pub fn join(n: Network, password: []const u8) void {
    if (joining.len > 0) return;
    joining = std.fmt.bufPrint(&name_buf, "{s}", .{n.name}) catch return;
    failed = "";

    if (n.saved.len > 0) {
        _ = job.run(&.{ "nmcli", "connection", "up", "uuid", n.saved }, "", joined, 0);
    } else {
        var line: [130]u8 = undefined;
        defer std.crypto.secureZero(u8, &line);
        const secret = if (password.len > 0) std.fmt.bufPrint(&line, "{s}\n", .{password}) catch return else "";
        _ = job.run(&.{ "sh", "-c", script, "wifi", "join", joining }, secret, joined, 0);
    }
    changed();
}

fn joined(_: usize, ok: bool, out: []const u8) void {
    if (!ok) {
        failed = joining;
        const wrong = std.ascii.findIgnoreCase(out, "secret") != null or std.ascii.findIgnoreCase(out, "password") != null;
        problem = if (wrong) "Wrong password" else "Could not connect";
    }
    joining = "";
    refresh();
}

/// Makes the code for the network in use; `changed` follows. The password goes
/// from NetworkManager to qrencode inside wifi.sh and never comes here.
pub fn share() void {
    const n = state.current() orelse return;
    unshare();
    code.name_len = @min(n.name.len, code.name_buf.len);
    @memcpy(code.name_buf[0..code.name_len], n.name[0..code.name_len]);
    _ = job.runSecret(&.{ "sh", "-c", script, "wifi", "share" }, "", shared, shares);
}

pub fn unshare() void {
    shares +%= 1;
    share_failed = false;
    if (code.side == 0) return;
    std.crypto.secureZero(bool, &code.dark);
    code.side = 0;
}

fn shared(asked: usize, ok: bool, out: []const u8) void {
    if (asked != shares) return;
    code.side = if (ok) readCode(out, &code.dark) orelse 0 else 0;
    share_failed = code.side == 0;
    // Half a code is still most of a password.
    if (share_failed) std.crypto.secureZero(bool, &code.dark);
    changed();
}

/// qrencode's picture in characters, two for a square and "##" for a dark one.
/// Returns how many squares a side.
fn readCode(out: []const u8, dark: *[Code.MOST * Code.MOST]bool) ?usize {
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    const side = (lines.peek() orelse return null).len / 2;
    if (side < 21 or side > Code.MOST) return null;

    var y: usize = 0;
    while (lines.next()) |line| : (y += 1) {
        if (y == side or line.len != 2 * side) return null;
        for (0..side) |x| dark[y * side + x] = line[2 * x] == '#';
    }
    return if (y == side) side else null;
}

pub fn leave(n: Network) void {
    _ = job.run(&.{ "nmcli", "connection", "down", "uuid", n.saved }, "", done, 0);
}

pub fn turn(on: bool) void {
    state.on = on;
    // The card takes a while to wake up. Turned off it finds nothing at once.
    if (on) looks_until = c.monoMs() + 10_000 else state.networks = &.{};
    changed();
    _ = job.run(&.{ "nmcli", "radio", "wifi", if (on) "on" else "off" }, "", done, 0);
}

test "Wi-Fi signal, connected, not connected and no card" {
    const head = "Inter-| sta-|   Quality\n face | tus | link level noise\n";
    try std.testing.expectApproxEqAbs(@as(f32, 0.828), parseSignal(head ++ " wlan0: 0000   58.  -52.  -256        0\n").?, 0.001);
    try std.testing.expectEqual(null, parseSignal(head ++ " wlan0: 0000    0.  -256.  -256        0\n"));
    try std.testing.expectEqual(null, parseSignal(head));
}

test "networks: escaped names, one row each, the used and the saved first" {
    var a: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer a.deinit();
    const s = try parse(a.allocator(),
        \\@radio
        \\enabled
        \\@address
        \\192.168.1.7/24
        \\@saved
        \\connection.uuid:u-1
        \\802-11-wireless.ssid:Home
        \\connection.uuid:u-2
        \\802-11-wireless.ssid:Cafe\: 2
        \\@networks
        \\ :90:5180 MHz:540 Mbit/s:WPA2:Loud
        \\ :30:2437 MHz:130 Mbit/s:WPA2:Cafe\: 2
        \\ :80:2437 MHz:130 Mbit/s:WPA2:Home
        \\*:60:5180 MHz:540 Mbit/s:WPA2:Home
        \\ :50:2437 MHz:54 Mbit/s::Open
        \\ :99:2437 MHz:54 Mbit/s:WPA2:
    );
    try std.testing.expect(s.on);
    try std.testing.expectEqualStrings("192.168.1.7", s.address);
    try std.testing.expectEqual(4, s.networks.len);
    try std.testing.expectEqualStrings("Home", s.current().?.name);
    try std.testing.expectEqual(5180, s.networks[0].mhz);
    try std.testing.expectEqualStrings("Cafe: 2", s.networks[1].name);
    try std.testing.expectEqualStrings("u-2", s.networks[1].saved);
    try std.testing.expectEqualStrings("Loud", s.networks[2].name);
    try std.testing.expect(s.networks[2].locked and !s.networks[3].locked);
}

test "which networks a guest can be given a code for" {
    var a: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer a.deinit();
    const s = try parse(a.allocator(),
        \\@networks
        \\ :90:5180 MHz:540 Mbit/s:WPA2 WPA3:Home
        \\ :80:5180 MHz:540 Mbit/s:WPA2 802.1X:Office
        \\ :70:2437 MHz:54 Mbit/s:WEP:Old
        \\ :60:2437 MHz:54 Mbit/s::Open
    );
    for (s.networks, [_]bool{ true, false, false, true }) |n, wanted| try std.testing.expectEqual(wanted, n.shareable);
}

test "a code is read only when it is square" {
    var dark: [Code.MOST * Code.MOST]bool = undefined;
    // 22 rows of 21 squares, dark at both ends of each.
    var picture: [22 * 43]u8 = @splat(' ');
    for (0..22) |y| {
        for ([_]usize{ 0, 1, 40, 41 }) |x| picture[y * 43 + x] = '#';
        picture[y * 43 + 42] = '\n';
    }
    try std.testing.expectEqual(21, readCode(picture[0 .. 21 * 43], &dark).?);
    try std.testing.expect(dark[0] and !dark[1] and dark[20] and dark[21]);

    // A row short, a row too many, a row cut off, and nothing at all.
    try std.testing.expectEqual(null, readCode(picture[0 .. 20 * 43], &dark));
    try std.testing.expectEqual(null, readCode(&picture, &dark));
    try std.testing.expectEqual(null, readCode(picture[0 .. 20 * 43 + 2], &dark));
    try std.testing.expectEqual(null, readCode("", &dark));
}
