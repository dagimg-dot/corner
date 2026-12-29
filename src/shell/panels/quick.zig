//! The quick panel: battery, six switches, volume and brightness.
//!
//! Battery, Wi-Fi, Bluetooth and sound have details. Their card grows into them: it
//! stretches to the full panel while everything around it folds away, and
//! shrinks back the same way.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const text = @import("draw").text;
const Key = @import("platform").keyboard.Key;
const Spring = @import("draw").spring.Spring;
const theme = @import("draw").theme;
const controls = @import("ui").controls;
const rows = @import("ui").rows;
const job = @import("platform").job;
const loop = @import("platform").loop;
const machine = @import("services").machine;
const volume = @import("services").volume;
const network = @import("services").network;
const bluetooth = @import("services").bluetooth;
const upower = @import("services").upower;
const night = @import("services").night;
const menu = @import("../power.zig");
const messages = @import("services").messages;
const bar = @import("../bar.zig");
const panels = @import("../panels.zig");

/// The details of one card.
pub const Page = struct {
    opened: *const fn () void,
    refresh: *const fn () void,
    height: *const fn () f32,
    paint: *const fn (Pen, f32) void,
    key: ?*const fn (Key) bool = null,
    /// Moves its own parts; true while they're on their way.
    step: ?*const fn (f32) bool = null,
    /// Lets go of what it only needs while it shows. Called more than once.
    left: *const fn () void = loop.nothing,
};

const pages = std.enums.directEnumArray(Card, Page, 0, .{
    .wifi = @import("wifi.zig").page,
    .bluetooth = @import("bluetooth.zig").page,
    .sound = @import("sound.zig").page,
    .battery = @import("battery.zig").page,
});

const Card = enum { wifi, bluetooth, sound, battery };

const INNER: f32 = 324;
const GAP: f32 = 8;
const HALF: f32 = (INNER - GAP) / 2;
const HEAD: f32 = 40;
const TILE: f32 = 60;
const LEVEL: f32 = 40;

// The columns of every card. The rows of the details keep to them too: they
// stand `INSET` further in, and what lights up under them starts there.
const EDGE: f32 = INSET + rows.PAD;
const ICONS: f32 = INSET + rows.ICONS;
const TEXT: f32 = INSET + rows.TEXT;
const INSET: f32 = 4;
/// Of the details; more than that scrolls.
const LONGEST: f32 = 400;

pub const panel: panels.Panel = .{
    .w = INNER,
    .most = TILE + LONGEST + 2 * GAP,
    .height = height,
    .paint = paint,
    .step = step,
    .grows = true,
    .opened = opened,
    .turned = turned,
    .closed = closed,
    .scroll = scroll,
    .key = key,
    .second = second,
};

/// The card that is open, also while it's still closing.
var page: ?Card = null;
/// 0 shows all cards, 1 the one that fills the panel.
var grown: Spring = .amount;
/// The height of the details.
var tall: Spring = .{ .x = 0, .target = 0, .pull = 289, .brake = 34, .near = 0.3 };
var place: controls.Scroll = .{};
/// The card that was open before, while it fades into this one, with its list and height.
var leaving: ?Card = null;
var left_place: controls.Scroll = .{};
var left_tall: f32 = 0;
/// 0 shows `leaving`, 1 the page.
var mix: Spring = .amount;
var brightness: ?f32 = null;
var ticks: u8 = 0;

fn opened(kind: panels.Kind) void {
    page = null;
    leaving = null;
    grown.jump(0);
    ticks = 0;
    brightness = machine.brightness();
    network.refresh();
    bluetooth.refresh();

    // From its own piece of the bar: straight to the details.
    openCard(cardOf(kind) orelse return);
    grown.jump(1);
}

fn turned(kind: panels.Kind) void {
    const card = cardOf(kind) orelse {
        grown.target = 0;
        return;
    };
    if (page) |old| if (old != card) {
        // It fades on from how visible it is: it may still be coming itself.
        mix.jump(panels.mixFor(if (leaving == null) 1 else panels.coming(mix.x)));
        mix.target = 1;
        leaving = old;
        left_place = place;
        left_tall = tall.x;
    };
    openCard(card);
}

fn closed() void {
    for (pages) |which| which.left();
}

fn cardOf(kind: panels.Kind) ?Card {
    return switch (kind) {
        .wifi => .wifi,
        .bluetooth => .bluetooth,
        .sound => .sound,
        // Without UPower there's nothing to show.
        .battery => if (upower.found and machine.battery.present) .battery else null,
        else => null,
    };
}

fn second() void {
    brightness = machine.brightness();
    ticks +%= 1;
    if (ticks % 2 == 0) if (page) |c| pages[@backingInt(c)].refresh();
    panels.draw();
}

fn openCard(c: Card) void {
    page = c;
    place = .{};
    pages[@backingInt(c)].opened();
    grown.target = 1;
    tall.target = wanted(c);
    if (grown.x < 0.01) tall.jump(tall.target);
}

fn toggleCard(arg: usize) void {
    const c: Card = @fromBackingInt(@intCast(arg));
    if (page == c and grown.target == 1) grown.target = 0 else openCard(c);
    panels.became(if (grown.target == 0) .quick else switch (c) {
        inline else => |k| @field(panels.Kind, @tagName(k)),
    });
    panels.draw();
}

fn wanted(c: Card) f32 {
    return @min(pages[@backingInt(c)].height() + INSET, LONGEST);
}

fn scroll(amount: f32) void {
    place.by(amount);
}

fn key(k: Key) bool {
    const f = pages[@backingInt(page orelse return false)].key orelse return false;
    return f(k);
}

fn step(dt: f32) bool {
    const growing = grown.step(dt);
    const resizing = tall.step(dt);
    const mixing = mix.step(dt);
    const moving = if (page) |c| if (pages[@backingInt(c)].step) |f| f(dt) else false else false;
    if (!growing and grown.x == 0) page = null;
    if (!mixing) leaving = null;
    for (std.enums.values(Card)) |c| if (page != c and leaving != c) pages[@backingInt(c)].left();
    return growing or resizing or mixing or moving;
}

// ---- how much room everything has ----

/// How far a card has grown.
fn growth(c: ?Card) f32 {
    return if (c != null and page == c) grown.x else 0;
}

/// What's left of a part that isn't the card that grows.
fn rest(own: []const Card) f32 {
    const c = page orelse return 1;
    return if (std.mem.indexOfScalar(Card, own, c) != null) 1 else 1 - grown.x;
}

fn pairHeight(own: []const Card) f32 {
    var most: f32 = 0;
    for (own) |c| most = @max(most, growth(c));
    return (TILE + most * tall.x + GAP * (1 - most)) * rest(own);
}

fn soundHeight() f32 {
    return (LEVEL + growth(.sound) * (tall.x + 8)) * rest(&.{.sound});
}

fn headHeight() f32 {
    const g = growth(.battery);
    return (HEAD + GAP * (1 - g) + g * (tall.x + 8)) * rest(&.{.battery});
}

fn height() f32 {
    // UPower stopped: there's nothing left to show.
    if (page == .battery and !upower.found) grown.target = 0;
    // The lists changed: the card follows if it needs more or less room.
    if (page) |c| if (grown.target == 1) {
        tall.target = wanted(c);
    };
    const to = cardsHeight();
    const old = leaving orelse return to;

    // The sound card starts with a lower row than the others.
    const new = page;
    defer page = new;
    page = old;
    const from = cardsHeight();
    return from + (to - from) * mix.x;
}

fn cardsHeight() f32 {
    return headHeight() + LEVEL * rest(&.{}) + pairHeight(&.{ .wifi, .bluetooth }) + 2 * pairHeight(&.{}) + soundHeight();
}

// ---- drawing ----

fn paint(p: Pen) void {
    const old = leaving orelse return paintCards(p);
    const fade = p.cv.fade;
    defer p.cv.fade = fade;
    const r: surface.Rect = .{ .x = 0, .y = 0, .w = INNER, .h = height() };
    p.box(r, 5, theme.now().raised.alpha(grown.x)); // both stand on this
    const before = p.clip(r);
    defer p.unclip(before);

    // Each at its own height, so neither gets a scrollbar on the way.
    const between = tall.x;
    defer tall.x = between;
    const new = page;
    page = old;
    tall.x = left_tall;
    std.mem.swap(controls.Scroll, &place, &left_place);
    p.cv.fade = fade * panels.going(mix.x);
    if (p.cv.fade > 0) paintCards(p);
    p.on.area_count = 0; // it takes no clicks any more

    page = new;
    tall.x = tall.target;
    std.mem.swap(controls.Scroll, &place, &left_place);
    p.cv.fade = fade * panels.coming(mix.x);
    paintCards(p);
}

fn paintCards(p: Pen) void {
    const fade = p.cv.fade;
    const keep = rest(&.{});
    var y: f32 = 0;

    const head = headHeight();
    if (begin(p, y, head, rest(&.{.battery}), fade)) |before| {
        defer end(p, before, fade);
        paintHead(p.at(0, y));
    }
    y += head;

    const wifi: []const u8 = if (!network.state.on) "Off" else if (network.state.current()) |n| n.name else "Not connected";
    const device: []const u8 = if (!bluetooth.on) "Off" else if (bluetooth.devices.len > 0 and bluetooth.devices[0].connected) bluetooth.devices[0].name else "On";
    y += pair(p, y, fade, .{
        .{ .icon = .wifi, .title = "Wi-Fi", .on = network.state.on, .detail = wifi, .action = toggleWifi, .card = .wifi },
        .{ .icon = .bluetooth, .title = "Bluetooth", .on = bluetooth.on, .detail = device, .action = toggleBluetooth, .card = .bluetooth },
    });
    y += pair(p, y, fade, .{
        .{ .icon = .bell_off, .title = "Do not disturb", .on = messages.quiet, .detail = onOff(messages.quiet), .action = toggleQuiet },
        .{ .icon = .moon, .title = "Night light", .on = night.active(), .detail = night.label(), .action = toggleNight },
    });
    y += pair(p, y, fade, .{
        .{ .icon = .contrast, .title = "Dark mode", .on = theme.is_dark, .detail = onOff(theme.is_dark), .action = toggleDark },
        .{ .icon = .coffee, .title = "Stay awake", .on = bar.awake(), .detail = onOff(bar.awake()), .action = toggleAwake },
    });

    const sound = soundHeight();
    if (begin(p, y, sound, rest(&.{.sound}), fade)) |before| {
        defer end(p, before, fade);
        paintSound(p.at(0, y), sound);
    }
    y += sound;

    if (brightness) |b| if (begin(p, y, LEVEL * keep, keep, fade)) |before| {
        defer end(p, before, fade);
        const q = p.at(0, y);
        q.icon(.sun, 18, ICONS, LEVEL / 2, theme.now().on);
        level(q, b, slideBrightness);
    };
}

fn onOff(on: bool) []const u8 {
    return if (on) "On" else "Off";
}

/// Clips and fades a part that is folding away. Null when nothing's left of it.
fn begin(p: Pen, y: f32, h: f32, keep: f32, fade: f32) ?[4]f32 {
    if (keep < 0.01) return null;
    p.cv.fade = fade * @max(1 - (1 - keep) * 1.8, 0);
    return p.clip(.{ .x = 0, .y = y, .w = INNER, .h = h });
}

fn end(p: Pen, before: [4]f32, fade: f32) void {
    p.unclip(before);
    p.cv.fade = fade;
}

/// The top row: the battery, which opens its details, then lock and power.
fn paintHead(p: Pen) void {
    const t = theme.now();
    const amount = growth(.battery);
    p.box(.{ .x = 0, .y = 0, .w = INNER, .h = HEAD + amount * (tall.x + 8) }, 5, t.raised.alpha(amount));
    const cy = HEAD / 2 + 4 * amount;
    const power_at = p.iconTo(.power, 18, INNER - EDGE);
    const lock_at = power_at - 36;

    const b = machine.battery;
    if (b.present) {
        var buf: [48]u8 = undefined;
        var percent_buf: [8]u8 = undefined;
        const percent = std.fmt.bufPrint(&percent_buf, "{d}%", .{b.percent}) catch "";
        const limit = if (upower.found and upower.info.limited) upower.info.stopsAt() else null;
        const words = batteryText(b, limit, &buf);
        const gap = EDGE + p.width(.semibold, 14, percent) + 8;
        const after = gap + p.width(.text, 14, words);

        const opens = upower.found or page == .battery;
        if (opens) {
            // The words and their arrow; once open, the card's whole top.
            const short = after + 28 - INSET;
            const long = lock_at - 17 - 4 - INSET;
            const r: surface.Rect = .{ .x = INSET, .y = cy - 16, .w = short + (long - short) * amount, .h = 32 };
            if (p.hit(r, .{ .click = toggleCard, .arg = @backingInt(Card.battery) }) and amount == 0) p.box(r, 5, t.hover);
            p.icon(if (amount > 0.5) .chevron_down else .chevron_right, 16, after + 14, cy, t.muted);
        }
        _ = p.write(.semibold, 14, EDGE, cy, percent, t.on);
        _ = p.write(.text, 14, gap, cy, words, t.muted);
    }
    controls.iconButton(p, .lock, 18, 34, lock_at, cy, t.on, lock, 0);
    controls.iconButton(p, .power, 18, 34, power_at, cy, t.on, power, 0);
    details(p.at(0, HEAD + 8 * amount), INNER, .battery);
}

/// `limit` is where charging stops, when it's limited.
fn batteryText(b: machine.Battery, limit: ?u7, buf: []u8) []const u8 {
    if (b.full) return "Full";
    if (b.plugged) return "Plugged in";
    // The kernel's time is to the top, which it won't reach.
    if (b.charging) if (limit) |end_at| if (b.percent < end_at) return std.fmt.bufPrint(buf, "Charging to {d}%", .{end_at}) catch "";
    var time_buf: [24]u8 = undefined;
    const h = b.minutes / 60;
    const m = b.minutes % 60;
    const time = (if (h == 0) std.fmt.bufPrint(&time_buf, "{d} min", .{m}) else if (m == 0) std.fmt.bufPrint(&time_buf, "{d} h", .{h}) else std.fmt.bufPrint(&time_buf, "{d} h {d} min", .{ h, m })) catch "";
    if (b.minutes == 0) return if (b.charging) "Charging" else "On battery";
    return std.fmt.bufPrint(buf, "{s} {s}", .{ time, if (b.charging) "to full" else "left" }) catch "";
}

const Tile = struct {
    icon: text.Icon,
    title: []const u8,
    detail: []const u8,
    on: bool,
    action: *const fn (usize) void,
    /// With details: only the icon switches, the rest opens them.
    card: ?Card = null,
};

/// Two cards side by side. When one grows, the other gives up its half.
/// Returns how much room they took.
fn pair(p: Pen, y: f32, fade: f32, two: [2]Tile) f32 {
    const cards: []const Card = if (two[0].card != null) &.{ two[0].card.?, two[1].card.? } else &.{};
    const h = pairHeight(cards);
    const keep = rest(cards);
    const before = begin(p, y, h, keep, fade) orelse return h;
    defer end(p, before, fade);

    const left = growth(two[0].card);
    const right = growth(two[1].card);
    const split = HALF + (INNER - HALF) * left - HALF * right;
    const gap = GAP * (1 - @max(left, right));
    const part = p.cv.fade;
    if (split > 1) {
        p.cv.fade = part * @max(1 - right * 1.8, 0);
        tile(p.at(0, y), split, two[0]);
    }
    const w = INNER - split - gap;
    if (w > 1) {
        p.cv.fade = part * @max(1 - left * 1.8, 0);
        tile(p.at(split + gap, y), w, two[1]);
    }
    return h;
}

fn tile(p: Pen, w: f32, o: Tile) void {
    const t = theme.now();
    const amount = growth(o.card);
    const r: surface.Rect = .{ .x = 0, .y = 0, .w = w, .h = TILE + if (o.card != null and page == o.card) amount * tall.x else 0 };
    const before = p.clip(r);
    defer p.unclip(before);

    const head: surface.Rect = .{ .x = 0, .y = 0, .w = w, .h = TILE };
    const over = p.hit(head, if (o.card) |c| .{ .click = toggleCard, .arg = @backingInt(c) } else .{ .click = o.action });
    p.box(r, 5, if (over and amount == 0) t.hover else t.raised);

    const cy = TILE / 2;
    const square: surface.Rect = .{ .x = ICONS - 18, .y = cy - 18, .w = 36, .h = 36 };
    const over_icon = o.card != null and p.hit(square, .{ .click = o.action });
    const idle = if (over or over_icon) t.on.alpha(0.16) else t.hover;
    p.box(square, 5, if (!o.on) idle else if (over_icon) t.primary.mix(t.on, 0.15) else t.primary);
    p.icon(o.icon, 18, ICONS, cy, if (o.on) t.on_primary else t.on);

    const room = @max(w, HALF) - TEXT - EDGE - @as(f32, if (o.card != null) 14 else 0);
    _ = p.writeFit(.medium, 13, TEXT, cy - 9, room, o.title, t.on);
    _ = p.writeFit(.text, 12, TEXT, cy + 9, room, o.detail, t.muted);
    if (o.card) |c| {
        const arrow: text.Icon = if (amount > 0.5) .chevron_down else .chevron_right;
        p.icon(arrow, 16, p.iconTo(arrow, 16, w - EDGE), cy, t.muted);
        details(p.at(0, TILE), w, c);
    }
}

/// The details below a card's first row, as far from its bottom as from its
/// sides. They keep their size; the card uncovers them.
fn details(p: Pen, w: f32, c: Card) void {
    if (page != c or grown.x < 0.02) return;
    const shown = std.math.clamp((grown.x - 0.3) / 0.6, 0, 1);
    const fade = p.cv.fade;
    p.cv.fade = fade * shown;
    defer p.cv.fade = fade;

    const which = pages[@backingInt(c)];
    // Only what can never fit scrolls: a card that's still growing shows no scrollbar.
    const content = which.height();
    const scrolls = if (content + INSET > LONGEST) content else 0;
    const q, const before = place.begin(p.at(0, (1 - shown) * 10), .{ .x = INSET, .y = 0, .w = w - INSET - 1, .h = tall.x - INSET }, scrolls);
    defer p.unclip(before);
    which.paint(q, w - 2 * INSET);
}

fn paintSound(p: Pen, h: f32) void {
    const t = theme.now();
    const amount = growth(.sound);
    p.box(.{ .x = 0, .y = 0, .w = INNER, .h = h }, 5, t.raised.alpha(amount));

    const q = p.at(0, 4 * amount);
    const muted = volume.state.muted;
    controls.iconButton(q, if (muted) .volume_off else .volume, 18, 32, ICONS, LEVEL / 2, t.on, toggleMute, 0);
    level(q, volume.state.level, slideVolume);

    const arrow: text.Icon = if (amount > 0.5) .chevron_down else .chevron_right;
    const arrow_at = q.iconTo(arrow, 16, INNER - EDGE);
    const more: surface.Rect = .{ .x = arrow_at - 12, .y = 4, .w = 24, .h = 32 };
    if (q.hit(more, .{ .click = toggleCard, .arg = @backingInt(Card.sound) })) q.box(more, 5, t.hover);
    q.icon(arrow, 16, arrow_at, LEVEL / 2, t.muted);
    details(p.at(0, LEVEL + 8 * amount), INNER, .sound);
}

/// A slider with its value, after an icon. Both stop before the arrow of the sound.
fn level(p: Pen, value: f32, move: *const fn (usize, f32, bool) void) void {
    var buf: [8]u8 = undefined;
    const right = INNER - EDGE - 24;
    controls.slider(p, TEXT, LEVEL / 2, right - 40 - TEXT, value, move, 0);
    p.writeEnd(.text, 13, right, LEVEL / 2, std.fmt.bufPrint(&buf, "{d}%", .{@as(u32, @intFromFloat(@round(value * 100)))}) catch "", theme.now().muted);
}

// ---- clicks ----

fn toggleWifi(_: usize) void {
    network.turn(!network.state.on);
}

fn toggleBluetooth(_: usize) void {
    bluetooth.turn(!bluetooth.on);
}

fn toggleQuiet(_: usize) void {
    messages.setQuiet(!messages.quiet);
}

fn toggleNight(_: usize) void {
    night.toggle();
    panels.draw();
}

fn toggleDark(_: usize) void {
    theme.set(!theme.is_dark);
}

fn toggleAwake(_: usize) void {
    bar.stayAwake(!bar.awake());
    panels.draw();
}

fn toggleMute(_: usize) void {
    volume.toggleMute();
}

fn slideVolume(_: usize, to: f32, _: bool) void {
    volume.set(to);
}

fn slideBrightness(_: usize, to: f32, _: bool) void {
    brightness = @max(to, machine.DIMMEST);
    machine.setBrightness(to);
    panels.draw();
}

fn lock(_: usize) void {
    panels.close();
    job.launch(&.{ "/proc/self/exe", "lock" });
}

fn power(_: usize) void {
    const o = panels.where() orelse return;
    panels.close();
    menu.open(o);
}

test "how long the battery lasts" {
    var buf: [48]u8 = undefined;
    try std.testing.expectEqualStrings("4 h 48 min left", batteryText(.{ .minutes = 288 }, null, &buf));
    try std.testing.expectEqualStrings("35 min to full", batteryText(.{ .minutes = 35, .charging = true }, null, &buf));
    try std.testing.expectEqualStrings("Charging to 80%", batteryText(.{ .percent = 50, .minutes = 35, .charging = true }, 80, &buf));
    try std.testing.expectEqualStrings("2 h left", batteryText(.{ .minutes = 120 }, null, &buf));
    try std.testing.expectEqualStrings("Plugged in", batteryText(.{ .percent = 80, .plugged = true }, 80, &buf));
    try std.testing.expectEqualStrings("On battery", batteryText(.{}, null, &buf));
}
