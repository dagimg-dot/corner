//! The battery, how busy the machine is, and the screen's brightness, from the
//! kernel's files.
const std = @import("std");
const c = @import("platform").c;
const loop = @import("platform").loop;
const job = @import("platform").job;

pub var battery: Battery = .{};
pub var load: Load = .{};
/// The last minutes of `load`, oldest first after `at`.
pub var history: struct { cpu: [HISTORY]u8 = @splat(0), memory: [HISTORY]u8 = @splat(0), at: usize = 0 } = .{};
pub const HISTORY = 60;
/// Called when any of it is different.
pub var changed: *const fn () void = loop.nothing;

pub fn start() !void {
    look();
    try loop.every(3, look);
}

fn look() void {
    const before = .{ battery, load.cpu, load.memory };
    battery = .read();
    load = load.read();
    history.cpu[history.at] = load.cpu;
    history.memory[history.at] = load.memory;
    history.at = (history.at + 1) % HISTORY;
    if (!std.meta.eql(before, .{ battery, load.cpu, load.memory })) changed();
}

pub const Battery = struct {
    present: bool = false,
    percent: u8 = 0,
    charging: bool = false,
    full: bool = false,
    /// On the charger but not charging, such as holding at the limit.
    plugged: bool = false,
    /// Until it's empty or full; 0 when the kernel doesn't know.
    minutes: u32 = 0,

    /// The first battery in /sys/class/power_supply (macsmc-battery on Apple
    /// silicon, BAT0 elsewhere).
    fn read() Battery {
        for ([_][]const u8{ "macsmc-battery", "BAT0", "BAT1" }) |name| {
            // From the energy, as UPower does: macsmc's own `capacity` reads a few percent high.
            const most = supply(name, "energy_full") orelse 0;
            const percent = if (most > 0) (supply(name, "energy_now") orelse 0) * 100 / most else supply(name, "capacity") orelse continue;

            var buf: [32]u8 = undefined;
            var b = of(@intCast(@min(percent, 100)), supplyText(name, "status", &buf) orelse "");
            if (!b.full and !b.plugged) b.minutes = @intCast((supply(name, if (b.charging) "time_to_full_now" else "time_to_empty_now") orelse 0) / 60);
            return b;
        }
        return .{};
    }

    /// What the kernel's `status` means at this level.
    fn of(percent: u8, status: []const u8) Battery {
        const said_full = std.mem.startsWith(u8, status, "Full");
        // Some say "Full" while they hold at a limit, well below the top.
        const full = said_full and percent >= 95;
        return .{
            .present = true,
            .percent = percent,
            .charging = full or std.mem.startsWith(u8, status, "Charging"),
            .full = full,
            .plugged = std.mem.startsWith(u8, status, "Not charging") or (said_full and !full),
        };
    }
};

fn supplyText(name: []const u8, what: []const u8, buf: []u8) ?[]const u8 {
    var pb: [96]u8 = undefined;
    const path = std.mem.printSentinel(&pb, "/sys/class/power_supply/{s}/{s}", .{ name, what }, 0) catch return null;
    return std.mem.trim(u8, c.readSmall(path, buf) orelse return null, " \n");
}

fn supply(name: []const u8, what: []const u8) ?u64 {
    var buf: [32]u8 = undefined;
    return std.fmt.parseInt(u64, supplyText(name, what, &buf) orelse return null, 10) catch null;
}

/// How busy the machine is, in percent.
pub const Load = struct {
    cpu: u8 = 0,
    memory: u8 = 0,
    memory_kb: u64 = 0,
    total_kb: u64 = 0,
    swap_kb: u64 = 0,
    busy: u64 = 0,
    total: u64 = 0,

    fn read(before: Load) Load {
        var out = before;
        var buf: [2048]u8 = undefined;

        if (c.readSmall("/proc/stat", &buf)) |stat| {
            // cpu user nice system idle iowait irq softirq steal
            var it = std.mem.tokenizeAny(u8, stat[0 .. std.mem.indexOfScalar(u8, stat, '\n') orelse stat.len], " cpu");
            out.busy = 0;
            out.total = 0;
            for (0..8) |i| {
                const v = std.fmt.parseInt(u64, it.next() orelse break, 10) catch break;
                out.total += v;
                if (i != 3 and i != 4) out.busy += v;
            }
            out.cpu = percent(out.busy -| before.busy, out.total -| before.total);
        }

        if (c.readSmall("/proc/meminfo", &buf)) |info| {
            const total = field(info, "MemTotal:");
            out.memory_kb = total -| field(info, "MemAvailable:");
            out.total_kb = total;
            out.swap_kb = field(info, "SwapTotal:") -| field(info, "SwapFree:");
            out.memory = percent(out.memory_kb, total);
        }
        return out;
    }

    fn field(info: []const u8, name: []const u8) u64 {
        const at = (std.mem.indexOf(u8, info, name) orelse return 0) + name.len;
        var it = std.mem.tokenizeScalar(u8, info[at..], ' ');
        return std.fmt.parseInt(u64, it.next() orelse return 0, 10) catch 0;
    }

    fn percent(part: u64, whole: u64) u8 {
        return if (whole == 0) 0 else @intCast(@min(part * 100 / whole, 100));
    }
};

test "holding on the charger is neither charging nor on battery" {
    const held = Battery.of(80, "Not charging");
    try std.testing.expect(held.plugged and !held.charging and !held.full);
    try std.testing.expect(Battery.of(80, "Full").plugged);
    try std.testing.expect(Battery.of(99, "Full").full);
    try std.testing.expect(!Battery.of(50, "Discharging").plugged);
    try std.testing.expect(Battery.of(50, "Charging").charging);
}

// ---- brightness ----

/// Names in /sys/class/backlight, the first that exists is used.
pub const BACKLIGHTS = [_][:0]const u8{ "apple-panel-bl", "intel_backlight", "amdgpu_bl1", "amdgpu_bl0" };

/// From 0 to 1; null without a backlight.
pub fn brightness() ?f32 {
    const now = light("brightness") orelse return null;
    const most = light("max_brightness") orelse return null;
    return @as(f32, @floatFromInt(now)) / @as(f32, @floatFromInt(@max(most, 1)));
}

/// The first screen in /sys/class/backlight.
fn light(what: []const u8) ?u64 {
    for (BACKLIGHTS) |name| {
        var path_buf: [96]u8 = undefined;
        var buf: [16]u8 = undefined;
        const path = std.mem.printSentinel(&path_buf, "/sys/class/backlight/{s}/{s}", .{ name, what }, 0) catch return null;
        const text = c.readSmall(path, &buf) orelse continue;
        return std.fmt.parseInt(u64, std.mem.trim(u8, text, " \n"), 10) catch null;
    }
    return null;
}

/// Never darker than this: the screen would look off.
pub const DIMMEST: f32 = 0.05;
var sending: job.Latest = .{ .start = sendBrightness };

pub fn setBrightness(to: f32) void {
    sending.send(0, @intFromFloat(@round(std.math.clamp(to, DIMMEST, 1) * 100)));
}

fn sendBrightness(_: usize, percent: u8, done: job.Done, back: usize) void {
    var buf: [8]u8 = undefined;
    const value = std.fmt.bufPrint(&buf, "{d}%", .{percent}) catch return;
    _ = job.run(&.{ "brightnessctl", "--class=backlight", "-q", "set", value }, "", done, back);
}
