//! The rows that lists of details are made of.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const text = @import("draw").text;
const theme = @import("draw").theme;
const Spring = @import("draw").spring.Spring;
const logo = @import("logo.zig");

pub const ROW: f32 = 40;
pub const HEADING: f32 = 32;
pub const FACT: f32 = 24;

// The columns every row keeps to.
/// Where everything starts, and as far from the right where it ends.
pub const PAD: f32 = 8;
/// The middle of the icons.
pub const ICONS: f32 = 26;
/// Where the words beside an icon start.
pub const TEXT: f32 = 54;

pub const Row = struct {
    icon: text.Icon,
    /// Corner's mark in place of the icon, on the lookout.
    looking: bool = false,
    /// In use: its icon lights up.
    on: bool = false,
    text: []const u8,
    detail: []const u8 = "",
    /// The detail says what went wrong.
    failed: bool = false,
    mark: ?text.Icon = null,
    plug: ?Plug = null,
    /// One more icon to click, before the plug; lit while what it opens shows.
    more: ?struct { icon: text.Icon, lit: bool, click: *const fn (usize) void } = null,
    click: ?*const fn (usize) void = null,
    arg: usize = 0,
};

/// At the end of the row of something that can be connected.
pub const Plug = struct {
    of: *Plugs,
    in: bool,
    /// On its way in or out.
    busy: bool = false,
    /// Takes it out. While it's in, only the plug itself does that.
    out: *const fn (usize) void,
};

/// The plugs of one page, by row: in when connected. Under the pointer they show
/// what a click would do.
pub const Plugs = struct {
    each: [32]?struct {
        /// How far it is in.
        at: Spring,
        in: bool,
        /// It was just clicked: the pointer on it means nothing until it left.
        clicked: bool = false,
    } = @splat(null),

    pub fn step(plugs: *Plugs, dt: f32) bool {
        var moving = false;
        for (&plugs.each) |*each| if (each.*) |*one| {
            if (one.at.step(dt)) moving = true;
        };
        return moving;
    }

    fn share(plugs: *Plugs, i: usize, in: bool, busy: bool, over: bool) f32 {
        if (i >= plugs.each.len) return @floatFromInt(@intFromBool(in));
        if (plugs.each[i] == null) {
            plugs.each[i] = .{ .at = .amount, .in = in };
            plugs.each[i].?.at.jump(@floatFromInt(@intFromBool(in)));
        }
        const one = &plugs.each[i].?;
        if (one.in != in or busy) one.clicked = true;
        if (!over) one.clicked = false;
        one.in = in;

        if (busy) {
            if (!one.at.moving()) one.at.target = 1 - one.at.target;
        } else one.at.target = @floatFromInt(@intFromBool(in != (over and !one.clicked)));
        return one.at.x;
    }
};

/// Draws a row `w` wide with its top at `y`. Returns where the next one starts.
pub fn row(p: Pen, y: f32, w: f32, r: Row) f32 {
    const t = theme.now();
    const cy = y + ROW / 2;
    var over = false;
    if (r.click) |f| {
        const box: surface.Rect = .{ .x = 0, .y = y, .w = w, .h = ROW };
        over = p.hit(box, .{ .click = f, .arg = r.arg });
        if (over) p.box(box, 5, t.hover);
    }
    if (r.looking) logo.draw(p, .looking, ICONS - 8, cy - 8, 16, 0, t.on, t.primary, t.raised) else p.icon(r.icon, 18, ICONS, cy, if (r.on) t.primary else t.on);

    var right = w - PAD;
    if (r.plug) |plug| {
        const cx = p.iconTo(.plug_out, 18, right);
        if (plug.in) {
            const box: surface.Rect = .{ .x = cx - 16, .y = cy - 16, .w = 32, .h = 32 };
            over = p.hit(box, .{ .click = plug.out, .arg = r.arg });
            if (over) p.box(box, 5, t.hover);
        }
        const in = plug.of.share(r.arg, plug.in, plug.busy, over);
        const col = if (plug.in or plug.busy or over) t.on else t.muted;
        if (in < 1) p.icon(.plug_out, 18, cx, cy, col.alpha(1 - in));
        if (in > 0) p.icon(.plug_in, 18, cx, cy, col.alpha(in));
        right = cx - 16 - 6;
    }
    if (r.more) |more| {
        const cx = right + 2 - 16;
        const box: surface.Rect = .{ .x = cx - 16, .y = cy - 16, .w = 32, .h = 32 };
        if (p.hit(box, .{ .click = more.click, .arg = r.arg })) p.box(box, 5, t.hover);
        p.icon(more.icon, 18, cx, cy, if (more.lit) t.primary else t.on);
        right = cx - 16 - 6;
    }
    if (r.mark) |m| {
        p.icon(m, 16, p.iconTo(m, 16, right), cy, if (r.on) t.primary else t.muted);
        right -= 16 + 8;
    }
    if (r.detail.len > 0) {
        p.writeEnd(.text, 12, right, cy, r.detail, if (r.failed) t.red else t.muted);
        right -= p.width(.text, 12, r.detail) + 12;
    }
    _ = p.writeFit(if (r.on) .semibold else .text, 13.5, TEXT, cy, right - TEXT, r.text, t.on);
    return y + ROW;
}

pub fn heading(p: Pen, y: f32, words: []const u8) f32 {
    _ = p.write(.semibold, 12.5, PAD, y + HEADING - 12, words, theme.now().muted);
    return y + HEADING;
}

pub fn fact(p: Pen, y: f32, w: f32, name: []const u8, value: []const u8) f32 {
    _ = p.write(.text, 13, PAD, y + FACT / 2, name, theme.now().muted);
    p.writeEnd(.text, 13, w - PAD, y + FACT / 2, value, theme.now().on);
    return y + FACT;
}

test "a plug shows what a click would do, but not right after one" {
    var plugs: Plugs = .{};
    const target = struct {
        fn of(all: *const Plugs) f32 {
            return all.each[0].?.at.target;
        }
    }.of;

    try std.testing.expectEqual(1, plugs.share(0, true, false, false));
    _ = plugs.share(0, true, false, true);
    try std.testing.expectEqual(0, target(&plugs));

    // Clicked: it goes in and out meanwhile, and then stays as it is.
    while (plugs.step(0.01)) {}
    _ = plugs.share(0, true, true, true);
    try std.testing.expectEqual(1, target(&plugs));
    while (plugs.step(0.01)) {}
    _ = plugs.share(0, true, true, true);
    try std.testing.expectEqual(0, target(&plugs));
    _ = plugs.share(0, false, false, true);
    try std.testing.expectEqual(0, target(&plugs));

    // The pointer left and came back.
    _ = plugs.share(0, false, false, false);
    _ = plugs.share(0, false, false, true);
    try std.testing.expectEqual(1, target(&plugs));
}
