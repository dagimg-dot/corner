//! Where sound plays, which microphone listens and how loud each app is,
//! through pactl and pw-metadata. The main volume is in volume.zig.
const std = @import("std");
const c = @import("platform").c;
const loop = @import("platform").loop;
const job = @import("platform").job;
const utf8 = @import("platform").utf8;

const gpa = std.heap.c_allocator;
const script = @embedFile("sound.sh");

/// `serial` is PipeWire's number for it, which `App.pinned` refers to.
pub const Device = struct {
    id: []const u8,
    name: []const u8,
    used: bool,
    serial: u32 = 0,
    volume: f32 = 0,
    muted: bool = false,
    /// Headphones, earbuds or a headset.
    worn: bool = false,
};

/// One stream that plays.
pub const App = struct {
    /// What pactl calls the stream, and what pw-metadata calls it.
    id: u32,
    node: u32 = 0,
    name: []const u8,
    /// What it plays, when it says.
    title: []const u8 = "",
    /// Names its icon may go by.
    icons: [3][]const u8 = .{ "", "", "" },
    /// 1 is 100%; an app can be boosted beyond that.
    volume: f32 = 0,
    muted: bool = false,
    /// The output it was given; null when it follows the main one.
    pinned: ?u32 = null,
};

pub const State = struct {
    outputs: []Device = &.{},
    inputs: []Device = &.{},
    apps: []App = &.{},
    /// Names of the apps that use a microphone right now.
    listening: []const []const u8 = &.{},
};

pub var state: State = .{};
/// Called when it's different.
pub var changed: *const fn () void = loop.nothing;

var arena: std.heap.ArenaAllocator = .init(gpa);
var moved_at: i64 = 0;
/// Counts what was done here: an answer asked for before that is out of date.
var done_count: usize = 0;

pub fn refresh() void {
    // An older answer would pull a slider back while it's being moved.
    if (c.monoMs() - moved_at < 1500) return;
    _ = job.run(&.{ "sh", "-c", script }, "", gotState, done_count);
}

fn gotState(asked: usize, ok: bool, out: []const u8) void {
    if (!ok or asked != done_count or c.monoMs() - moved_at < 1500) return;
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

const Dev = struct { index: u32 = 0, name: []const u8, description: []const u8 = "", mute: bool = false, volume: std.json.Value = .null, properties: std.json.Value = .null };
const Stream = struct { index: u32, source: u32 = 0, mute: bool = false, corked: bool = false, volume: std.json.Value = .null, properties: std.json.Value = .null };

fn parse(a: std.mem.Allocator, out: []const u8) !State {
    const All = struct { sinks: []const Dev = &.{}, sources: []const Dev = &.{}, sink_inputs: []const Stream = &.{}, source_outputs: []const Stream = &.{} };
    const end = std.mem.indexOfScalar(u8, out, '\n') orelse return error.NoSettings;
    const all = try std.json.parseFromSliceLeaky(All, a, out[0..end], .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
    const settings = out[end + 1 ..];

    var outputs: std.ArrayList(Device) = .empty;
    var inputs: std.ArrayList(Device) = .empty;
    var apps: std.ArrayList(App) = .empty;
    var listening: std.ArrayList([]const u8) = .empty;

    const output = try mainDevice(a, settings, "default.audio.sink");
    const input = try mainDevice(a, settings, "default.audio.source");
    for (all.sinks) |s| try outputs.append(a, try device(a, s, output));
    for (all.sources) |s| {
        if (isMonitor(s.name)) continue; // what an output plays, not a microphone
        try inputs.append(a, try device(a, s, input));
    }

    for (all.sink_inputs) |s| {
        const name = try property(a, s, "application.name");
        if (name.len == 0) continue;
        const node = std.fmt.parseInt(u32, try property(a, s, "object.id"), 10) catch 0;
        // Where it's pinned counts, not where it's linked: a paused one may not be.
        const to = pinnedTo(settings, node);
        const there = for (all.sinks) |d| {
            if (d.index == to) break true;
        } else false;
        try apps.append(a, .{
            .id = s.index,
            .node = node,
            .name = name,
            .title = title(try property(a, s, "media.name"), name),
            .icons = .{ iconName(try property(a, s, "application.icon_name")), iconName(try property(a, s, "application.process.binary")), iconName(name) },
            .volume = percent(s.volume),
            .muted = s.mute,
            .pinned = if (there) to else null,
        });
    }

    // Recording what an output plays isn't listening, and neither is a paused stream.
    next: for (all.source_outputs) |s| {
        const name = try property(a, s, "application.name");
        if (name.len == 0 or s.corked) continue;
        for (all.sources) |from| {
            if (from.index == s.source and !isMonitor(from.name)) break;
        } else continue;
        for (listening.items) |n| if (std.mem.eql(u8, n, name)) continue :next;
        try listening.append(a, name);
    }

    return .{ .outputs = outputs.items, .inputs = inputs.items, .apps = apps.items, .listening = listening.items };
}

fn isMonitor(source: []const u8) bool {
    return std.mem.endsWith(u8, source, ".monitor");
}

fn device(a: std.mem.Allocator, d: Dev, main: []const u8) !Device {
    return .{
        .id = d.name,
        .name = try short(a, try clean(a, d.description)),
        .used = std.mem.eql(u8, d.name, main),
        .serial = d.index,
        .volume = percent(d.volume),
        .muted = d.mute,
        .worn = std.mem.indexOf(u8, d.description, "Head") != null or std.mem.indexOf(u8, try property(a, d, "device.icon_name"), "head") != null,
    };
}

/// A stream's property as one line of a sensible length, "" without one.
fn property(a: std.mem.Allocator, s: anytype, key: []const u8) ![]const u8 {
    if (s.properties != .object) return "";
    const value = s.properties.object.get(key) orelse return "";
    return if (value == .string) clean(a, value.string) else "";
}

fn clean(a: std.mem.Allocator, words: []const u8) ![]const u8 {
    const out = try a.dupe(u8, words[0..utf8.whole(words, 160)]);
    for (out) |*byte| if (std.ascii.isControl(byte.*)) {
        byte.* = ' ';
    };
    return out;
}

/// What a stream says it plays; "" when that's only a stock phrase.
fn title(media: []const u8, app: []const u8) []const u8 {
    for ([_][]const u8{ app, "Playback", "Playback Stream", "AudioStream", "Audio Stream" }) |stock| {
        if (std.ascii.eqlIgnoreCase(media, stock)) return "";
    }
    return media;
}

/// An app may only name its icon, not point at a file or a web address.
fn iconName(name: []const u8) []const u8 {
    return if (std.mem.indexOfScalar(u8, name, '/') == null) name else "";
}

/// The first channel's "value_percent": "40%".
fn percent(volume: std.json.Value) f32 {
    if (volume != .object or volume.object.count() == 0) return 0;
    const channel = volume.object.values()[0];
    if (channel != .object) return 0;
    const text = channel.object.get("value_percent") orelse return 0;
    if (text != .string) return 0;
    const n = std.fmt.parseInt(u32, std.mem.trim(u8, text.string, "% "), 10) catch return 0;
    return @as(f32, @floatFromInt(@min(n, 999))) / 100;
}

/// A line of pw-metadata is "update: id:62 key:'target.object' value:'52' type:'Spa:Id'".
/// Returns the value of `key` for `id`.
fn setting(settings: []const u8, id: u32, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, settings, '\n');
    while (lines.next()) |line| {
        var buf: [96]u8 = undefined;
        const head = std.fmt.bufPrint(&buf, "update: id:{d} key:'{s}' value:'", .{ id, key }) catch return null;
        if (!std.mem.startsWith(u8, line, head)) continue;
        const end = std.mem.lastIndexOf(u8, line, "' type:") orelse continue;
        if (end >= head.len) return line[head.len..end];
    }
    return null;
}

/// The name in `{"name":"..."}`.
fn mainDevice(a: std.mem.Allocator, settings: []const u8, key: []const u8) ![]const u8 {
    const value = setting(settings, 0, key) orelse return "";
    const named = std.json.parseFromSliceLeaky(struct { name: []const u8 = "" }, a, value, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return "";
    return named.name;
}

/// The output a stream is pinned to; -1 and nothing both mean it follows.
fn pinnedTo(settings: []const u8, node: u32) ?u32 {
    return std.fmt.parseInt(u32, setting(settings, node, "target.object") orelse return null, 10) catch null;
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
    done_count += 1;
    _ = job.run(&.{ "pactl", "set-default-sink", d.id }, "", done, 0);
}

pub fn useInput(d: Device) void {
    done_count += 1;
    _ = job.run(&.{ "pactl", "set-default-source", d.id }, "", done, 0);
}

fn done(_: usize, _: bool, _: []const u8) void {
    refresh();
}

/// Pins the app to an output, or with null lets it follow the main one.
/// WirePlumber remembers that for the app's next time. Not pactl's
/// move-sink-input: moving to the output that is the main one only unpins.
pub fn play(app: *App, on: ?Device) void {
    if (app.node == 0) return;
    done_count += 1;
    var node_buf: [12]u8 = undefined;
    var serial_buf: [12]u8 = undefined;
    const node = std.fmt.bufPrint(&node_buf, "{d}", .{app.node}) catch return;
    const to = if (on) |d| std.fmt.bufPrint(&serial_buf, "{d}", .{d.serial}) catch return else "-1";
    job.launch(&.{ "pw-metadata", "-n", "default", "--", node, "target.object", to, "Spa:Id" });

    // Shown at once; the next refresh says what really happened.
    app.pinned = if (on) |d| d.serial else null;
    changed();
}

pub fn muteApp(app: *App) void {
    done_count += 1;
    app.muted = !app.muted;
    sendAppMute(app);
    changed();
}

fn sendAppMute(app: *const App) void {
    var buf: [12]u8 = undefined;
    const which = std.fmt.bufPrint(&buf, "{d}", .{app.id}) catch return;
    _ = job.run(&.{ "pactl", "set-sink-input-mute", which, if (app.muted) "1" else "0" }, "", done, 0);
}

/// The microphone in use.
pub fn mic() ?*Device {
    for (state.inputs) |*d| if (d.used) return d;
    return null;
}

pub fn muteMic() void {
    const d = mic() orelse return;
    done_count += 1;
    d.muted = !d.muted;
    _ = job.run(&.{ "pactl", "set-source-mute", d.id, if (d.muted) "1" else "0" }, "", done, 0);
    changed();
}

var sending: job.Latest = .{ .start = sendVolume };
var sending_mic: job.Latest = .{ .start = sendMicVolume };

// Moving a slider unmutes, as the main volume does.
pub fn setApp(app: *App, to: f32) void {
    app.volume = to;
    moved_at = c.monoMs();
    if (app.muted and to > 0) {
        app.muted = false;
        sendAppMute(app);
    }
    sending.send(app.id, @intFromFloat(@round(to * 100)));
    changed();
}

pub fn setMic(to: f32) void {
    const d = mic() orelse return;
    moved_at = c.monoMs();
    if (d.muted and to > 0) muteMic();
    d.volume = to;
    sending_mic.send(0, @intFromFloat(@round(to * 100)));
    changed();
}

fn sendVolume(id: usize, value: u8, after: job.Done, back: usize) void {
    var id_buf: [12]u8 = undefined;
    var buf: [8]u8 = undefined;
    const which = std.fmt.bufPrint(&id_buf, "{d}", .{id}) catch return;
    const to = std.fmt.bufPrint(&buf, "{d}%", .{value}) catch return;
    _ = job.run(&.{ "pactl", "set-sink-input-volume", which, to }, "", after, back);
}

fn sendMicVolume(_: usize, value: u8, after: job.Done, back: usize) void {
    var buf: [8]u8 = undefined;
    const to = std.fmt.bufPrint(&buf, "{d}%", .{value}) catch return;
    const d = mic() orelse return after(back, false, "");
    _ = job.run(&.{ "pactl", "set-source-volume", d.id, to }, "", after, back);
}

test "devices, apps with their title and pin, and who listens" {
    var a: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer a.deinit();
    const s = try parse(a.allocator(),
        \\{"modules":[],"sinks":[{"index":1,"name":"spk","description":"MacBook Pro J293 Speakers","mute":false},{"index":2,"name":"bt","description":"Buds","properties":{"device.icon_name":"audio-headset-bluetooth"}}],"sources":[{"index":3,"name":"spk.monitor","description":"Monitor"},{"index":4,"name":"mic","description":"Built-in Audio Microphone","mute":true,"volume":{"mono":{"value_percent":"37%"}}}],"sink_inputs":[{"index":7,"sink":4294967295,"mute":true,"volume":{"front-left":{"value_percent":"150%"}},"properties":{"application.name":"Brave","media.name":"A\nsong","object.id":"60","application.icon_name":"/etc/passwd","application.process.binary":"brave"}},{"index":8,"sink":1,"properties":{"application.name":"Brave","media.name":"playback","object.id":"61"}},{"index":9,"properties":{}},{"index":10,"sink":1,"properties":"nonsense"}],"source_outputs":[{"index":20,"source":4,"properties":{"application.name":"Meet"}},{"index":21,"source":4,"properties":{"application.name":"Meet"}},{"index":22,"source":3,"properties":{"application.name":"Recorder"}},{"index":23,"source":4,"corked":true,"properties":{"application.name":"Paused"}},{"index":24,"source":4,"properties":{}}]}
        \\Found "default" metadata 41
        \\update: id:0 key:'default.configured.audio.sink' value:'{ "name": "bt" }' type:'Spa:String:JSON'
        \\update: id:0 key:'default.audio.sink' value:'{ "name": "spk" }' type:'Spa:String:JSON'
        \\update: id:0 key:'default.audio.source' value:'{"name":"mic"}' type:'Spa:String:JSON'
        \\update: id:60 key:'target.object' value:'2' type:'Spa:Id'
        \\update: id:61 key:'target.object' value:'-1' type:'Spa:Id'
        \\
    );
    try std.testing.expectEqualStrings("MacBook Speakers", s.outputs[0].name);
    try std.testing.expect(s.outputs[0].used and !s.outputs[1].used);
    try std.testing.expect(!s.outputs[0].worn and s.outputs[1].worn);
    try std.testing.expectEqual(1, s.inputs.len);
    try std.testing.expectEqualStrings("Microphone", s.inputs[0].name);
    try std.testing.expect(s.inputs[0].used and s.inputs[0].muted);
    try std.testing.expectApproxEqAbs(@as(f32, 0.37), s.inputs[0].volume, 0.001);

    try std.testing.expectEqual(2, s.apps.len);
    try std.testing.expectEqualStrings("A song", s.apps[0].title);
    try std.testing.expectEqualStrings("", s.apps[0].icons[0]);
    try std.testing.expectEqualStrings("brave", s.apps[0].icons[1]);
    try std.testing.expect(s.apps[0].muted);
    try std.testing.expectEqual(2, s.apps[0].pinned);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), s.apps[0].volume, 0.001);
    try std.testing.expectEqualStrings("", s.apps[1].title);
    try std.testing.expectEqual(null, s.apps[1].pinned);

    try std.testing.expectEqual(1, s.listening.len);
    try std.testing.expectEqualStrings("Meet", s.listening[0]);
    try std.testing.expectError(error.NoSettings, parse(a.allocator(), "{}"));
}
