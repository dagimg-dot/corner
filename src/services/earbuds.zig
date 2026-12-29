//! Nothing and CMF earbuds: the battery of each part, noise control and low
//! latency, over the RFCOMM channel their own app uses. Only one program can
//! hold that channel, so it's open only while somebody looks.
//!
//! The frames are known from the MIT projects r-witz/omarchy-nothing-ear,
//! Pinta365/omarchy-nothing-control and ncr/omarchy-headphones:
//!   55 <control u16> <command> <direction> <length u16> <sequence> <payload> <crc u16>
//! All little endian. The checksum is there when bit 5 of the control word is set.
const std = @import("std");
const c = @import("platform").c;
const loop = @import("platform").loop;

const log = std.log.scoped(.earbuds);
const Crc = std.hash.crc.@"CRC-16/MODBUS";

extern fn send(fd: c_int, buf: [*]const u8, n: usize, flags: c_int) isize;
extern fn getsockopt(fd: c_int, level: c_int, name: c_int, value: *c_int, len: *u32) c_int;

const AF_BLUETOOTH: c_int = 31;
const BTPROTO_RFCOMM: c_int = 3;
const SOL_SOCKET: c_int = 1;
const SO_ERROR: c_int = 4;
/// A hung up socket is an error here, not a signal that ends the shell.
const MSG_NOSIGNAL: c_int = 0x4000;
const EINPROGRESS: c_int = 115;

const SockaddrRc = extern struct {
    family: u16 = @intCast(AF_BLUETOOTH),
    /// The address, last byte first.
    address: [6]u8,
    channel: u8,
};

/// Where the control service has been seen: CMF Buds 2, older Nothing earbuds,
/// CMF Headphone Pro, and some CMF Buds Pro 2.
const CHANNELS = [_]u8{ 16, 15, 28, 6 };
/// How often all of them are tried before it waits to be opened again.
const ROUNDS = 3;

// Only these are ever sent. Everything else these devices know is left alone.
const INFO = 0x06;
const BATTERY = 0x07;
const NOISE = 0x1e;
const SET_NOISE = 0x0f;
const LATENCY = 0x41;
const SET_LATENCY = 0x40;
// What they say by themselves.
const BATTERY_CHANGED = 0x01;
const NOISE_CHANGED = 0x03;

// Which way a frame goes.
const GET = 0xc0;
const SET = 0xf0;
const ANSWER = 0x40;
const ACK = 0x70;
const EVENT = 0xe0;

/// Longer than anything they say; a length above it is junk.
const LONGEST = 256;

pub const Mode = enum { off, transparency, cancelling };
/// The bytes are theirs.
pub const Strength = enum(u8) { high = 1, mid = 2, low = 3, adaptive = 4 };

pub const Part = struct { percent: u8, charging: bool };

pub const Noise = struct {
    /// Null for one that isn't known.
    mode: ?Mode,
    /// Null when the buds have no strengths.
    strength: ?Strength,
    /// What turns cancelling on again.
    on_byte: u8,
};

/// What the buds have answered. What they didn't is null.
pub const State = struct {
    /// Left, right, case.
    battery: [3]?Part = @splat(null),
    noise: ?Noise = null,
    low_latency: ?bool = null,
};

pub var state: State = .{};
/// Called when it's different.
pub var changed: *const fn () void = loop.nothing;

/// Of the connected earbuds; empty when there are none.
pub var address: []const u8 = "";
var address_buf: [17]u8 = undefined;

var watching = false;
var fd: c_int = -1;
var stage: enum {
    idle,
    connecting,
    /// Connected, and asked who it is.
    waiting,
    /// No answer to that, so asked the rest anyway.
    asking,
    talking,
} = .idle;
var channel: usize = 0;
var failures: usize = 0;
var since: i64 = 0;

var buf: [1024]u8 = undefined;
var len: usize = 0;

/// Somebody looks from now on.
pub fn open() void {
    watching = true;
    failures = 0;
    if (stage == .idle) connect();
}

/// Nobody does. Nothing stays behind.
pub fn close() void {
    watching = false;
    hangUp();
    state = .{};
}

/// Which earbuds are connected now.
pub fn follow(to: ?[]const u8) void {
    const new = to orelse "";
    if (std.mem.eql(u8, new, address)) return;
    drop();
    address = std.fmt.bufPrint(&address_buf, "{s}", .{new}) catch "";
    failures = 0;
    if (watching) connect();
}

/// Every other second while somebody looks: gives up on what doesn't answer,
/// tries again, and asks for what a pinch on a bud may have changed.
pub fn tick() void {
    if (!watching) return;
    const waited = c.monoMs() - since;
    switch (stage) {
        .idle => connect(),
        .connecting => if (waited > 8000) giveUpChannel("no connection"),
        .waiting => if (waited > 1500) {
            stage = .asking;
            since = c.monoMs();
            ask();
        },
        .asking => if (waited > 1500) giveUpChannel("silent"),
        .talking => if (state.noise != null) write(NOISE, GET, ""),
    }
}

// ---- what a click writes ----

pub fn setMode(to: Mode) void {
    const noise = state.noise orelse return;
    if (noise.mode == to) return;
    const byte: u8 = switch (to) {
        .off => 5,
        .transparency => 7,
        .cancelling => noise.on_byte,
    };
    write(SET_NOISE, SET, &.{ 1, byte, 0 });
}

pub fn setStrength(to: Strength) void {
    const noise = state.noise orelse return;
    // The row may still be folding away: a click on it must not turn cancelling on.
    if (noise.mode != .cancelling or noise.strength == null or noise.strength == to) return;
    write(SET_NOISE, SET, &.{ 1, @backingInt(to), 0 });
}

pub fn setLowLatency(on: bool) void {
    if (state.low_latency == null) return;
    write(SET_LATENCY, SET, &.{if (on) 1 else 2});
}

// ---- the link ----

fn connect() void {
    const to = parseAddress(address) orelse return;
    while (failures < ROUNDS * CHANNELS.len) {
        const s = c.socket(AF_BLUETOOTH, c.SOCK_STREAM | c.SOCK_NONBLOCK | c.SOCK_CLOEXEC, BTPROTO_RFCOMM);
        if (s < 0) return log.info("no Bluetooth sockets (error {d})", .{c.errno()});

        const at: SockaddrRc = .{ .address = to, .channel = CHANNELS[channel] };
        if (c.connect(s, &at, @sizeOf(SockaddrRc)) == 0 or c.errno() == EINPROGRESS) {
            loop.watchFor(s, c.POLLOUT, connected) catch {
                _ = c.close(s);
                return;
            };
            fd = s;
            stage = .connecting;
            since = c.monoMs();
            return;
        }
        log.info("channel {d}: refused (error {d})", .{ CHANNELS[channel], c.errno() });
        _ = c.close(s);
        if (!another()) return;
    }
}

/// Counts a channel that didn't work. False when all have had their turn and
/// the next round should wait a little.
fn another() bool {
    channel = (channel + 1) % CHANNELS.len;
    failures += 1;
    return failures % CHANNELS.len != 0;
}

fn giveUpChannel(why: []const u8) void {
    log.info("channel {d}: {s}", .{ CHANNELS[channel], why });
    drop();
    if (another()) connect();
}

/// The channel that was working closed: the same one again, a little later.
fn lost() void {
    log.info("the connection closed", .{});
    drop();
    failures += CHANNELS.len;
}

fn connected(s: c_int) void {
    var ready = [_]c.pollfd{.{ .fd = s, .events = c.POLLOUT }};
    if (s != fd or c.poll(&ready, 1, 0) <= 0) return;

    var err: c_int = 0;
    var size: u32 = @sizeOf(c_int);
    if (getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &size) != 0 or err != 0) {
        log.info("connect error {d}", .{err});
        return giveUpChannel("refused");
    }

    loop.unwatch(s);
    loop.watch(s, readable) catch return hangUp();
    stage = .waiting;
    since = c.monoMs();
    // A new session may ignore everything until it has been asked this.
    write(INFO, GET, "");
}

fn ask() void {
    write(BATTERY, GET, "");
    write(NOISE, GET, "");
    write(LATENCY, GET, "");
}

fn readable(s: c_int) void {
    if (s != fd) return;
    const n = c.read(s, buf[len..].ptr, buf.len - len);
    if (n < 0 and c.errno() == c.EAGAIN) return;
    if (n <= 0) return if (stage == .talking) lost() else giveUpChannel("hung up");
    len += @intCast(n);

    const before = state;
    var used: usize = 0;
    while (true) {
        const step, const found = take(buf[used..len]);
        used += step;
        const f = found orelse break;
        if (f.direction != ANSWER and f.direction != ACK and f.direction != EVENT) continue;

        apply(&state, f);

        // The first thing it says shows that this is the right channel.
        if (stage != .talking) {
            log.info("answering on channel {d}", .{CHANNELS[channel]});
            const unasked = stage == .waiting;
            stage = .talking;
            if (unasked) ask();
        }
        // Saying yes to a change doesn't say what it is now.
        if (f.direction == ACK and f.command == SET_NOISE) write(NOISE, GET, "");
        if (f.direction == ACK and f.command == SET_LATENCY) write(LATENCY, GET, "");
        // A write may have found the line dead, and taken everything with it.
        if (fd < 0) return;
    }
    std.mem.copyForwards(u8, &buf, buf[used..len]);
    len -= used;

    if (std.meta.eql(before, state)) return;
    report();
    changed();
}

/// For when something doesn't work: what was understood, nothing private.
fn report() void {
    var part: [3]i16 = @splat(-1);
    for (state.battery, &part) |b, *p| if (b) |x| {
        p.* = x.percent;
    };
    const mode = if (state.noise) |x| if (x.mode) |m| @tagName(m) else "unknown" else "not answered";
    const strength = if (state.noise) |x| if (x.strength) |s| @tagName(s) else "none" else "none";
    const latency = if (state.low_latency) |x| if (x) "on" else "off" else "not answered";
    log.info("battery left {d}, right {d}, case {d}; noise {s}, strength {s}; low latency {s}", .{ part[0], part[1], part[2], mode, strength, latency });
}

fn hangUp() void {
    if (fd >= 0) {
        loop.unwatch(fd);
        _ = c.close(fd);
        fd = -1;
    }
    stage = .idle;
    len = 0;
}

/// Hangs up and forgets what was said.
fn drop() void {
    hangUp();
    if (std.meta.eql(state, .{})) return;
    state = .{};
    changed();
}

fn write(command: u8, direction: u8, payload: []const u8) void {
    if (fd < 0) return;
    var out: [16]u8 = undefined;
    const bytes = frame(&out, command, direction, payload);
    if (send(fd, bytes.ptr, bytes.len, MSG_NOSIGNAL) != bytes.len) lost();
}

// ---- frames ----

/// A frame to send, with up to six bytes of payload.
fn frame(out: *[16]u8, command: u8, direction: u8, payload: []const u8) []const u8 {
    out[0..8].* = .{ 0x55, 0x60, 0x01, command, direction, @intCast(payload.len), 0, 1 };
    @memcpy(out[8..][0..payload.len], payload);
    const end = 8 + payload.len;
    std.mem.writeInt(u16, out[end..][0..2], Crc.hash(out[0..end]), .little);
    return out[0 .. end + 2];
}

const Frame = struct { command: u8, direction: u8, payload: []const u8 };

/// The first whole frame in `bytes`, skipping what isn't one, and how much of
/// `bytes` is done with.
fn take(bytes: []const u8) struct { usize, ?Frame } {
    var at: usize = 0;
    while (std.mem.indexOfScalarPos(u8, bytes, at, 0x55)) |start| : (at = start + 1) {
        const f = bytes[start..];
        if (f.len < 8) return .{ start, null };
        const n = std.mem.readInt(u16, f[5..7], .little);
        if (n > LONGEST) continue;

        const checked = f[1] & 0x20 != 0;
        const total: usize = 8 + n + @as(usize, if (checked) 2 else 0);
        if (f.len < total) return .{ start, null };
        if (checked) {
            const sum = std.mem.readInt(u16, f[total - 2 ..][0..2], .little);
            // CMF Buds Pro 2 sum only the payload in what they answer.
            if (sum != Crc.hash(f[0 .. total - 2]) and sum != Crc.hash(f[8 .. total - 2])) continue;
        }
        return .{ start + total, .{ .command = f[3], .direction = f[4], .payload = f[8..][0..n] } };
    }
    return .{ bytes.len, null };
}

/// Adds what one frame says to `to`.
fn apply(to: *State, f: Frame) void {
    const p = f.payload;
    if ((f.direction == ANSWER and f.command == BATTERY) or (f.direction == EVENT and f.command == BATTERY_CHANGED)) {
        battery(to, p);
    } else if ((f.direction == ANSWER and f.command == NOISE) or (f.direction == EVENT and f.command == NOISE_CHANGED)) {
        noiseControl(to, p);
    } else if (f.direction == ANSWER and f.command == LATENCY and p.len > 0) {
        to.low_latency = p[0] == 1;
    }
}

/// A count, then that many of: which part, and its percent with bit 7 for charging.
fn battery(to: *State, p: []const u8) void {
    if (p.len == 0) return;
    var parts: [3]?Part = @splat(null);
    for (0..@min(p[0], (p.len - 1) / 2)) |i| {
        const which = p[1 + 2 * i];
        const raw = p[2 + 2 * i];
        // 2 is left, 3 right, 4 the case.
        if (which < 2 or which > 4 or raw & 0x7f > 100) continue;
        parts[which - 2] = .{ .percent = raw & 0x7f, .charging = raw & 0x80 != 0 };
    }
    to.battery = parts;
}

/// Threes of: kind, value, nothing. Kind 1 is the mode, 2 the strength, which
/// they remember while cancelling is off.
fn noiseControl(to: *State, p: []const u8) void {
    var byte: ?u8 = null;
    var strength: ?Strength = null;
    var i: usize = 0;
    while (i + 1 < p.len) : (i += 3) {
        if (p[i] == 1) byte = p[i + 1];
        if (p[i] == 2) strength = strengthOf(p[i + 1]);
    }
    const b = byte orelse return;
    const mode: ?Mode = switch (b) {
        0, 5 => .off,
        7 => .transparency,
        1...4 => .cancelling,
        else => null,
    };
    // Only one of the strengths as the mode itself also says there are some.
    if (strength == null and b >= 2 and b <= 4) strength = strengthOf(b);

    const on_byte: u8 = if (strength) |s| @backingInt(s) else if (mode == .cancelling) b else if (to.noise) |old| old.on_byte else 1;
    to.noise = .{ .mode = mode, .strength = strength, .on_byte = on_byte };
}

fn strengthOf(b: u8) ?Strength {
    return if (b >= 1 and b <= 4) @fromBackingInt(b) else null;
}

/// "AA:BB:CC:DD:EE:FF" as the kernel wants it, last byte first.
fn parseAddress(s: []const u8) ?[6]u8 {
    if (s.len != 17) return null;
    var out: [6]u8 = undefined;
    for (0..6) |i| out[5 - i] = std.fmt.parseInt(u8, s[i * 3 ..][0..2], 16) catch return null;
    return out;
}

// ---- tests, with frames recorded from real devices by the projects above ----

fn hex(comptime s: []const u8) [(s.len + 1) / 3]u8 {
    @setEvalBranchQuota(100_000);
    var out: [(s.len + 1) / 3]u8 = undefined;
    for (&out, 0..) |*b, i| b.* = std.fmt.parseInt(u8, s[i * 3 ..][0..2], 16) catch unreachable;
    return out;
}

test "what is sent is what their app's channel was seen to accept" {
    var out: [16]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &hex("55 60 01 06 c0 00 00 01 91 1f"), frame(&out, INFO, GET, ""));
    try std.testing.expectEqualSlices(u8, &hex("55 60 01 0f f0 03 00 01 01 05 00 fb 17"), frame(&out, SET_NOISE, SET, &.{ 1, 5, 0 }));
    try std.testing.expectEqualSlices(u8, &hex("55 60 01 40 f0 01 00 01 01 50 32"), frame(&out, SET_LATENCY, SET, &.{1}));
}

/// Battery, noise, latency, then the case shows up (CMF Buds 2).
const RECORDED = hex("55 60 01 07 40 05 00 01 02 02 64 03 64 32 89") ++
    hex("55 60 01 1e 40 06 00 01 01 05 00 02 01 00 b6 2a") ++
    hex("55 60 01 41 40 01 00 01 02 50 38") ++
    hex("55 20 01 01 e0 07 00 00 03 02 64 03 64 04 55 2d 75");

/// Everything `bytes` says, fed in two pieces the way a socket may.
fn hear(bytes: []const u8, split: usize) struct { State, usize } {
    var s: State = .{};
    var held: [1024]u8 = undefined;
    var n: usize = 0;
    var frames: usize = 0;
    for ([_][]const u8{ bytes[0..split], bytes[split..] }) |piece| {
        @memcpy(held[n..][0..piece.len], piece);
        n += piece.len;
        var used: usize = 0;
        while (true) {
            const step, const found = take(held[used..n]);
            used += step;
            apply(&s, found orelse break);
            frames += 1;
        }
        std.mem.copyForwards(u8, &held, held[used..n]);
        n -= used;
    }
    return .{ s, frames };
}

test "recorded frames, split at every byte" {
    for (0..RECORDED.len + 1) |split| {
        const s, const frames = hear(&RECORDED, split);
        try std.testing.expectEqual(4, frames);
        try std.testing.expectEqual(Part{ .percent = 100, .charging = false }, s.battery[0].?);
        try std.testing.expectEqual(Part{ .percent = 100, .charging = false }, s.battery[1].?);
        try std.testing.expectEqual(Part{ .percent = 85, .charging = false }, s.battery[2].?);
        try std.testing.expectEqual(Noise{ .mode = .off, .strength = .high, .on_byte = 1 }, s.noise.?);
        try std.testing.expectEqual(false, s.low_latency.?);
    }
}

test "junk, a broken checksum and an absurd length are stepped over" {
    const good = hex("55 60 01 41 40 01 00 01 01 10 39");
    var broken = good;
    broken[8] = 2;
    const absurd = hex("55 60 01 41 40 ff ff 01");
    const bytes = hex("00 55 ff 13") ++ broken ++ absurd ++ good;
    for (0..bytes.len + 1) |split| {
        const s, const frames = hear(&bytes, split);
        try std.testing.expectEqual(1, frames);
        try std.testing.expectEqual(true, s.low_latency.?);
    }
    // Only junk: none of it is kept.
    const step, const found = take(&hex("01 02 03"));
    try std.testing.expectEqual(3, step);
    try std.testing.expectEqual(null, found);
}

test "frames without a checksum, and only what a part reports" {
    // CMF Headphone Pro pushes these; one battery for both ears isn't a part shown here.
    const bytes = hex("55 00 03 03 e0 06 00 00 01 07 00 02 04 00") ++ hex("55 00 03 01 e0 03 00 00 01 06 0f");
    const s, const frames = hear(&bytes, 0);
    try std.testing.expectEqual(2, frames);
    try std.testing.expectEqual(Noise{ .mode = .transparency, .strength = .adaptive, .on_byte = 4 }, s.noise.?);
    try std.testing.expectEqual(@as([3]?Part, @splat(null)), s.battery);
    try std.testing.expectEqual(null, s.low_latency);
}

test "payloads can say anything" {
    var s: State = .{};
    // A count larger than what follows, a level past 100, a part nobody knows, a charging case.
    battery(&s, &.{ 200, 2, 127, 9, 50, 4, 0x80 | 40, 3 });
    try std.testing.expectEqual([3]?Part{ null, null, .{ .percent = 40, .charging = true } }, s.battery);

    noiseControl(&s, &.{1});
    try std.testing.expectEqual(null, s.noise);
    // No strengths at all, and then off again: cancelling goes back on the same way.
    noiseControl(&s, &.{ 1, 1, 0 });
    try std.testing.expectEqual(Noise{ .mode = .cancelling, .strength = null, .on_byte = 1 }, s.noise.?);
    noiseControl(&s, &.{ 1, 5, 0, 2, 99, 0 });
    try std.testing.expectEqual(Noise{ .mode = .off, .strength = null, .on_byte = 1 }, s.noise.?);
    noiseControl(&s, &.{ 1, 200, 0 });
    try std.testing.expectEqual(null, s.noise.?.mode);
}

extern fn socketpair(domain: c_int, ty: c_int, proto: c_int, fds: *[2]c_int) c_int;

test "the link: asks once it's heard, reads a change back, and gives up after three hang ups" {
    var pair: [2]c_int = undefined;
    try std.testing.expectEqual(0, socketpair(c.AF_UNIX, c.SOCK_STREAM | c.SOCK_NONBLOCK, 0, &pair));
    defer channel = 0;
    defer failures = 0;
    defer state = .{};
    fd = pair[0];
    stage = .waiting;

    var out: [16]u8 = undefined;
    var sent: [64]u8 = undefined;
    const say = struct {
        fn say(to: c_int, bytes: []const u8) void {
            _ = c.write(to, bytes.ptr, bytes.len);
            readable(fd);
        }
    }.say;

    // It says who it is: now it's asked for the rest.
    say(pair[1], frame(&out, INFO, ANSWER, ""));
    try std.testing.expectEqual(.talking, stage);
    try std.testing.expectEqual(30, c.read(pair[1], &sent, sent.len));

    // Yes to a change: what is it now?
    say(pair[1], frame(&out, SET_NOISE, ACK, &.{0}));
    try std.testing.expectEqual(10, c.read(pair[1], &sent, sent.len));
    try std.testing.expectEqualSlices(u8, frame(&out, NOISE, GET, ""), sent[0..10]);

    say(pair[1], frame(&out, LATENCY, ANSWER, &.{1}));
    try std.testing.expectEqual(true, state.low_latency);

    // Hung up: nothing is kept, and the same channel has two more goes.
    _ = c.close(pair[1]);
    readable(fd);
    try std.testing.expectEqual(.idle, stage);
    try std.testing.expectEqual(State{}, state);
    try std.testing.expectEqual(0, channel);
    lost();
    lost();
    try std.testing.expectEqual(ROUNDS * CHANNELS.len, failures);
}

test "each channel in turn, with a pause after the last" {
    defer channel = 0;
    defer failures = 0;
    for (1..CHANNELS.len + 1) |i| try std.testing.expectEqual(i < CHANNELS.len, another());
    try std.testing.expectEqual(0, channel);
}

test "an address" {
    try std.testing.expectEqual([6]u8{ 0xff, 0xee, 0xdd, 0xcc, 0xbb, 0x0a }, parseAddress("0A:BB:CC:DD:EE:FF").?);
    try std.testing.expectEqual(null, parseAddress("0A:BB:CC"));
    try std.testing.expectEqual(null, parseAddress("zz:BB:CC:DD:EE:FF"));
}
