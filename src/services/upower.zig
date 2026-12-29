//! What UPower on the system bus knows about the battery: its health, its last
//! day and where charging stops. It also sees "charge to 100% once" through,
//! and says when to look again.
const std = @import("std");
const c = @import("platform").c;
const dbus = @import("platform").dbus;
const loop = @import("platform").loop;
const state = @import("platform").state;

const NAME = "org.freedesktop.UPower";
const ROOT = "/org/freedesktop/UPower";
const DEVICE = NAME ++ ".Device";
const PROPERTIES = "org.freedesktop.DBus.Properties";

pub const Info = struct {
    /// Percent of what it held when new, watts in or out, degrees. 0 when unknown.
    health: f64 = 0,
    watts: f64 = 0,
    celsius: f64 = 0,
    cycles: i32 = 0,
    percent: f64 = 0,
    /// UPower's own number for charging, discharging, full...
    state: i32 = 0,
    can_limit: bool = false,
    limited: bool = false,
    start: i32 = 0,
    end: i32 = 0,

    /// Where charging stops when limited; null when there's no limit to offer.
    pub fn stopsAt(i: Info) ?u7 {
        return if (i.can_limit and i.end > 0 and i.end < 100) @intCast(i.end) else null;
    }
};

pub var info: Info = .{};
/// UPower is there and has a battery.
pub var found = false;
/// Nothing feeds the machine.
pub var on_battery = false;
/// The last change of the limit was refused.
pub var failed = false;

/// "Charge to 100% once": `waiting` until the charger is there, then `plugged`
/// until the battery is full or the charger is gone.
pub const Once = enum { off, waiting, plugged };
pub var once: Once = .off;

/// Called when any of it is different.
pub var changed: *const fn () void = loop.nothing;

/// Which battery it is, and the ones still to be asked.
var path_buf: [128:0]u8 = undefined;
var path: [:0]const u8 = "";
var paths: [16][128:0]u8 = undefined;
var count: usize = 0;
var asked: usize = 0;
/// An answer to an older search doesn't count.
var search: usize = 0;
/// Changes of the limit that haven't been answered.
var sending: u32 = 0;

/// Needs `dbus.start` and `state.load`.
pub fn start() void {
    once = std.meta.stringToEnum(Once, state.get("charge-once") orelse "") orelse .off;
    const b = dbus.connectSystem() orelse return;
    const properties = "type='signal',sender='" ++ NAME ++ "',interface='" ++ PROPERTIES ++ "',member='PropertiesChanged'";
    const owner = "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" ++ NAME ++ "'";
    if (dbus.sd_bus_add_match(b, null, properties, onProperties, null) < 0 or dbus.sd_bus_add_match(b, null, owner, onOwner, null) < 0) std.log.err("can't follow the battery", .{});
    discover();
}

// ---- finding the battery ----

fn discover() void {
    search +%= 1;
    found = false;
    path = "";
    const b = dbus.system orelse return;
    _ = dbus.sd_bus_call_method_async(b, null, NAME, ROOT, PROPERTIES, "GetAll", gotDaemon, @ptrFromInt(search), "s", @as([*:0]const u8, NAME));
}

fn current(data: ?*anyopaque, m: *dbus.Message) bool {
    return @intFromPtr(data) == search and dbus.sd_bus_message_is_method_error(m, null) <= 0;
}

fn gotDaemon(m: *dbus.Message, data: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    if (!current(data, m)) return 1;
    _ = dbus.eachEntry(m, {}, daemonEntry);
    _ = dbus.sd_bus_call_method_async(dbus.system orelse return 1, null, NAME, ROOT, NAME, "EnumerateDevices", gotDevices, data, "");
    return 1;
}

fn daemonEntry(_: void, m: *dbus.Message, key: []const u8) bool {
    if (!std.mem.eql(u8, key, "OnBattery")) return false;
    on_battery = dbus.variant(m, bool) orelse return false;
    return true;
}

fn gotDevices(m: *dbus.Message, data: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    if (!current(data, m)) return 1;
    count = 0;
    asked = 0;
    if (dbus.sd_bus_message_enter_container(m, 'a', "o") <= 0) return 1;
    var p: [*:0]const u8 = "";
    while (count < paths.len and dbus.sd_bus_message_read(m, "o", &p) > 0) {
        _ = std.mem.printSentinel(&paths[count], "{s}", .{p}, 0) catch continue;
        count += 1;
    }
    askNext();
    return 1;
}

fn askNext() void {
    if (asked >= count) return changed();
    const b = dbus.system orelse return;
    _ = dbus.sd_bus_call_method_async(b, null, NAME, &paths[asked], PROPERTIES, "GetAll", gotDevice, @ptrFromInt(search), "s", @as([*:0]const u8, DEVICE));
}

const Device = struct {
    info: Info = .{},
    kind: i32 = 0,
    supplies: bool = false,
    present: bool = false,
};

fn gotDevice(m: *dbus.Message, data: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    if (@intFromPtr(data) != search) return 1;
    var d: Device = .{};
    if (dbus.sd_bus_message_is_method_error(m, null) <= 0) _ = dbus.eachEntry(m, &d, deviceEntry);

    // 2 is a battery. A headset's is one too, but it doesn't supply this machine.
    if (d.kind != 2 or !d.supplies or !d.present) {
        asked += 1;
        askNext();
        return 1;
    }
    path = std.mem.printSentinel(&path_buf, "{s}", .{std.mem.sliceTo(&paths[asked], 0)}, 0) catch return 1;
    info = d.info;
    found = true;
    check();
    changed();
    return 1;
}

fn deviceEntry(d: *Device, m: *dbus.Message, key: []const u8) bool {
    if (std.mem.eql(u8, key, "Type")) {
        d.kind = dbus.variant(m, i32) orelse return false;
    } else if (std.mem.eql(u8, key, "PowerSupply")) {
        d.supplies = dbus.variant(m, bool) orelse return false;
    } else if (std.mem.eql(u8, key, "IsPresent")) {
        d.present = dbus.variant(m, bool) orelse return false;
    } else return infoEntry(&d.info, m, key);
    return true;
}

fn infoEntry(i: *Info, m: *dbus.Message, key: []const u8) bool {
    const fields = .{
        .{ "Capacity", "health" },                    .{ "EnergyRate", "watts" },
        .{ "Temperature", "celsius" },                .{ "ChargeCycles", "cycles" },
        .{ "Percentage", "percent" },                 .{ "State", "state" },
        .{ "ChargeThresholdSupported", "can_limit" }, .{ "ChargeThresholdEnabled", "limited" },
        .{ "ChargeStartThreshold", "start" },         .{ "ChargeEndThreshold", "end" },
    };
    inline for (fields) |f| if (std.mem.eql(u8, key, f[0])) {
        const T = @FieldType(Info, f[1]);
        const value = dbus.variant(m, T) orelse return false;
        // Nothing here is ever huge; a broken device must not become a broken number.
        @field(i, f[1]) = switch (T) {
            f64 => if (value >= 0 and value < 10000) value else 0,
            else => value,
        };
        return true;
    };
    return false;
}

// ---- following it ----

fn onProperties(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    const from = std.mem.span(dbus.sd_bus_message_get_path(m) orelse return 0);
    var iface: [*:0]const u8 = "";
    if (dbus.sd_bus_message_read(m, "s", &iface) <= 0) return 0;
    const before = .{ info, on_battery, once };

    if (std.mem.eql(u8, from, ROOT)) {
        _ = dbus.eachEntry(m, {}, daemonEntry);
    } else if (found and std.mem.eql(u8, from, path)) {
        _ = dbus.eachEntry(m, &info, infoEntry);
    } else return 0;

    check();
    if (!std.meta.eql(before, .{ info, on_battery, once })) changed();
    return 0;
}

/// UPower stopped or started again.
fn onOwner(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    var name: [*:0]const u8 = "";
    var old: [*:0]const u8 = "";
    var new: [*:0]const u8 = "";
    if (dbus.sd_bus_message_read(m, "sss", &name, &old, &new) <= 0) return 0;
    if (new[0] != 0) {
        discover();
    } else {
        search +%= 1;
        found = false;
    }
    changed();
    return 0;
}

// ---- the limit ----

/// What "charge to 100% once" comes to, and whether it's time to limit again.
fn follow(was: Once, limited: bool, unplugged: bool, full: bool) struct { Once, bool } {
    if (was == .off or limited) return .{ .off, false };
    if (full or (was == .plugged and unplugged)) return .{ was, true };
    return .{ if (unplugged) was else .plugged, false };
}

fn check() void {
    // Until it's answered, what UPower says is from before.
    if (!found or sending > 0) return;
    // 4 is full. It can also say so while it holds at the limit, well below.
    const full = info.percent >= 100 or (info.state == 4 and info.percent >= 95);
    const next, const limit = follow(once, info.limited, on_battery, full);
    remember(next);
    if (limit) send(true);
}

fn remember(next: Once) void {
    if (next == once) return;
    once = next;
    state.set("charge-once", @tagName(next));
}

/// Stops charging at the limit, or not. Forgets a "once".
pub fn setLimit(on: bool) void {
    remember(.off);
    send(on);
    changed();
}

/// Charges to the top this time, and limits again by itself.
pub fn chargeOnce() void {
    remember(if (on_battery) .waiting else .plugged);
    send(false);
    changed();
}

fn send(on: bool) void {
    const b = dbus.system orelse return;
    if (!found) return;
    failed = false;
    const data: ?*anyopaque = @ptrFromInt(@as(usize, if (on) 2 else 1));
    if (dbus.sd_bus_call_method_async(b, null, NAME, path.ptr, DEVICE, "EnableChargeThreshold", sent, data, "b", @as(c_int, @intFromBool(on))) >= 0) sending += 1;
}

fn sent(m: *dbus.Message, data: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    sending -|= 1;
    const on = @intFromPtr(data) == 2;
    if (dbus.sd_bus_message_is_method_error(m, null) > 0) {
        // No `check` here: it would ask again at once, forever. The next change does.
        failed = true;
        if (!on) remember(.off);
    } else {
        info.limited = on;
        check();
    }
    changed();
    return 1;
}

// ---- the last day ----

const DAY = 24 * 60 * 60;
/// One for each half hour of the last day.
pub const BARS = 48;
const Sample = struct { at: u32, percent: f32, charging: bool };
var samples: [600]Sample = undefined;
var taken: usize = 0;
var fetching = false;

pub fn fetchHistory() void {
    const b = dbus.system orelse return;
    if (!found or fetching) return;
    fetching = dbus.sd_bus_call_method_async(b, null, NAME, path.ptr, DEVICE, "GetHistory", gotHistory, null, "suu", @as([*:0]const u8, "charge"), @as(u32, DAY), @as(u32, samples.len)) >= 0;
}

fn gotHistory(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    fetching = false;
    if (dbus.sd_bus_message_is_method_error(m, null) > 0 or dbus.sd_bus_message_enter_container(m, 'a', "(udu)") <= 0) return 1;
    taken = 0;
    var at: u32 = 0;
    var percent: f64 = 0;
    var doing: u32 = 0;
    while (taken < samples.len and dbus.sd_bus_message_read(m, "(udu)", &at, &percent, &doing) > 0) {
        // UPower writes zeros when it doesn't know, such as after waking.
        if (!(percent > 0 and percent <= 100)) continue;
        samples[taken] = .{ .at = at, .percent = @floatCast(percent), .charging = doing == 1 };
        taken += 1;
    }
    changed();
    return 1;
}

pub const Bar = struct { percent: ?f32 = null, charging: bool = false };

/// The last day, oldest first. The newest bar is what the battery says now.
pub fn day(percent: u8, charging: bool) [BARS]Bar {
    return bars(samples[0..taken], c.time(null), percent, charging);
}

fn bars(list: []const Sample, now: i64, percent: u8, charging: bool) [BARS]Bar {
    var out: [BARS]Bar = @splat(.{});
    var sum: [BARS]f32 = @splat(0);
    var n: [BARS]f32 = @splat(0);
    for (list) |s| {
        const age = @max(now - s.at, 0);
        if (age >= DAY) continue;
        const i = BARS - 1 - @as(usize, @intCast(@divFloor(age, DAY / BARS)));
        sum[i] += s.percent;
        n[i] += 1;
        out[i].charging = out[i].charging or s.charging;
    }
    for (&out, sum, n) |*bar, total, many| if (many > 0) {
        bar.percent = total / many;
    };
    out[BARS - 1] = .{ .percent = @floatFromInt(percent), .charging = charging };

    // Nothing is written down while it sleeps: draw a line across the gap.
    var last: ?usize = null;
    for (0..BARS) |i| {
        const here = out[i].percent orelse continue;
        if (last) |from| {
            const there = out[from].percent.?;
            const rose = here > there + 1;
            for (from + 1..i) |k| {
                const part = @as(f32, @floatFromInt(k - from)) / @as(f32, @floatFromInt(i - from));
                out[k] = .{ .percent = there + (here - there) * part, .charging = rose };
            }
            if (rose and i != BARS - 1) out[i].charging = true;
        }
        last = i;
    }
    return out;
}

test "the last day: half hours, gaps filled, the newest is now" {
    const now = 1_000_000;
    const half = DAY / BARS;
    const out = bars(&.{
        .{ .at = now - 10, .percent = 90, .charging = false }, // the newest half hour: replaced
        .{ .at = now - 4 * half - 10, .percent = 40, .charging = false },
        .{ .at = now - 4 * half - 20, .percent = 42, .charging = false },
        .{ .at = now - 8 * half - 10, .percent = 49, .charging = false },
        .{ .at = now - DAY - 10, .percent = 5, .charging = false }, // too old
    }, now, 61, true);

    try std.testing.expectEqual(null, out[0].percent);
    try std.testing.expectEqual(49, out[BARS - 9].percent.?);
    try std.testing.expectEqual(45, out[BARS - 7].percent.?); // halfway to 41
    try std.testing.expectEqual(41, out[BARS - 5].percent.?);
    try std.testing.expect(!out[BARS - 7].charging);
    // It rose from 41 to 61 while nothing was written.
    try std.testing.expectEqual(51, out[BARS - 3].percent.?);
    try std.testing.expect(out[BARS - 3].charging);
    try std.testing.expectEqual(61, out[BARS - 1].percent.?);
}

test "charge to 100% once goes back to the limit by itself" {
    const t = std.testing;
    // Asked on battery: waits for the charger, then ends when it's pulled.
    try t.expectEqual(.{ Once.waiting, false }, follow(.waiting, false, true, false));
    try t.expectEqual(.{ Once.plugged, false }, follow(.waiting, false, false, false));
    try t.expectEqual(.{ Once.plugged, true }, follow(.plugged, false, true, false));
    // Full ends it too.
    try t.expectEqual(.{ Once.plugged, true }, follow(.plugged, false, false, true));
    // Limited again, by us or by anyone: done.
    try t.expectEqual(.{ Once.off, false }, follow(.plugged, true, false, false));
    try t.expectEqual(.{ Once.off, false }, follow(.off, false, true, true));
}
