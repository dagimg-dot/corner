//! Where sound plays, which microphone listens and how loud each app is,
//! through pactl. The main volume is in volume.zig.
const std = @import("std");
const c = @import("platform").c;
const loop = @import("platform").loop;
const job = @import("platform").job;

const gpa = std.heap.c_allocator;
const script = @embedFile("sound.sh");

pub const Device = struct { id: []const u8, name: []const u8, used: bool };
pub const App = struct { id: u32, name: []const u8, volume: f32 };

pub const State = struct {
    outputs: []Device = &.{},
    inputs: []Device = &.{},
    apps: []App = &.{},
};

pub var state: State = .{};
/// Called when it's different.
pub var changed: *const fn () void = loop.nothing;

var arena: std.heap.ArenaAllocator = .init(gpa);
var moved_at: i64 = 0;

pub fn refresh() void {
    // An older answer would pull a slider back while it's being moved.
    if (c.monoMs() - moved_at < 1500) return;
    _ = job.run(&.{ "sh", "-c", script }, "", gotState, 0);
}

fn gotState(_: usize, ok: bool, out: []const u8) void {
    if (!ok or c.monoMs() - moved_at < 1500) return;
    var next: std.heap.ArenaAllocator = .init(gpa);
    const parsed = parse(next.allocator(), out) catch |err| {
        std.log.warn("pactl's answer: {t}", .{err});
        return next.deinit();
    };
    arena.deinit();
    arena = next;
    state = parsed;
    changed();
}

fn parse(a: std.mem.Allocator, out: []const u8) !State {
    const Sink = struct { name: []const u8, description: []const u8 = "" };
    const Stream = struct { index: u32, volume: std.json.Value = .null, properties: std.json.Value = .null };
    const All = struct { output: []const u8, input: []const u8, sinks: []const Sink, sources: []const Sink, apps: []const Stream };
    const all = try std.json.parseFromSliceLeaky(All, a, out, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });

    var outputs: std.ArrayList(Device) = .empty;
    var inputs: std.ArrayList(Device) = .empty;
    var apps: std.ArrayList(App) = .empty;
    for (all.sinks) |s| try outputs.append(a, .{ .id = s.name, .name = try short(a, s.description), .used = std.mem.eql(u8, s.name, all.output) });
    for (all.sources) |s| {
        if (std.mem.endsWith(u8, s.name, ".monitor")) continue; // what an output plays, not a microphone
        try inputs.append(a, .{ .id = s.name, .name = try short(a, s.description), .used = std.mem.eql(u8, s.name, all.input) });
    }
    for (all.apps) |s| {
        if (s.properties != .object) continue;
        const name = s.properties.object.get("application.name") orelse continue;
        if (name == .string) try apps.append(a, .{ .id = s.index, .name = name.string, .volume = percent(s.volume) });
    }
    return .{ .outputs = outputs.items, .inputs = inputs.items, .apps = apps.items };
}

/// The first channel's "value_percent": "40%".
fn percent(volume: std.json.Value) f32 {
    if (volume != .object or volume.object.count() == 0) return 0;
    const channel = volume.object.values()[0];
    if (channel != .object) return 0;
    const text = channel.object.get("value_percent") orelse return 0;
    if (text != .string) return 0;
    const n = std.fmt.parseInt(u32, std.mem.trim(u8, text.string, "% "), 10) catch return 0;
    return @min(@as(f32, @floatFromInt(n)) / 100, 1);
}

/// "Built-in Audio Speakers" is "Speakers", "MacBook Pro J293 Speakers" is "MacBook Speakers".
fn short(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const pro = "MacBook Pro ";
    if (std.mem.startsWith(u8, name, "Built-in Audio ")) return name["Built-in Audio ".len..];
    if (!std.mem.startsWith(u8, name, pro)) return name;
    const model = std.mem.indexOfScalarPos(u8, name, pro.len, ' ') orelse return name;
    return std.fmt.allocPrint(a, "MacBook{s}", .{name[model..]});
}

pub fn useOutput(d: Device) void {
    _ = job.run(&.{ "pactl", "set-default-sink", d.id }, "", done, 0);
}

pub fn useInput(d: Device) void {
    _ = job.run(&.{ "pactl", "set-default-source", d.id }, "", done, 0);
}

fn done(_: usize, _: bool, _: []const u8) void {
    refresh();
}

var sending: job.Latest = .{ .start = sendVolume };

pub fn setApp(app: *App, to: f32) void {
    app.volume = to;
    moved_at = c.monoMs();
    sending.send(app.id, @intFromFloat(@round(to * 100)));
    changed();
}

fn sendVolume(id: usize, value: u8, after: job.Done, back: usize) void {
    var id_buf: [12]u8 = undefined;
    var buf: [8]u8 = undefined;
    const which = std.fmt.bufPrint(&id_buf, "{d}", .{id}) catch return;
    const to = std.fmt.bufPrint(&buf, "{d}%", .{value}) catch return;
    _ = job.run(&.{ "pactl", "set-sink-input-volume", which, to }, "", after, back);
}

test "outputs, microphones without monitors, and apps with a name" {
    var a: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer a.deinit();
    const s = try parse(a.allocator(),
        \\{"output":"spk","input":"mic","sinks":[{"name":"spk","description":"MacBook Pro J293 Speakers","mute":false},{"name":"bt","description":"Buds"}],
        \\"sources":[{"name":"spk.monitor","description":"Monitor"},{"name":"mic","description":"Built-in Audio Microphone"}],
        \\"apps":[{"index":7,"volume":{"front-left":{"value_percent":"40%"}},"properties":{"application.name":"Brave"}},{"index":8,"properties":{}}]}
    );
    try std.testing.expectEqualStrings("MacBook Speakers", s.outputs[0].name);
    try std.testing.expect(s.outputs[0].used and !s.outputs[1].used);
    try std.testing.expectEqual(1, s.inputs.len);
    try std.testing.expectEqualStrings("Microphone", s.inputs[0].name);
    try std.testing.expectEqual(1, s.apps.len);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), s.apps[0].volume, 0.001);
}
