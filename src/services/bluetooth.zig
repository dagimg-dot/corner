//! Bluetooth: the paired devices and new ones nearby, through bluetoothctl. BlueZ
//! says on the system bus when to look again.
const std = @import("std");
const loop = @import("platform").loop;
const job = @import("platform").job;
const dbus = @import("platform").dbus;
const earbuds = @import("earbuds.zig");

const gpa = std.heap.c_allocator;
const script = @embedFile("bluetooth.sh");

pub const Kind = enum { headphones, phone, keyboard, mouse, computer, other };

pub const Device = struct {
    address: []const u8,
    paired: bool,
    connected: bool,
    /// Percent, as text; empty when it doesn't say.
    battery: []const u8,
    kind: Kind,
    /// Offers the control service of Nothing's earbuds and headphones.
    nothing: bool,
    name: []const u8,
};

pub var on = false;
/// Connected ones first, then the paired.
pub var devices: []Device = &.{};
/// The address of the one being connected or disconnected, and of the last that failed.
pub var busy: []const u8 = "";
pub var failed: []const u8 = "";
pub var searching = false;

/// Called when any of it is different.
pub var changed: *const fn () void = loop.nothing;

var arena: std.heap.ArenaAllocator = .init(gpa);
var address_buf: [32]u8 = undefined;

/// Something was asked again while the last answer was still on its way.
var again = false;
var asking = false;

/// Looks now, and again whenever something is switched, connected or removed.
/// Needs `dbus.start`.
pub fn start() void {
    refresh();
    const b = dbus.connectSystem() orelse return;
    for ([_][*:0]const u8{
        "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'",
        "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.ObjectManager',member='InterfacesAdded'",
        "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.ObjectManager',member='InterfacesRemoved'",
        "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.bluez'",
    }, [_]dbus.Handler{ onProperties, onObject, onObject, onOwner }) |rule, handler| {
        if (dbus.sd_bus_add_match(b, null, rule, handler, null) < 0) std.log.err("can't follow Bluetooth", .{});
    }
}

/// A search reports every device's signal strength all the time: only what
/// shows counts.
fn onProperties(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    var iface: [*:0]const u8 = "";
    if (dbus.sd_bus_message_read(m, "s", &iface) <= 0) return 0;
    var shows = false;
    if (dbus.eachEntry(m, &shows, seen) >= 0 and shows) refresh();
    return 0;
}

fn seen(shows: *bool, _: *dbus.Message, key: []const u8) bool {
    for ([_][]const u8{ "Powered", "Connected", "Paired" }) |name| if (std.mem.eql(u8, key, name)) {
        shows.* = true;
    };
    return false;
}

/// The adapter itself came or went, not a device nearby.
fn onObject(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    var path: [*:0]const u8 = "";
    if (dbus.sd_bus_message_read(m, "o", &path) > 0 and std.mem.indexOf(u8, std.mem.span(path), "/dev_") == null) refresh();
    return 0;
}

fn onOwner(_: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    refresh();
    return 0;
}

/// Whether any device is.
pub fn connected() bool {
    return devices.len > 0 and devices[0].connected;
}

pub fn refresh() void {
    again = asking;
    if (asking) return;
    asking = true;
    // bluetoothctl waits forever for a service that isn't there.
    _ = job.run(&.{ "timeout", "10", "sh", "-c", script }, "", gotDevices, 0);
}

fn gotDevices(_: usize, ok: bool, out: []const u8) void {
    asking = false;
    defer if (again) refresh();
    if (!ok) {
        on = false;
        return changed();
    }
    var next: std.heap.ArenaAllocator = .init(gpa);
    const list = parse(next.allocator(), out) catch return next.deinit();
    arena.deinit();
    arena = next;
    devices = list;
    on = std.mem.startsWith(u8, out, "on");
    // Something changed while this was asked: a list that still says connected
    // would dial buds that were just disconnected. A newer one is on its way.
    if (!again) followEarbuds();
    changed();
}

/// The first connected ones whose controls can be shown, unless they're on
/// their way out.
fn followEarbuds() void {
    earbuds.follow(for (devices) |d| {
        if (d.connected and d.nothing and !std.mem.eql(u8, d.address, busy)) break d.address;
    } else null);
}

fn parse(a: std.mem.Allocator, out: []const u8) ![]Device {
    var list: std.ArrayList(Device) = .empty;
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    _ = lines.next(); // on or off
    while (lines.next()) |line| {
        var f: [7][]const u8 = @splat("");
        var it = std.mem.splitScalar(u8, try a.dupe(u8, line), '\t');
        for (&f) |*x| x.* = it.next() orelse break;

        // Without a name there's only its address: nothing anyone can choose by.
        if (f[6].len == 0 or isAddress(f[6])) continue;
        try list.append(a, .{
            .address = f[0],
            .paired = std.mem.eql(u8, f[1], "yes"),
            .connected = std.mem.eql(u8, f[2], "yes"),
            .battery = f[3],
            .kind = kindOf(f[4]),
            .nothing = std.mem.eql(u8, f[5], "yes"),
            .name = f[6],
        });
    }
    std.mem.sort(Device, list.items, {}, before);
    return list.items;
}

fn before(_: void, a: Device, b: Device) bool {
    if (a.connected != b.connected) return a.connected;
    if (a.paired != b.paired) return a.paired;
    return std.ascii.lessThanIgnoreCase(a.name, b.name);
}

/// "AA-BB-CC-DD-EE-FF", what bluetoothctl calls a device without a name.
fn isAddress(s: []const u8) bool {
    if (s.len != 17) return false;
    for (s, 0..) |ch, i| {
        if (i % 3 == 2) {
            if (ch != '-' and ch != ':') return false;
        } else if (!std.ascii.isHex(ch)) return false;
    }
    return true;
}

fn kindOf(icon: []const u8) Kind {
    const words = [_]struct { []const u8, Kind }{
        .{ "audio", .headphones }, .{ "phone", .phone }, .{ "keyboard", .keyboard }, .{ "mouse", .mouse }, .{ "computer", .computer },
    };
    for (words) |w| if (std.mem.indexOf(u8, icon, w[0]) != null) return w[1];
    return .other;
}

/// Connects a device, pairing it first when it's new, or disconnects it.
pub fn toggle(d: Device) void {
    if (busy.len > 0) return;
    busy = std.fmt.bufPrint(&address_buf, "{s}", .{d.address}) catch return;
    failed = "";
    // Let go of the earbuds before they're disconnected.
    followEarbuds();

    if (d.connected or d.paired) {
        _ = job.run(&.{ "bluetoothctl", "--timeout", "25", if (d.connected) "disconnect" else "connect", busy }, "", toggled, 0);
    } else _ = job.run(&.{ "sh", "-c", "bluetoothctl --timeout 25 pair \"$1\" && bluetoothctl trust \"$1\" && bluetoothctl --timeout 25 connect \"$1\"", "sh", busy }, "", toggled, 0);
    changed();
}

fn toggled(_: usize, ok: bool, out: []const u8) void {
    if (!ok or std.mem.indexOf(u8, out, "Failed") != null) failed = busy;
    busy = "";
    refresh();
}

pub fn search() void {
    if (searching) return;
    searching = true;
    _ = job.run(&.{ "bluetoothctl", "--timeout", "15", "scan", "on" }, "", searched, 0);
    changed();
}

fn searched(_: usize, _: bool, _: []const u8) void {
    searching = false;
    refresh();
}

pub fn turn(to: bool) void {
    on = to;
    changed();
    _ = job.run(&.{ "bluetoothctl", "power", if (to) "on" else "off" }, "", done, 0);
}

fn done(_: usize, _: bool, _: []const u8) void {
    refresh();
}

test "devices: no nameless ones, the connected first" {
    var a: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer a.deinit();
    const list = try parse(a.allocator(), "on\n" ++
        "AA:AA:AA:AA:AA:AA\tno\tno\t\tphone\t\tNew phone\n" ++
        "BB:BB:BB:BB:BB:BB\tno\tno\t\t\t\tBB-BB-BB-BB-BB-BB\n" ++
        "CC:CC:CC:CC:CC:CC\tyes\tno\t\tinput-mouse\t\tMouse\n" ++
        "DD:DD:DD:DD:DD:DD\tyes\tyes\t80\taudio-headset\tyes\tBuds\n");
    try std.testing.expectEqual(3, list.len);
    try std.testing.expectEqualStrings("Buds", list[0].name);
    try std.testing.expectEqualStrings("80", list[0].battery);
    try std.testing.expect(list[0].nothing and !list[1].nothing);
    try std.testing.expectEqual(.headphones, list[0].kind);
    try std.testing.expectEqualStrings("Mouse", list[1].name);
    try std.testing.expectEqual(.phone, list[2].kind);
}
