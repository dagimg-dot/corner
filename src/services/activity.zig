//! What the machine is doing right now: each core, the network, the disk, the
//! fans and the power. Reads only between `open` and `close`.
const std = @import("std");
const Aside = @import("platform").Aside;
const c = @import("platform").c;
const loop = @import("platform").loop;

pub const MOST_CORES = 64;
/// How many seconds of the network are kept.
pub const HISTORY = 22;

pub const Core = struct {
    /// 0 to 1.
    busy: f32 = 0,
    /// 1 for the strongest cores of this machine, less for those that save power.
    strength: f32 = 1,
};

/// Bytes a second.
pub const Flow = struct { in: f32 = 0, out: f32 = 0 };

var core_buf: [MOST_CORES]Core = undefined;
/// The weakest first.
pub var cores: []Core = &.{};
/// How busy they are together, 0 to 1.
pub var busy: f32 = 0;
pub var disk: Flow = .{};
/// The last seconds of the network, the newest at the end.
pub var network: [HISTORY]Flow = @splat(.{});
/// How fast the fans turn, 0 to 1; null without fans.
pub var fans: ?f32 = null;
/// What the whole machine uses; null when it doesn't say.
pub var watts: ?f32 = null;
/// False until the first reading: everything here is a difference between two.
pub var known = false;
/// Soon after opening, so there is something to see; then every second.
const FIRST = 250;
const EVERY = 1000;

/// When to read next; null while closed.
var next: ?i64 = null;
/// Called after every reading.
var tell: *const fn () void = loop.nothing;
var before: Counters = .{};

pub fn start() !void {
    try loop.beforeSleep(tick);
}

pub fn open(then: *const fn () void) void {
    tell = then;
    known = false;
    network = @splat(.{});
    disk = .{};
    busy = 0;

    before = .read();
    findCores(before.cores);
    sensors = .find();
    next = before.ms + FIRST;
}

pub fn close() void {
    next = null;
}

fn tick(ms: i64) i64 {
    const at = next orelse return loop.NEVER;
    if (ms < at) return at - ms;

    Aside(Sensors, Reading, Reading.read, got).ask(sensors);
    next = ms + EVERY;
    return EVERY;
}

const Reading = struct {
    counters: Counters,
    fans: ?f32,
    watts: ?f32,

    fn read(from: Sensors) Reading {
        return .{ .counters = .read(), .fans = from.fans(), .watts = from.power() };
    }
};

fn got(reading: Reading) void {
    const now = reading.counters;
    // Asked for before the panel closed, or closed and opened again.
    if (next == null or now.ms < before.ms) return;

    const seconds = @as(f32, @floatFromInt(@max(now.ms - before.ms, 1))) / 1000;

    var part: u64 = 0;
    var whole: u64 = 0;
    for (cores, order[0..cores.len]) |*core, i| {
        const b = now.cores[i].busy -| before.cores[i].busy;
        const t = now.cores[i].total -| before.cores[i].total;
        core.busy = share(b, t);
        part += b;
        whole += t;
    }
    busy = share(part, whole);

    std.mem.copyForwards(Flow, network[0 .. HISTORY - 1], network[1..]);
    network[HISTORY - 1] = now.network.since(before.network, seconds);
    disk = now.disk.since(before.disk, seconds);
    fans = reading.fans;
    watts = reading.watts;

    before = now;
    known = true;
    tell();
}

fn share(part: u64, whole: u64) f32 {
    return if (whole == 0) 0 else @min(@as(f32, @floatFromInt(part)) / @as(f32, @floatFromInt(whole)), 1);
}

// ---- the kernel's counters ----

/// Counted since the machine started.
const Bytes = struct {
    in: u64 = 0,
    out: u64 = 0,

    /// An interface that went away takes its count with it: that is no traffic.
    fn since(now: Bytes, old: Bytes, seconds: f32) Flow {
        return .{
            .in = @as(f32, @floatFromInt(now.in -| old.in)) / seconds,
            .out = @as(f32, @floatFromInt(now.out -| old.out)) / seconds,
        };
    }
};

const Time = struct { busy: u64 = 0, total: u64 = 0 };

const Counters = struct {
    ms: i64 = 0,
    /// By the kernel's number. A core that is off has no time at all.
    cores: [MOST_CORES]Time = @splat(.{}),
    network: Bytes = .{},
    disk: Bytes = .{},

    fn read() Counters {
        var buf: [32 * 1024]u8 = undefined;
        return .{
            .ms = c.monoMs(),
            .cores = coreTimes(c.readSmall("/proc/stat", &buf) orelse ""),
            .network = networkBytes(c.readSmall("/proc/net/dev", &buf) orelse ""),
            .disk = diskBytes(c.readSmall("/proc/diskstats", &buf) orelse ""),
        };
    }
};

fn number(s: ?[]const u8) u64 {
    return std.fmt.parseInt(u64, s orelse return 0, 10) catch 0;
}

fn coreTimes(stat: []const u8) [MOST_CORES]Time {
    var out: [MOST_CORES]Time = @splat(.{});
    var lines = std.mem.tokenizeScalar(u8, stat, '\n');
    while (lines.next()) |line| {
        // The first line, "cpu ", is all of them together.
        if (!std.mem.startsWith(u8, line, "cpu")) break;
        if (line.len < 4 or line[3] == ' ') continue;

        // cpu3 user nice system idle iowait irq softirq steal
        var it = std.mem.tokenizeScalar(u8, line[3..], ' ');
        const i = std.fmt.parseInt(usize, it.next().?, 10) catch continue;
        if (i >= MOST_CORES) continue;
        for (0..8) |field| {
            const v = number(it.next());
            out[i].total += v;
            if (field != 3 and field != 4) out[i].busy += v;
        }
    }
    return out;
}

/// Only what is plugged in or on the air: containers and tunnels go through
/// those too, and would count twice.
fn networkBytes(dev: []const u8) Bytes {
    var out: Bytes = .{};
    var lines = std.mem.tokenizeScalar(u8, dev, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], " ");
        for ([_][]const u8{ "wl", "en", "eth", "ww", "usb" }) |real| {
            if (std.mem.startsWith(u8, name, real)) break;
        } else continue;

        // bytes packets errs drop fifo frame compressed multicast | bytes ...
        var it = std.mem.tokenizeScalar(u8, line[colon + 1 ..], ' ');
        out.in += number(it.next());
        for (0..7) |_| _ = it.next();
        out.out += number(it.next());
    }
    return out;
}

fn diskBytes(stats: []const u8) Bytes {
    const SECTOR = 512; // in this file, whatever the disk's own are
    var out: Bytes = .{};
    var lines = std.mem.tokenizeScalar(u8, stats, '\n');
    while (lines.next()) |line| {
        // major minor name reads merged sectors ms writes merged sectors
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        _ = it.next();
        _ = it.next();
        if (!isDisk(it.next() orelse continue)) continue;
        _ = it.next();
        _ = it.next();
        out.in += number(it.next()) * SECTOR;
        for (0..3) |_| _ = it.next();
        out.out += number(it.next()) * SECTOR;
    }
    return out;
}

/// A whole disk, not one of its parts, which count the same bytes again.
fn isDisk(name: []const u8) bool {
    for ([_][]const u8{ "nvme", "mmcblk" }) |kind| {
        if (std.mem.startsWith(u8, name, kind)) return std.mem.indexOfScalar(u8, name[kind.len..], 'p') == null;
    }
    for ([_][]const u8{ "sd", "vd" }) |kind| {
        if (std.mem.startsWith(u8, name, kind)) return !std.ascii.isDigit(name[name.len - 1]);
    }
    return false;
}

// ---- how strong the cores are ----

/// The kernel's number of each of `cores`.
var order: [MOST_CORES]u8 = undefined;

fn findCores(times: [MOST_CORES]Time) void {
    var strength: [MOST_CORES]u64 = @splat(0);
    var n: usize = 0;
    for (times, 0..) |t, i| {
        if (t.total == 0) continue;
        // Only machines with more than one kind of core have this file.
        strength[i] = file("/sys/devices/system/cpu/cpu{d}/cpu_capacity", .{i}) orelse 1;
        order[n] = @intCast(i);
        n += 1;
    }

    std.mem.sort(u8, order[0..n], &strength, struct {
        fn weaker(s: *const [MOST_CORES]u64, a: u8, b: u8) bool {
            return if (s[a] == s[b]) a < b else s[a] < s[b];
        }
    }.weaker);

    cores = core_buf[0..n];
    for (cores, order[0..n]) |*core, i| core.* = .{ .strength = share(strength[i], strength[order[n - 1]]) };
}

fn file(comptime path: []const u8, args: anytype) ?u64 {
    var buf: [32]u8 = undefined;
    return std.fmt.parseInt(u64, text(path, args, &buf) orelse return null, 10) catch null;
}

fn text(comptime path: []const u8, args: anytype, buf: []u8) ?[]const u8 {
    var pb: [96]u8 = undefined;
    const p = std.mem.printSentinel(&pb, path, args, 0) catch return null;
    return std.mem.trim(u8, c.readSmall(p, buf) orelse return null, " \n");
}

// ---- fans and power ----

var sensors: Sensors = .{};

/// Where in /sys/class/hwmon they are. The numbers there can differ after every start.
const Sensors = struct {
    const Fan = struct { dir: u8, n: u8, most: u64 };

    fan: [4]Fan = undefined,
    fan_count: usize = 0,
    /// The sensor and its number for the power of the whole machine.
    whole: ?[2]u8 = null,

    fn find() Sensors {
        var out: Sensors = .{};
        var buf: [32]u8 = undefined;
        for (0..32) |d| {
            const dir: u8 = @intCast(d);
            _ = text("/sys/class/hwmon/hwmon{d}/name", .{dir}, &buf) orelse continue;

            for (1..5) |i| {
                const n: u8 = @intCast(i);
                if (out.fan_count < out.fan.len) if (file("/sys/class/hwmon/hwmon{d}/fan{d}_max", .{ dir, n })) |most| if (most > 0) {
                    out.fan[out.fan_count] = .{ .dir = dir, .n = n, .most = most };
                    out.fan_count += 1;
                };
                const label = text("/sys/class/hwmon/hwmon{d}/power{d}_label", .{ dir, n }, &buf) orelse continue;
                if (std.mem.eql(u8, label, "Total System Power")) out.whole = .{ dir, n };
            }
        }
        return out;
    }

    /// The fastest one: that is the one you hear.
    fn fans(s: *const Sensors) ?f32 {
        if (s.fan_count == 0) return null;
        var most: f32 = 0;
        for (s.fan[0..s.fan_count]) |f| most = @max(most, share(file("/sys/class/hwmon/hwmon{d}/fan{d}_input", .{ f.dir, f.n }) orelse 0, f.most));
        return most;
    }

    fn power(s: *const Sensors) ?f32 {
        const at = s.whole orelse return null;
        const micro = file("/sys/class/hwmon/hwmon{d}/power{d}_input", .{ at[0], at[1] }) orelse return null;
        return @as(f32, @floatFromInt(micro)) / 1_000_000;
    }
};

test "each core by its own number, without waiting for the disk" {
    const t = coreTimes("cpu  9 9 9 9 9 9 9 9 0 0\ncpu0 10 0 5 80 5 0 0 0 0 0\ncpu3 1 1 1 1 1 1 1 1 0 0\nintr 5 1 2\ncpu4 9 9\n");
    try std.testing.expectEqual(Time{ .busy = 15, .total = 100 }, t[0]);
    try std.testing.expectEqual(Time{ .busy = 6, .total = 8 }, t[3]);
    try std.testing.expectEqual(0, t[1].total);
    try std.testing.expectEqual(0, t[4].total);
}

test "only real networks count, not what containers send among themselves" {
    const dev =
        \\Inter-|   Receive                                                |  Transmit
        \\ face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
        \\    lo: 999 1 0 0 0 0 0 0 999 1 0 0 0 0 0 0
        \\br-acb75dade975: 999 1 0 0 0 0 0 0 999 1 0 0 0 0 0 0
        \\veth4854f8d: 999 1 0 0 0 0 0 0 999 1 0 0 0 0 0 0
        \\ wlan0:7000 5 0 0 0 0 0 1 300 4 1 56 0 0 0 0
        \\enp2s0: 11 1 0 0 0 0 0 0 22 1 0 0 0 0 0 0
        \\
    ;
    try std.testing.expectEqual(Bytes{ .in = 7011, .out = 322 }, networkBytes(dev));
}

test "a disk counts once, not again for each of its parts" {
    const stats =
        \\ 259 0 nvme0n1 5 1 100 9 6 2 40 7 0 4 2
        \\ 259 1 nvme0n1p1 5 1 100 9 6 2 40 7 0 4 2
        \\   8 0 sda 1 0 10 1 1 0 1 1 0 0 0
        \\   8 1 sda1 1 0 10 1 1 0 1 1 0 0 0
        \\ 254 0 dm-0 1 0 10 1 1 0 1 1 0 0 0
        \\ 252 0 zram0 1 0 10 1 1 0 1 1 0 0 0
        \\
    ;
    try std.testing.expectEqual(Bytes{ .in = 110 * 512, .out = 41 * 512 }, diskBytes(stats));
}

test "a network that goes away is no traffic" {
    const f = (Bytes{ .in = 10, .out = 500 }).since(.{ .in = 9000, .out = 100 }, 2);
    try std.testing.expectEqual(Flow{ .in = 0, .out = 200 }, f);
}
