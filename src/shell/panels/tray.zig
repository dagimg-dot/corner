//! The background apps behind the bar's arrow, and their menus. The box grows
//! from the icons into the menu.
const std = @import("std");
const canvas = @import("draw").canvas;
const surface = @import("draw").surface;
const Rect = canvas.Rect;
const Pen = surface.Pen;
const Key = @import("platform").keyboard.Key;
const controls = @import("ui").controls;
const Spring = @import("draw").spring.Spring;
const text = @import("draw").text;
const config = @import("platform").config;
const utf8 = @import("platform").utf8;
const theme = @import("draw").theme;
const tray = @import("services").tray;
const panels = @import("../panels.zig");

const CELL: f32 = 26;
/// How many icons go in a row.
const ACROSS = 5;
const ICON: f32 = 16;
const PAD: f32 = 4;
const ROW: f32 = 34;
const LINE: f32 = 9;
const TEXT: f32 = 13;
/// Where rows start and end: the dividers, the marks and the words.
const EDGE: f32 = 10;
const MENU_MIN: f32 = 180;
const MENU_MAX: f32 = 320;
const TALLEST: f32 = 560;

pub const panel: panels.Panel = .{
    .w = MENU_MAX - 2 * PAD,
    .most = TALLEST,
    .narrow = width,
    .height = height,
    .pad = PAD,
    .ready = ready,
    .paint = paint,
    .step = step,
    .opened = opened,
    .turned = opened,
    .closed = tray.closeMenu,
    .scroll = scroll,
    .key = key,
};

/// How visible what's in the box is: starts again when that changes.
var fresh: Spring = .amount;
/// The name under the icon that's pointed at. It glides from one to the next.
var label: struct {
    of: ?*tray.Item = null,
    shown: Spring = .amount,
    middle: Spring = glide,
    wide: Spring = glide,

    const glide: Spring = .{ .x = 0, .target = 0, .pull = 420, .brake = 41 };
} = .{};
var scrolling: controls.Scroll = .{};

fn opened(kind: panels.Kind) void {
    renew();
    tray.closeMenu();
    if (kind == .pinned) if (pinned()) |i| tray.openMenu(i);
    // An app without a menu, or no apps at all.
    if (kind == .pinned and tray.menu.of == null) panels.close() else update();
}

/// Call when `tray.changed` or `pics.changed` is.
pub fn update() void {
    if (!panels.shows(&panel)) return;
    if (tray.menu.request == null and count() == 0) return panels.close();
    panels.draw();
}

fn count() usize {
    return if (tray.menu.of != null) tray.menu.rows.items.len else others();
}

/// What's there stays until the rows come.
fn ready() bool {
    if (tray.menu.request != null or count() == 0) return false;
    fresh.target = 1;
    return true;
}

/// How many icons the box has.
fn others() usize {
    var n: usize = 0;
    for (tray.items.items) |i| if (inBox(i)) {
        n += 1;
    };
    return n;
}

fn inBox(i: *const tray.Item) bool {
    return i.id.len > 0 and !(config.now.has(.pinned) and std.mem.eql(u8, i.id, config.now.pinned_app));
}

/// The app with its own place in the bar, while it runs.
pub fn pinned() ?*tray.Item {
    const id = config.now.pinned_app;
    return if (id.len > 0) tray.find(id) else null;
}

fn width() f32 {
    if (tray.menu.of == null) return iconsSize(others())[0];

    var w: f32 = 0;
    for (tray.menu.rows.items) |r| w = @max(w, text.fonts.width(.text, TEXT, r.label, true));
    return std.math.clamp(w + 20 + gutter() + 24, MENU_MIN, panel.w);
}

fn height() f32 {
    return if (tray.menu.of == null) iconsSize(others())[1] else @min(rowsHeight(), TALLEST);
}

/// The width and height of `n` icons.
fn iconsSize(n: usize) [2]f32 {
    const rows = std.math.divCeil(usize, n, ACROSS) catch unreachable;
    return .{ @as(f32, @floatFromInt(@min(n, ACROSS))) * CELL, @as(f32, @floatFromInt(rows)) * CELL };
}

fn rowsHeight() f32 {
    var h: f32 = if (tray.menu.trail.items.len > 0) ROW else 0;
    for (tray.menu.rows.items) |r| h += if (r.line) LINE else ROW;
    return h;
}

/// Room for checkmarks, when a row has one.
fn gutter() f32 {
    if (tray.menu.trail.items.len > 0) return 22; // the arrow back
    for (tray.menu.rows.items) |r| if (r.mark != .none) return 22;
    return 0;
}

fn step(dt: f32) bool {
    var moving = false;
    for ([_]*Spring{ &fresh, &label.shown, &label.middle, &label.wide }) |v| if (v.step(dt)) {
        moving = true;
    };
    return moving;
}

fn scroll(amount: f32) void {
    scrolling.by(amount);
}

fn paint(p: Pen) void {
    p.cv.fade *= fresh.x;
    if (tray.menu.of == null) return paintIcons(p);

    const in: Rect = .{ .x = 0, .y = 0, .w = width(), .h = height() };
    const inner, const before = scrolling.begin(p, in, rowsHeight());
    paintRows(inner, in.w);
    p.unclip(before);
}

fn paintIcons(p: Pen) void {
    label.shown.target = 0;
    var n: usize = 0;
    for (tray.items.items) |i| if (inBox(i)) {
        const r: Rect = .{ .x = @as(f32, @floatFromInt(n % ACROSS)) * CELL, .y = @as(f32, @floatFromInt(n / ACROSS)) * CELL, .w = CELL, .h = CELL };
        const middle = r.x + CELL / 2;
        if (p.hit(r, .{ .click = openApp, .right = openItsMenu, .arg = @intFromPtr(i) })) {
            p.box(r, 5, theme.now().hover);
            pointAt(p, i, middle);
        }
        paintIcon(p, i, ICON, middle, r.y + CELL / 2);
        n += 1;
    };
    paintLabel(p);
}

fn pointAt(p: Pen, i: *tray.Item, middle: f32) void {
    const w = @min(p.width(.text, TEXT, i.name()) + 2 * EDGE, MENU_MAX);
    label.of = i;
    label.middle.target = middle;
    label.wide.target = w;
    label.shown.target = 1;

    // The first one appears in its place.
    if (label.shown.x > 0) return;
    label.middle.jump(middle);
    label.wide.jump(w);
}

/// Below the box, where the surface has room for a menu.
fn paintLabel(q: Pen) void {
    if (label.shown.x == 0) return;
    const i = stillThere(@intFromPtr(label.of)) orelse return;

    var p = q;
    const before = p.cv.clip;
    const fade = p.cv.fade;
    defer {
        p.cv.clip = before;
        p.cv.fade = fade;
    }
    p.cv.clip = .{ 0, 0, @floatFromInt(p.cv.w), @floatFromInt(p.cv.h) };
    p.cv.fade *= label.shown.x;

    const w = label.wide.x;
    const room = @as(f32, @floatFromInt(p.on.w)) - w;
    p = p.at(std.math.clamp(p.x + label.middle.x - w / 2, 0, @max(room, 0)) - p.x, height() + PAD + panels.DROP);
    p.box(.{ .x = 0, .y = 0, .w = w, .h = CELL }, 5, theme.now().surface);
    // While the box grows it uncovers the name.
    _ = p.clip(.{ .x = 0, .y = 0, .w = w - EDGE + 1, .h = CELL });
    _ = p.writeFit(.text, TEXT, EDGE, CELL / 2, label.wide.target - 2 * EDGE + 1, i.name(), theme.now().on);
}

/// An app's icon, or its first letter when it has none we can read. Apps leave
/// different room around theirs, so what you see of it is made `size`.
pub fn paintIcon(p: Pen, i: *const tray.Item, size: f32, cx: f32, cy: f32) void {
    const shown = i.icon();
    const pic = (if (shown) |s| s.picture() else null) orelse {
        if (!i.loading()) p.writeMid(.semibold, size * 0.75, cx, cy, i.name()[0..utf8.whole(i.name(), 1)], theme.now().on);
        return;
    };
    const w: f32 = @floatFromInt(pic.w);
    const h: f32 = @floatFromInt(pic.h);
    const ink = pic.ink();
    // Not much larger than it was meant to be: a small dot stays a small dot.
    const k = @min(size / @max(ink.w, ink.h), 1.8 * size / @max(w, h));
    const r: Rect = .{ .x = cx - (ink.x + ink.w / 2) * k, .y = cy - (ink.y + ink.h / 2) * k, .w = w * k, .h = h * k };
    if (!tray.symbolic(shown.?)) return p.image(pic, r, 0);

    // Only its shape counts: filled in with the colour of our text.
    var px: [tray.ICON_PX * tray.ICON_PX]u32 = undefined;
    const col = theme.now().on;
    for (px[0..pic.px.len], pic.px) |*to, from| {
        const a: f32 = @floatFromInt(from >> 24);
        to.* = (from & 0xff000000) | @as(u32, @intFromFloat(col.r * a)) << 16 | @as(u32, @intFromFloat(col.g * a)) << 8 | @as(u32, @intFromFloat(col.b * a));
    }
    p.image(.{ .w = pic.w, .h = pic.h, .px = px[0..pic.px.len] }, r, 0);
}

fn paintRows(p: Pen, w: f32) void {
    const t = theme.now();
    const left = EDGE + gutter();
    var y: f32 = 0;

    if (tray.menu.trail.getLastOrNull()) |parent| {
        const r: Rect = .{ .x = 0, .y = 0, .w = w, .h = ROW };
        if (p.hit(r, .{ .click = goBack })) p.box(r, 5, t.hover);
        p.icon(.chevron_left, 16, p.iconFrom(.chevron_left, 16, EDGE), ROW / 2, t.muted);
        _ = p.writeFit(.semibold, TEXT, left, ROW / 2, w - left - EDGE, parent.label, t.muted);
        y += ROW;
    }

    for (tray.menu.rows.items, 0..) |row, n| {
        if (row.line) {
            p.box(.{ .x = EDGE, .y = y + LINE / 2, .w = w - 2 * EDGE, .h = 1 }, 0, t.hover);
            y += LINE;
            continue;
        }

        const r: Rect = .{ .x = 0, .y = y, .w = w, .h = ROW };
        const mid = y + ROW / 2;
        const ink = if (row.enabled) t.on else t.muted.alpha(0.6);
        if (row.enabled and p.hit(r, .{ .click = choose, .arg = n })) p.box(r, 5, t.hover);
        if (row.marked) switch (row.mark) {
            .check => p.icon(.check, 16, p.iconFrom(.check, 16, EDGE), mid, t.primary),
            .radio => p.box(.{ .x = EDGE + 2, .y = mid - 4, .w = 8, .h = 8 }, 4, t.primary),
            .none => {},
        };
        const end: f32 = if (row.submenu) 30 else EDGE;
        _ = p.writeFit(.text, TEXT, left, mid, w - left - end, row.label, ink);
        if (row.submenu) p.icon(.chevron_right, 16, p.iconTo(.chevron_right, 16, w - EDGE), mid, t.muted);
        y += ROW;
    }
}

/// The app may have left since it was drawn.
fn stillThere(arg: usize) ?*tray.Item {
    const i: *tray.Item = @ptrFromInt(arg);
    return if (std.mem.indexOfScalar(*tray.Item, tray.items.items, i) != null) i else null;
}

fn openApp(arg: usize) void {
    const i = stillThere(arg) orelse return;
    if (i.only_menu) return openItsMenu(arg);
    tray.activate(i);
    panels.close();
}

fn openItsMenu(arg: usize) void {
    const i = stillThere(arg) orelse return;
    if (i.menu == null) return;
    renew();
    tray.openMenu(i);
}

fn choose(n: usize) void {
    // While a submenu is on its way, a second click still means the old rows.
    if (tray.menu.request != null or n >= tray.menu.rows.items.len) return;
    renew();
    if (tray.choose(n)) panels.close();
}

fn goBack(_: usize) void {
    renew();
    tray.back();
}

/// Something else is about to be in the box.
fn renew() void {
    fresh = .amount;
    label = .{};
    scrolling = .{};
}

fn key(k: Key) bool {
    if (k != .escape or tray.menu.trail.items.len == 0) return false;
    goBack(0);
    return true;
}

test "a sixth icon starts a second row" {
    try std.testing.expectEqual([2]f32{ 3 * CELL, CELL }, iconsSize(3));
    try std.testing.expectEqual([2]f32{ 5 * CELL, CELL }, iconsSize(5));
    try std.testing.expectEqual([2]f32{ 5 * CELL, 2 * CELL }, iconsSize(6));
    try std.testing.expectEqual([2]f32{ 5 * CELL, 2 * CELL }, iconsSize(10));
}
