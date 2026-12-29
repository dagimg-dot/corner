//! The whole machine: every core, the memory, the network, the disk, the fans
//! and the power.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Rect = surface.Rect;
const Color = @import("draw").canvas.Color;
const theme = @import("draw").theme;
const Spring = @import("draw").spring.Spring;
const activity = @import("services").activity;
const machine = @import("services").machine;
const panels = @import("../panels.zig");

const WIDTH: f32 = 304;
const GAP: f32 = 8;
/// Inside a box, on every side.
const PAD: f32 = 12;
const LINE: f32 = 16;
const HALF: f32 = (WIDTH - GAP) / 2;
/// How wide the words and the charts are in half a box.
const INNER: f32 = HALF - 2 * PAD;

const CORES: f32 = 64;
/// The names of the two kinds of cores.
const KINDS: f32 = 4 + LINE;
const PROCESSOR: f32 = PAD + LINE + PAD + CORES + PAD;
const CHART: f32 = 64;
const MIDDLE: f32 = PAD + LINE + PAD + CHART + 2 * (PAD + LINE) + PAD;
const FACTS: f32 = PAD + LINE + 8 + LINE + PAD;
const MOST = PROCESSOR + KINDS + GAP + MIDDLE + GAP + FACTS;

pub const panel: panels.Panel = .{ .w = WIDTH, .most = MOST, .height = height, .paint = paint, .step = step, .opened = opened, .closed = activity.close };

/// Everything grows from nothing when the panel opens, and then follows.
var cores: [activity.MOST_CORES]Spring = @splat(settling);
var memory: Spring = settling;
/// 1 when a second has just been added to the network, 0 once it has moved into its place.
var slide: Spring = settling;
/// Bytes a second for each point of height, as a power of two, so it glides from KB to MB.
var zoom: Spring = settling;

/// Like `amount`, but it stops once what is left is too small to see: these move every second.
const settling: Spring = .{ .x = 0, .target = 0, .pull = 289, .brake = 34, .near = 0.01 };

fn opened(_: panels.Kind) void {
    activity.open(arrived);
    for (&cores) |*s| s.jump(0);
    memory.jump(0);
    slide.jump(0);
    zoom.jump(scaleOf(&activity.network));
}

fn arrived() void {
    for (activity.cores, cores[0..activity.cores.len]) |core, *s| s.target = core.busy;
    slide.jump(1);
    slide.target = 0;
    zoom.target = scaleOf(&activity.network);
    panels.draw();
}

fn step(dt: f32) bool {
    var moving = false;
    for (cores[0..activity.cores.len]) |*s| moving = s.step(dt) or moving;
    for ([_]*Spring{ &memory, &slide, &zoom }) |s| moving = s.step(dt) or moving;
    return moving;
}

fn height() f32 {
    memory.target = used();
    return MOST - if (firstStrong() == 0) KINDS else 0;
}

fn used() f32 {
    const l = machine.load;
    return if (l.total_kb == 0) 0 else @as(f32, @floatFromInt(l.memory_kb)) / @as(f32, @floatFromInt(l.total_kb));
}

/// Where the performance cores begin; 0 when all cores are the same.
fn firstStrong() usize {
    for (activity.cores, 0..) |core, i| if (core.strength == 1) return i;
    return 0;
}

fn paint(p: Pen) void {
    var y: f32 = 0;
    y += paintProcessor(p) + GAP;
    paintMemory(p.at(0, y));
    paintNetwork(p.at(HALF + GAP, y));
    y += MIDDLE + GAP;
    paintFacts(p.at(0, y));
}

fn box(p: Pen, w: f32, h: f32) void {
    p.box(.{ .x = 0, .y = 0, .w = w, .h = h }, 5, theme.now().raised);
}

/// Its name at the start of a line `w` wide and its value at the end.
fn line(p: Pen, w: f32, y: f32, name: []const u8, value: []const u8, col: Color) void {
    _ = p.write(.text, 13, PAD, y + LINE / 2, name, theme.now().muted);
    p.writeEnd(.text, 13, PAD + w, y + LINE / 2, value, col);
}

fn title(p: Pen, w: f32, name: []const u8, value: []const u8) void {
    _ = p.write(.semibold, 13, PAD, PAD + LINE / 2, name, theme.now().on);
    p.writeEnd(.text, 13, PAD + w, PAD + LINE / 2, value, theme.now().on);
}

/// What is still empty in a chart. Mixed here: a solid colour is far quicker to
/// draw than one that lets the box shine through.
fn empty() Color {
    return theme.now().raised.mix(theme.now().on, 0.12);
}

/// Returns how high it is.
fn paintProcessor(p: Pen) f32 {
    const t = theme.now();
    const strong = firstStrong();
    const h = PROCESSOR + if (strong > 0) KINDS else 0;
    const w = WIDTH - 2 * PAD;
    var buf: [8]u8 = undefined;
    box(p, WIDTH, h);
    title(p, w, "Processor", if (activity.known) std.fmt.bufPrint(&buf, "{d:.0}%", .{activity.busy * 100}) catch "" else "");

    const n: f32 = @floatFromInt(@max(activity.cores.len, 1));
    const gap: f32 = if (n <= 8) 8 else if (n <= 16) 4 else 1;
    const each = (w + gap) / n;
    const bottom = PAD + LINE + PAD + CORES;
    for (activity.cores, cores[0..activity.cores.len], 0..) |core, s, i| {
        const x = PAD + @as(f32, @floatFromInt(i)) * each;
        // As tall as the core is strong.
        const tall = p.snap(CORES * core.strength);
        const r: Rect = .{ .x = x, .y = bottom - tall, .w = each - gap, .h = tall };
        const radius = @min(3, r.w / 4);
        p.box(r, radius, empty());

        const full = @max(tall * std.math.clamp(s.x, 0, 1), 2);
        const before = p.clip(.{ .x = r.x, .y = p.snap(bottom - full), .w = r.w, .h = full });
        p.box(r, radius, t.primary);
        p.unclip(before);
    }

    if (strong > 0) {
        const cy = bottom + 4 + LINE / 2;
        _ = p.write(.text, 12, PAD, cy, "Efficiency", t.muted);
        _ = p.write(.text, 12, PAD + @as(f32, @floatFromInt(strong)) * each, cy, "Performance", t.muted);
    }
    return h;
}

fn paintMemory(p: Pen) void {
    const t = theme.now();
    const l = machine.load;
    const left = l.total_kb -| l.memory_kb;
    const full = l.memory >= 90; // where the meter in the bar turns red too
    var buf: [16]u8 = undefined;
    box(p, HALF, MIDDLE);
    title(p, INNER, "Memory", size(l.memory_kb, &buf));

    // Two rows of eight squares, filled column by column.
    const gap = 4;
    const w = (INNER + gap) / 8;
    const h = (CHART + gap) / 2;
    for (0..16) |i| {
        const r: Rect = .{
            .x = PAD + @as(f32, @floatFromInt(i / 2)) * w,
            .y = PAD + LINE + PAD + @as(f32, @floatFromInt(i % 2)) * h,
            .w = w - gap,
            .h = h - gap,
        };
        p.box(r, 2, empty());

        const part = std.math.clamp(memory.x * 16 - @as(f32, @floatFromInt(i)), 0, 1);
        if (part == 0) continue;
        const before = p.clip(.{ .x = r.x, .y = r.y, .w = p.snap(r.w * part), .h = r.h });
        p.box(r, 2, if (full) t.red else t.secondary);
        p.unclip(before);
    }

    const y = PAD + LINE + PAD + CHART + PAD;
    line(p, INNER, y, "Available", size(left, &buf), if (full) t.red else t.on);
    line(p, INNER, y + LINE + PAD, "Swap", size(l.swap_kb, &buf), t.on);
}

/// Room for what came in, above what went out.
const IN: f32 = 38;
const OUT: f32 = 24;
/// Less than this never fills the chart, so a quiet network looks quiet.
const QUIET: f32 = 20_000;

fn scaleOf(network: []const activity.Flow) f32 {
    var most: f32 = QUIET / IN;
    for (network) |f| most = @max(most, f.in / IN, f.out / OUT);
    return @log2(most);
}

fn paintNetwork(p: Pen) void {
    const t = theme.now();
    box(p, HALF, MIDDLE);
    title(p, INNER, "Network", "");

    const each: f32 = 6;
    const top = PAD + LINE + PAD;
    const scale = @exp2(zoom.x);
    const before = p.clip(.{ .x = PAD, .y = top, .w = INNER, .h = CHART });
    for (activity.network, 0..) |f, i| {
        // The oldest has just left on the left.
        const x = PAD + (@as(f32, @floatFromInt(i)) - 1 + slide.x) * each;
        const in = std.math.clamp(f.in / scale, 2, IN);
        const out = std.math.clamp(f.out / scale, 2, OUT);
        p.box(.{ .x = x, .y = top + IN - in, .w = 4, .h = in }, 1, t.secondary);
        p.box(.{ .x = x, .y = top + CHART - OUT, .w = 4, .h = out }, 1, t.raised.mix(t.secondary, 0.4));
    }
    p.unclip(before);

    const now = activity.network[activity.HISTORY - 1];
    var buf: [16]u8 = undefined;
    const y = top + CHART + PAD;
    line(p, INNER, y, "Download", flow(now.in, &buf), t.on);
    line(p, INNER, y + LINE + PAD, "Upload", flow(now.out, &buf), t.on);
}

fn paintFacts(p: Pen) void {
    const t = theme.now();
    const right = p.at(HALF + GAP, 0);
    const second = PAD + LINE + 8;
    var buf: [16]u8 = undefined;
    box(p, WIDTH, FACTS);

    line(p, INNER, PAD, "Disk read", flow(activity.disk.in, &buf), t.on);
    line(p, INNER, second, "Disk write", flow(activity.disk.out, &buf), t.on);
    if (activity.fans) |v| line(right, INNER, PAD, "Fans", if (v == 0) "Off" else std.fmt.bufPrint(&buf, "{d:.0}%", .{v * 100}) catch "", t.on);
    if (activity.watts) |v| line(right, INNER, second, "Power", std.fmt.bufPrint(&buf, "{d:.0} W", .{v}) catch "", t.on);
}

/// Nothing until it has been measured.
fn flow(bytes: f32, buf: []u8) []const u8 {
    return if (activity.known) speed(bytes, buf) else "";
}

/// Never three digits, so it fits beside its name.
fn speed(bytes: f32, buf: []u8) []const u8 {
    const kb = bytes / 1000;
    return if (kb < 0.05)
        "0 KB/s"
    else if (kb < 9.95)
        std.fmt.bufPrint(buf, "{d:.1} KB/s", .{kb}) catch ""
    else if (kb < 99.5)
        std.fmt.bufPrint(buf, "{d:.0} KB/s", .{kb}) catch ""
    else if (kb < 9_950)
        std.fmt.bufPrint(buf, "{d:.1} MB/s", .{kb / 1000}) catch ""
    else if (kb < 99_500)
        std.fmt.bufPrint(buf, "{d:.0} MB/s", .{kb / 1000}) catch ""
    else
        std.fmt.bufPrint(buf, "{d:.1} GB/s", .{kb / 1_000_000}) catch "";
}

fn size(kb: u64, buf: []u8) []const u8 {
    return if (kb < 1000 * 1024)
        std.fmt.bufPrint(buf, "{d} MB", .{kb / 1024}) catch ""
    else
        std.fmt.bufPrint(buf, "{d:.1} GB", .{@as(f32, @floatFromInt(kb)) / 1024 / 1024}) catch "";
}

test "speeds stay short, also where the unit changes" {
    var buf: [16]u8 = undefined;
    for ([_]struct { f32, []const u8 }{
        .{ 0, "0 KB/s" },
        .{ 2_600, "2.6 KB/s" },
        .{ 9_960, "10 KB/s" },
        .{ 99_600, "0.1 MB/s" },
        .{ 9_960_000, "10 MB/s" },
        .{ 99_600_000, "0.1 GB/s" },
        .{ 3_400_000_000, "3.4 GB/s" },
    }) |case| try std.testing.expectEqualStrings(case[1], speed(case[0], &buf));
}

test "the busiest second fills the chart, and a quiet network doesn't" {
    try std.testing.expectApproxEqAbs(@log2(QUIET / IN), scaleOf(&.{.{ .in = 900 }}), 0.001);
    try std.testing.expectApproxEqAbs(OUT, 4_800_000 / @exp2(scaleOf(&.{ .{ .in = 900 }, .{ .out = 4_800_000 } })), 0.01);
}
