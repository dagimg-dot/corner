//! Sound details: where it plays, which microphone listens and how loud each
//! app is. Every row springs to its place and shows as far as the next one
//! leaves room, so what comes or goes does so by growing and shrinking.
const std = @import("std");
const Pen = @import("draw").surface.Pen;
const Rect = @import("draw").surface.Rect;
const text = @import("draw").text;
const theme = @import("draw").theme;
const pics = @import("draw").pics;
const Spring = @import("draw").spring.Spring;
const Key = @import("platform").keyboard.Key;
const controls = @import("ui").controls;
const rows = @import("ui").rows;
const audio = @import("services").audio;
const quick = @import("quick.zig");
const panels = @import("../panels.zig");

pub const page: quick.Page = .{ .opened = audio.refresh, .refresh = audio.refresh, .height = height, .paint = paint, .step = step, .key = key, .left = left };

/// The microphone's slider.
const LEVEL: f32 = 40;
const NOTE: f32 = 24;
/// An app: its name, what it plays when it says, and its slider.
const NAME: f32 = 30;
const TITLE: f32 = 16;
const SLIDER: f32 = 32;
/// A choice of where an app plays.
const CHOICE: f32 = 30;
const PAD = rows.PAD;
const TEXT = rows.TEXT;
const MOST = 96;

const Part = union(enum) { heading: []const u8, output: usize, input: usize, level, listening, app: usize, choices: usize, end };
const Item = struct { key: u64, part: Part, h: f32 };

/// Where a row is now, kept from frame to frame.
const Row = struct { key: u64, y: Spring, pic: ?*pics.Pic = null };

var kept: [MOST]Row = undefined;
var count: usize = 0;
/// The app whose choices of output show, and whether they're open or closed up.
var choosing: ?u32 = null;
var open = false;

// ---- what there is, from top to bottom ----

const List = struct {
    items: *[MOST]Item,
    n: usize = 0,
    /// Where the next one goes.
    y: f32 = 0,
    at: [MOST]f32 = undefined,

    fn add(l: *List, part: Part, id: u64, h: f32) void {
        if (l.n == MOST - 1 and part != .end) return; // the end always fits
        l.items[l.n] = .{ .key = @as(u64, @backingInt(std.meta.activeTag(part))) << 32 | id, .part = part, .h = h };
        l.at[l.n] = l.y;
        l.n += 1;
        // Choices that are closing take no room: what's below comes up over them.
        if (part != .choices or open) l.y += h;
    }
};

fn list(items: *[MOST]Item) List {
    const s = &audio.state;
    var l: List = .{ .items = items };

    l.add(.{ .heading = "Output" }, 0, rows.HEADING);
    for (s.outputs, 0..) |d, i| l.add(.{ .output = i }, d.serial, rows.ROW);

    l.add(.{ .heading = "Microphone" }, 1, rows.HEADING);
    for (s.inputs, 0..) |d, i| l.add(.{ .input = i }, d.serial, rows.ROW);
    if (audio.mic() != null) l.add(.level, 0, LEVEL);
    if (s.listening.len > 0) l.add(.listening, 0, NOTE);

    if (s.apps.len > 0) l.add(.{ .heading = "Apps" }, 2, rows.HEADING);
    for (s.apps, 0..) |app, i| {
        l.add(.{ .app = i }, app.id, appHeight(app));
        if (choosing == app.id and s.outputs.len > 1)
            l.add(.{ .choices = i }, app.id, @as(f32, @floatFromInt(s.outputs.len + 1)) * CHOICE + 12);
    }
    l.add(.end, 0, 0);
    return l;
}

fn appHeight(app: audio.App) f32 {
    return NAME + SLIDER + if (app.title.len > 0) TITLE else @as(f32, 0);
}

fn height() f32 {
    var items: [MOST]Item = undefined;
    const l = list(&items);

    // While something folds away, the card stays as tall as what's still drawn.
    return @max(l.y, if (count > 0) kept[count - 1].y.x else 0);
}

/// Gives every item its row: the one it had, or a new one that starts right
/// under the one above and so grows out of it.
fn follow(l: *const List) void {
    var next: [MOST]Row = undefined;
    for (l.items[0..l.n], next[0..l.n], l.at[0..l.n], 0..) |item, *row, y, i| {
        for (kept[0..count]) |*old| {
            if (old.key != item.key) continue;
            row.* = old.*;
            old.pic = null; // it has moved on
            break;
        } else {
            // As far under it as the one above takes room: closed choices take none.
            const under = if (i == 0 or count == 0) y else next[i - 1].y.x + (y - l.at[i - 1]);
            row.* = .{ .key = item.key, .y = .{ .x = under, .target = under, .pull = 289, .brake = 34, .near = 0.3 } };
        }
        row.y.target = y;
    }
    for (kept[0..count]) |old| pics.drop(old.pic);
    @memcpy(kept[0..l.n], next[0..l.n]);
    count = l.n;
}

fn step(dt: f32) bool {
    var moving = false;
    for (kept[0..count]) |*row| {
        if (row.y.step(dt)) moving = true;
    }
    return moving;
}

fn left() void {
    for (kept[0..count]) |row| pics.drop(row.pic);
    count = 0;
    choosing = null;
    open = false;
}

fn key(k: Key) bool {
    if (k != .escape or !open) return false;
    open = false;
    return true;
}

// ---- drawing ----

fn paint(p: Pen, w: f32) void {
    var items: [MOST]Item = undefined;
    const l = list(&items);
    follow(&l);

    const fade = p.cv.fade;
    defer p.cv.fade = fade;
    var shown_choices = false;

    for (items[0 .. l.n - 1], 0..) |item, i| {
        const top = kept[i].y.x;
        const room = std.math.clamp(kept[i + 1].y.x - top, 0, item.h);
        if (item.part == .choices) shown_choices = true;
        if (room < 0.5) continue;

        const before = p.clip(.{ .x = 0, .y = top, .w = w, .h = room });
        defer p.unclip(before);
        p.cv.fade = fade * std.math.clamp(1.5 * room / item.h - 0.5, 0, 1);
        const q = p.at(0, top);

        const t = theme.now();
        switch (item.part) {
            .heading => |words| _ = rows.heading(q, 0, words),
            .output => |n| choice(q, w, audio.state.outputs[n], .device_speaker, useOutput, n),
            .input => |n| choice(q, w, audio.state.inputs[n], .microphone, useInput, n),
            .level => {
                const d = audio.mic().?;
                level(q, w, LEVEL / 2, if (d.muted) .microphone_off else .microphone, d.volume, d.muted, muteMic, slideMic, 0);
            },
            .listening => {
                q.icon(.microphone, 14, rows.ICONS, NOTE / 2, t.secondary);
                var buf: [400]u8 = undefined;
                _ = q.writeFit(.text, 12.5, TEXT, NOTE / 2, w - TEXT - PAD, listeners(&buf, audio.state.listening), t.muted);
            },
            .app => |n| paintApp(q, w, audio.state.apps[n], &kept[i]),
            .choices => |n| paintChoices(q, w, item.h, audio.state.apps[n]),
            .end => unreachable,
        }

        // Choices that open below what the card shows are scrolled into view.
        if (item.part == .choices and open and kept[count - 1].y.moving()) {
            const under = before[3] / p.s - p.y;
            if (top + room > under) quick.panel.scroll(top + room - under);
        }
    }

    // Their app stopped, or there is only one output left.
    if (!shown_choices) {
        choosing = null;
        open = false;
    }
}

fn choice(p: Pen, w: f32, d: audio.Device, icon: text.Icon, click: *const fn (usize) void, i: usize) void {
    _ = rows.row(p, 0, w, .{
        .icon = if (d.worn) .headphones else icon,
        .on = d.used,
        .text = d.name,
        .mark = if (d.used) .check else null,
        .click = if (d.used) null else click,
        .arg = i,
    });
}

/// A mute button, a slider and how loud it is; muted looks switched off. The
/// slider is as long as the one on top of the card.
fn level(p: Pen, w: f32, cy: f32, icon: text.Icon, value: f32, muted: bool, mute: *const fn (usize) void, move: *const fn (usize, f32, bool) void, arg: usize) void {
    const t = theme.now();
    controls.iconButton(p, icon, 18, 32, rows.ICONS, cy, if (muted) t.muted else t.on, mute, arg);

    const fade = p.cv.fade;
    if (muted) p.cv.fade = fade * 0.35;
    controls.slider(p, TEXT, cy, w - TEXT - PAD - 64, value, move, arg);
    p.cv.fade = fade;

    var buf: [8]u8 = undefined;
    const words = if (muted) "Muted" else std.fmt.bufPrint(&buf, "{d}%", .{@as(u32, @intFromFloat(@round(value * 100)))}) catch "";
    p.writeEnd(.text, 13, w - PAD, cy, words, t.muted);
}

fn paintApp(p: Pen, w: f32, app: audio.App, row: *Row) void {
    const t = theme.now();
    const cy: f32 = NAME / 2 + 2;

    const side: usize = @intFromFloat(@round(16 * p.s));
    if (row.pic == null) row.pic = pics.get(&app.icons, side, side, .contain);
    const pic = row.pic;
    if (pic != null and pic.?.state == .ready) {
        p.image(pic.?.picture().?, .{ .x = p.snap(p.x + rows.ICONS - 8) - p.x, .y = p.snap(p.y + cy - 8) - p.y, .w = 16, .h = 16 }, 3);
    } else if (pic == null or pic.?.state == .missing) p.icon(.music, 16, rows.ICONS, cy, t.muted);

    // Where it plays, when there is something to choose: only an app that was
    // given its own output names it, the others just have the arrow.
    var end = w - PAD;
    if (audio.state.outputs.len > 1) {
        var buf: [320]u8 = undefined;
        const where = text.fonts.fit(.text, 12 * p.s, outputName(app.pinned), 124 * p.s, &buf);
        const shows = open and choosing == app.id;
        const arrow: text.Icon = if (shows) .chevron_down else .chevron_right;
        const arrow_at = p.iconTo(arrow, 16, end);
        const from = arrow_at - 16 - if (where.len > 0) p.width(.text, 12, where) + 4 else @as(f32, 0);
        const r: Rect = .{ .x = from, .y = cy - 14, .w = w - from, .h = 28 };
        if (p.hit(r, .{ .click = toggleChoices, .arg = app.id }) or shows) p.box(r, 5, t.hover);
        if (where.len > 0) _ = p.write(.text, 12, r.x + 8, cy, where, t.on);
        p.icon(arrow, 16, arrow_at, cy, t.muted);
        end = r.x - 4;
    }

    const listens = for (audio.state.listening) |name| {
        if (std.mem.eql(u8, name, app.name)) break true;
    } else false;
    const x = p.writeFit(.medium, 13.5, TEXT, cy, end - TEXT - @as(f32, if (listens) 24 else 4), app.name, t.on);
    if (listens) p.icon(.microphone, 13, x + 13, cy, t.secondary);

    if (app.title.len > 0) _ = p.writeFit(.text, 12, TEXT, NAME + 6, w - TEXT - PAD, app.title, t.muted);

    level(p, w, appHeight(app) - SLIDER / 2 - 2, if (app.muted) .volume_off else .volume, app.volume, app.muted, muteApp, slideApp, app.id);
}

fn paintChoices(p: Pen, w: f32, h: f32, app: audio.App) void {
    const t = theme.now();
    p.box(.{ .x = TEXT - 12, .y = 2, .w = w - TEXT + 12 - PAD, .h = h - 8 }, 5, t.surface);

    var y: f32 = 5;
    for (0..audio.state.outputs.len + 1) |i| {
        // The first one follows the main output; the rest stay where chosen.
        const d: ?audio.Device = if (i == 0) null else audio.state.outputs[i - 1];
        const chosen = app.pinned == if (d) |o| o.serial else null;
        const r: Rect = .{ .x = TEXT - 9, .y = y, .w = w - TEXT + 6 - PAD, .h = CHOICE };

        const over = p.hit(r, .{ .click = choose, .arg = if (d) |o| o.serial else 0 });
        if (over) p.box(r, 3, t.hover);
        _ = p.writeFit(.text, 13, TEXT, y + CHOICE / 2, r.w - 44, if (d) |o| o.name else "Same as the rest", if (chosen or over) t.on else t.muted);
        if (chosen) p.icon(.check, 16, p.iconTo(.check, 16, w - PAD - 12), y + CHOICE / 2, t.primary);
        y += CHOICE;
    }
}

/// The name of the output an app was given; "" when it follows the main one.
fn outputName(pinned: ?u32) []const u8 {
    for (audio.state.outputs) |d| if (d.serial == pinned) return d.name;
    return "";
}

fn listeners(buf: []u8, names: []const []const u8) []const u8 {
    return (switch (names.len) {
        1 => std.fmt.bufPrint(buf, "{s} is listening", .{names[0]}),
        2 => std.fmt.bufPrint(buf, "{s} and {s} are listening", .{ names[0], names[1] }),
        else => std.fmt.bufPrint(buf, "{d} apps are listening", .{names.len}),
    }) catch "Apps are listening";
}

// ---- clicks ----

fn useOutput(i: usize) void {
    if (i < audio.state.outputs.len) audio.useOutput(audio.state.outputs[i]);
}

fn useInput(i: usize) void {
    if (i < audio.state.inputs.len) audio.useInput(audio.state.inputs[i]);
}

/// By its number, not its place: the list may have changed since it was drawn.
fn appOf(id: usize) ?*audio.App {
    for (audio.state.apps) |*app| if (app.id == id) return app;
    return null;
}

fn toggleChoices(id: usize) void {
    open = !(open and choosing == @as(u32, @intCast(id)));
    choosing = @intCast(id);
    panels.draw();
}

/// `serial` is the output's, 0 for the main one.
fn choose(serial: usize) void {
    const app = appOf(choosing orelse return) orelse return;
    open = false;
    if (serial == 0) return audio.play(app, null);
    for (audio.state.outputs) |d| if (d.serial == serial) return audio.play(app, d);
    panels.draw(); // that output is gone
}

fn muteApp(id: usize) void {
    if (appOf(id)) |app| audio.muteApp(app);
}

fn muteMic(_: usize) void {
    audio.muteMic();
}

fn slideApp(id: usize, to: f32, _: bool) void {
    if (appOf(id)) |app| audio.setApp(app, to);
}

fn slideMic(_: usize, to: f32, _: bool) void {
    audio.setMic(to);
}

test "who is listening" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Brave is listening", listeners(&buf, &.{"Brave"}));
    try std.testing.expectEqualStrings("Brave and OBS are listening", listeners(&buf, &.{ "Brave", "OBS" }));
    try std.testing.expectEqualStrings("3 apps are listening", listeners(&buf, &.{ "a", "b", "c" }));
}

test "an app that starts below a closed list of outputs doesn't open it again" {
    var outputs = [_]audio.Device{ .{ .id = "a", .name = "A", .used = true, .serial = 1 }, .{ .id = "b", .name = "B", .used = false, .serial = 2 } };
    var apps = [_]audio.App{ .{ .id = 7, .name = "x" }, .{ .id = 8, .name = "y" } };
    audio.state = .{ .outputs = &outputs, .apps = apps[0..1] };
    defer {
        audio.state = .{};
        left();
    }

    // Its list opens, then closes all the way.
    var items: [MOST]Item = undefined;
    choosing = 7;
    open = true;
    follow(&list(&items));
    open = false;
    follow(&list(&items));
    while (step(1.0 / 60.0)) {}

    audio.state.apps = &apps;
    const l = list(&items);
    follow(&l);
    for (items[0 .. l.n - 1], 0..) |item, i| {
        if (item.part == .choices) try std.testing.expectEqual(kept[i].y.x, kept[i + 1].y.x);
    }
}
