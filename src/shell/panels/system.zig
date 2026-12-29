//! How busy the processor and the memory are, and which programs hold the most
//! of it.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const text = @import("draw").text;
const theme = @import("draw").theme;
const job = @import("platform").job;
const machine = @import("services").machine;
const rows = @import("ui").rows;
const panels = @import("../panels.zig");

const WIDTH: f32 = 292;
const GRAPH: f32 = 40;
const BLOCK: f32 = 24 + GRAPH + 16;
const TOP = 5;

pub const panel: panels.Panel = .{ .w = WIDTH, .most = HEIGHT, .height = height, .paint = paint, .opened = opened, .second = second };
const HEIGHT = 2 * BLOCK + rows.FACT + 8 + rows.HEADING + TOP * rows.FACT;

const Program = struct { name: [32]u8 = undefined, len: usize = 0, kb: u64 = 0 };
var top: [TOP]Program = @splat(.{});
var seconds: u8 = 0;

fn height() f32 {
    return HEIGHT;
}

fn opened(_: panels.Kind) void {
    seconds = 0;
    look();
}

fn second() void {
    seconds = (seconds + 1) % 3;
    if (seconds == 0) look();
}

fn look() void {
    _ = job.run(&.{ "ps", "-eo", "rss=,comm=" }, "", gotPrograms, 0);
}

fn gotPrograms(_: usize, ok: bool, out: []const u8) void {
    if (!ok) return;
    top = most(out);
    panels.draw();
}

/// The programs with the most memory. Those with the same name count as one.
fn most(out: []const u8) [TOP]Program {
    var names: std.StringHashMapUnmanaged(u64) = .empty;
    defer names.deinit(std.heap.c_allocator);
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trimStart(u8, line, " ");
        const space = std.mem.indexOfScalar(u8, trimmed, ' ') orelse continue;
        const kb = std.fmt.parseInt(u64, trimmed[0..space], 10) catch continue;
        const slot = names.getOrPutValue(std.heap.c_allocator, trimmed[space + 1 ..], 0) catch return top;
        slot.value_ptr.* += kb;
    }

    var best: [TOP]Program = @splat(.{});
    var it = names.iterator();
    while (it.next()) |e| {
        const i = for (best, 0..) |b, i| {
            if (e.value_ptr.* > b.kb) break i;
        } else continue;
        std.mem.copyBackwards(Program, best[i + 1 ..], best[i .. TOP - 1]);
        const len = @min(e.key_ptr.len, best[i].name.len);
        best[i].len = len;
        best[i].kb = e.value_ptr.*;
        @memcpy(best[i].name[0..len], e.key_ptr.*[0..len]);
    }
    return best;
}

fn paint(p: Pen) void {
    const load = machine.load;
    var buf: [48]u8 = undefined;
    graph(p, 0, "Processor", std.fmt.bufPrint(&buf, "{d}%", .{load.cpu}) catch "", &machine.history.cpu);
    graph(p, BLOCK, "Memory", std.fmt.bufPrint(&buf, "{d:.1} of {d:.1} GB", .{ gb(load.memory_kb), gb(load.total_kb) }) catch "", &machine.history.memory);

    // The rows start on the same line as the graphs.
    const q = p.at(-rows.PAD, 0);
    const w = WIDTH + 2 * rows.PAD;
    var y = rows.fact(q, 2 * BLOCK, w, "Swap", std.fmt.bufPrint(&buf, "{d:.1} GB", .{gb(load.swap_kb)}) catch "") + 8;
    y = rows.heading(q, y, "Most memory");
    for (&top) |*t| {
        if (t.kb == 0) break;
        y = rows.fact(q, y, w, t.name[0..t.len], if (t.kb < 1000 * 1024)
            std.fmt.bufPrint(&buf, "{d} MB", .{t.kb / 1024}) catch ""
        else
            std.fmt.bufPrint(&buf, "{d:.1} GB", .{gb(t.kb)}) catch "");
    }
}

fn gb(kb: u64) f32 {
    return @as(f32, @floatFromInt(kb)) / 1024 / 1024;
}

/// The last three minutes as bars, the newest on the right.
fn graph(p: Pen, y: f32, name: []const u8, value: []const u8, history: *const [machine.HISTORY]u8) void {
    const t = theme.now();
    _ = p.write(.semibold, 14, 0, y + 8, name, t.on);
    p.writeEnd(.text, 13, WIDTH, y + 8, value, t.muted);

    const gap = 1.5;
    const each = (WIDTH + gap) / @as(f32, machine.HISTORY);
    for (0..machine.HISTORY) |i| {
        const percent: f32 = @floatFromInt(history[(machine.history.at + i) % machine.HISTORY]);
        const h = @max(GRAPH * percent / 100, 1);
        p.box(.{ .x = @as(f32, @floatFromInt(i)) * each, .y = y + 24 + GRAPH - h, .w = each - gap, .h = h }, 1, if (percent >= 90) t.red else t.secondary);
    }
}

test "programs with one name add up, the biggest first" {
    const best = most("  100 zig\n 5000 brave\n 7000 brave\n  300 niri\n 9000 claude\n   10 a b\n    1 sh\n");
    try std.testing.expectEqualStrings("brave", best[0].name[0..best[0].len]);
    try std.testing.expectEqual(12000, best[0].kb);
    try std.testing.expectEqualStrings("claude", best[1].name[0..best[1].len]);
    try std.testing.expectEqualStrings("a b", best[4].name[0..best[4].len]);
}
