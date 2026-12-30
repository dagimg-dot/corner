//! One slim bar per output, floating like a window. The person's settings say
//! which pieces it has and where.
//! Laid out in logical points and drawn at the output's scale.
const std = @import("std");
const wl = @import("platform").wl;
const canvas = @import("draw").canvas;
const Color = canvas.Color;
const Rect = canvas.Rect;
const text = @import("draw").text;
const Icon = text.Icon;
const config = @import("platform").config;
const Piece = config.Piece;
const globals = @import("platform").globals;
const surface = @import("draw").surface;
const Surface = surface.Surface;
const Pen = surface.Pen;
const Spring = @import("draw").spring.Spring;
const theme = @import("draw").theme;
const pics = @import("draw").pics;
const loop = @import("platform").loop;
const niri = @import("services").niri;
const mpris = @import("services").mpris;
const messages = @import("services").messages;
const clock = @import("services").clock;
const machine = @import("services").machine;
const volume = @import("services").volume;
const network = @import("services").network;
const bluetooth = @import("services").bluetooth;
const panels = @import("panels.zig");
const apps = @import("panels/tray.zig");
const tray = @import("services").tray;

const gpa = std.heap.c_allocator;

// ---- look (logical points) ----

/// The gap and corners niri gives windows (`gaps`, `geometry-corner-radius`).
pub const GAP = 4;
const CORNER: f32 = 2;
const BAR_H = 26;
/// The surface covers the gap too, so the screen's very edge is clickable.
pub const SURFACE_H = GAP + BAR_H;
const MID: f32 = GAP + BAR_H / 2;
const EDGE: f32 = GAP + 3;
/// The bell is narrower than its place, so it ends as far from the corner as the clock starts.
const RIGHT: f32 = EDGE - 1;
/// Space inside a clickable piece, left and right of its content.
const PAD = 8;
const ITEM_H: f32 = 20;
const RADIUS: f32 = 5;

const TEXT = 12.5;
const ICON = 15;
/// A piece with only an icon.
const ONE: f32 = ICON + 2 * PAD;
/// Between the pieces on the left and in the middle.
const SIDE_GAP: f32 = 4;
const MUSIC_MAX: f32 = 260;
/// The song's cover with the ring around it, and what's between that and its name.
const RECORD: f32 = 20;
const RECORD_GAP: f32 = 8;
/// The battery with its tip, and with a bolt in the tip's place.
const BATTERY: f32 = 30;
const BATTERY_CHARGING: f32 = 37;
/// An icon with its level.
const METER: f32 = ICON + 4 + 4;
const METER_GAP: f32 = 10;
/// Pieces that make one button stand this much closer.
const SNUG: f32 = 4;

const WS: f32 = 20;
const WS_ON: f32 = 30;
const WS_GAP: f32 = 4;
const MAX_WS = 24;

const VOLUME_STEP: f32 = 0.02;
/// One notch of a wheel.
const SCROLL_STEP: f32 = 45;

var bars: std.ArrayList(*Bar) = .empty;

pub fn start() !void {
    try loop.every(3, follow);
}

/// Moves the ring around the cover on, which nothing else tells us to.
fn follow() void {
    const player = mpris.current() orelse return;
    if (player.status == .playing and player.length_us > 0 and config.now.has(.music)) draw();
}

/// Puts a bar on an output that has none yet.
pub fn ensure(o: *globals.Output) void {
    for (bars.items) |b| if (b.on.output == o) return b.on.draw(); // its scale may be new
    if (o.name_len == 0) return;
    const b = Bar.create(o) catch |err| return std.log.err("bar on {s}: {t}", .{ o.nameText(), err });
    bars.append(gpa, b) catch b.destroy();
}

pub fn remove(o: *globals.Output) void {
    for (bars.items, 0..) |b, i| if (b.on.output == o) {
        const stay = awake();
        _ = bars.swapRemove(i);
        if (stay) stayAwake(true); // on another bar, before this one goes
        return b.destroy();
    };
}

pub fn draw() void {
    for (bars.items) |b| b.on.draw();
}

fn barOn(o: *globals.Output) ?*Bar {
    for (bars.items) |b| if (b.on.output == o) return b;
    return null;
}

/// The middle of the button that opens `kind`, on the bar of this output.
pub fn middleOf(kind: panels.Kind, o: *globals.Output) ?f32 {
    const b = barOn(o) orelse return null;
    const at = switch (kind) {
        inline else => |k| b.on.middleOf(opener(k)),
    };
    if (at == null and kind == .music) return b.no_song;

    return b.buttonMiddle(at orelse return null);
}

/// How wide an output is, in points. Null while it has no bar.
pub fn widthOn(o: *globals.Output) ?f32 {
    const b = barOn(o) orelse return null;
    return if (b.on.w > 0) @floatFromInt(b.on.w) else null;
}

/// The buffer pixels in a point, on this output.
pub fn scaleOf(o: *globals.Output) f32 {
    return if (barOn(o)) |b| b.on.scale() else @floatFromInt(o.scale);
}

// ---- staying awake: the bar is the one surface that is always there ----

var inhibitor: ?*wl.Proxy = null;

pub fn awake() bool {
    return inhibitor != null;
}

pub fn stayAwake(on: bool) void {
    if (inhibitor) |i| wl.destroy(i, 0);
    inhibitor = null;
    const mgr = globals.idle_mgr orelse return;
    if (on and bars.items.len > 0) inhibitor = wl.idleInhibit(mgr, bars.items[0].on.proxy);
}

const Bar = struct {
    on: Surface,
    ws_w: [MAX_WS]Spring = @splat(.at(WS)),
    /// Where the music piece would stand while there is no song to show.
    no_song: ?f32 = null,
    /// Scroll distance not yet turned into volume steps.
    scrolled: f32 = 0,
    /// How far the bell has turned into the bubble that counts new messages,
    /// and the count, which stays while the bubble fades.
    bubble: Spring = .amount,
    new: usize = 0,
    /// Where each button for the quick panel starts and ends.
    buttons: [4][2]f32 = undefined,
    button_count: usize = 0,
    /// The song's cover, in the size this screen needs.
    cover: pics.Held = .{},

    const view: surface.View = .{ .paint = paint, .step = step, .scroll = scroll, .closed = closed };

    fn create(output: *globals.Output) !*Bar {
        const self = try gpa.create(Bar);
        errdefer gpa.destroy(self);
        self.* = .{ .on = undefined };
        try self.on.init(&view, .{
            .name = "corner",
            .output = output,
            .anchor = wl.ANCHOR_TOP | wl.ANCHOR_LEFT | wl.ANCHOR_RIGHT,
            .w = 0,
            .h = SURFACE_H,
            .zone = SURFACE_H,
        });
        return self;
    }

    fn destroy(self: *Bar) void {
        self.cover.forget();
        self.on.deinit();
        gpa.destroy(self);
    }

    fn of(s: *Surface) *Bar {
        return @fieldParentPtr("on", s);
    }

    fn closed(s: *Surface) void {
        remove(s.output);
    }

    fn step(s: *Surface, dt: f32) bool {
        var moving = of(s).bubble.step(dt);
        for (&of(s).ws_w) |*w| if (w.step(dt)) {
            moving = true;
        };
        return moving;
    }

    // ---- layout + paint ----

    fn workspaces(self: *const Bar, out: *[MAX_WS]niri.Workspace) []niri.Workspace {
        var n: usize = 0;
        for (niri.workspaces()) |w| {
            if (n == MAX_WS) break;
            if (std.mem.eql(u8, w.outputName(), self.on.output.nameText())) {
                out[n] = w;
                n += 1;
            }
        }
        return out[0..n];
    }

    /// Makes `x`..`x + w` react to the pointer, lit up while it's there.
    fn item(self: *Bar, p: Pen, x: f32, w: f32, hit: surface.Hit) void {
        if (self.react(p, x, w, hit)) light(p, x, w);
    }

    fn light(p: Pen, x: f32, w: f32) void {
        p.box(.{ .x = x, .y = MID - ITEM_H / 2, .w = w, .h = ITEM_H }, RADIUS, theme.now().hover);
    }

    /// Returns whether the pointer is there.
    fn react(self: *Bar, p: Pen, x: f32, w: f32, hit: surface.Hit) bool {
        const all: f32 = @floatFromInt(self.on.w);
        // The corners of the screen belong to the first and last piece.
        const from = if (x <= EDGE) 0 else x;
        const to = if (x + w >= all - EDGE - 0.1) all else x + w;

        var h = hit;
        if (h.arg == 0) h.arg = @intFromPtr(self);
        return p.hit(.{ .x = from, .y = 0, .w = to - from, .h = SURFACE_H }, h);
    }

    /// The middle of the button for the quick panel that `x` is on, else `x`.
    fn buttonMiddle(self: *const Bar, x: f32) f32 {
        for (self.buttons[0..self.button_count]) |b| if (x >= b[0] and x < b[1]) return (b[0] + b[1]) / 2;
        return x;
    }

    fn paint(s: *Surface, p: Pen) void {
        const self = of(s);
        p.box(.{ .x = GAP, .y = GAP, .w = @as(f32, @floatFromInt(s.w)) - 2 * GAP, .h = BAR_H }, CORNER, theme.now().surface);

        const all: f32 = @floatFromInt(s.w);
        const left = self.measure(p, config.now.left, SIDE_GAP);
        const center = self.measure(p, config.now.center, SIDE_GAP);
        const right = self.measure(p, config.now.right, 0);

        self.button_count = 0;
        self.no_song = null;
        self.paintSide(p, &left, EDGE);
        self.paintSide(p, &right, all - RIGHT - right.total);
        // In the middle, unless a long side needs the room.
        self.paintSide(p, &center, @max(@min((all - center.total) / 2, all - RIGHT - right.total - SIDE_GAP - center.total), EDGE + left.total + SIDE_GAP));
    }

    /// The pieces of the left, the middle or the right.
    const Side = struct {
        pieces: []const Piece,
        gap: f32,
        /// 0 for one that has nothing to show.
        w: [std.enums.values(Piece).len]f32 = undefined,
        total: f32 = 0,
    };

    fn measure(self: *Bar, p: Pen, pieces: []const Piece, gap: f32) Side {
        var side: Side = .{ .pieces = pieces, .gap = gap };
        var last: ?Piece = null;
        for (pieces, 0..) |piece, i| {
            side.w[i] = self.widthOf(p, piece);
            if (side.w[i] == 0) continue;
            side.total += side.w[i] + if (last) |l| gapBetween(l, piece, gap) else 0;
            last = piece;
        }
        return side;
    }

    fn gapBetween(a: Piece, b: Piece, gap: f32) f32 {
        return if (opensQuick(a) and opensQuick(b)) gap - SNUG else gap;
    }

    fn paintSide(self: *Bar, p: Pen, side: *const Side, from: f32) void {
        var x = from;
        var last: ?Piece = null;
        for (side.pieces, 0..) |piece, i| {
            if (side.w[i] == 0) {
                if (piece == .music) self.no_song = x;
                continue;
            }

            if (last) |l| x += gapBetween(l, piece, side.gap);
            if (opensQuick(piece) and (last == null or !opensQuick(last.?))) self.paintButton(p, side, i, x);
            self.paintPiece(p, piece, x, side.w[i]);
            x += side.w[i];
            last = piece;
        }
    }

    /// The one button under the pieces that open the quick panel: those from
    /// `first` on that stand together. A right click still knows which is which.
    fn paintButton(self: *Bar, p: Pen, side: *const Side, first: usize, from: f32) void {
        var x = from;
        var end = from;
        var over = false;
        for (side.pieces[first..], side.w[first..side.pieces.len]) |piece, w| {
            if (w == 0) continue;
            if (!opensQuick(piece)) break;
            const right = switch (piece) {
                .bluetooth => opener(.bluetooth),
                .wifi => opener(.wifi),
                .sound => opener(.sound),
                else => opener(.battery),
            };
            if (self.react(p, x, w, .{ .click = opener(.quick), .right = right })) over = true;
            end = x + w;
            x = end + side.gap - SNUG;
        }
        if (over) light(p, from, end - from);
        self.buttons[self.button_count] = .{ from, end };
        self.button_count += 1;
    }

    fn widthOf(self: *Bar, p: Pen, piece: Piece) f32 {
        var buf: [300]u8 = undefined;
        return switch (piece) {
            .clock => clockWidth(p),
            .music => if (song(&buf)) |s| 2 * PAD + RECORD + RECORD_GAP + @min(p.width(.text, TEXT, s), MUSIC_MAX) else 0,
            .workspaces => self.workspacesWidth(),
            .pinned => if (apps.pinned() != null) ONE else 0,
            .tray, .wifi => ONE,
            .system => 2 * PAD + 2 * METER + METER_GAP,
            .bluetooth => if (bluetooth.on) ONE else 0,
            .sound => if (volume.state.ready) ONE else 0,
            .battery => if (machine.battery.present) 2 * PAD + (if (machine.battery.charging or machine.battery.plugged) BATTERY_CHARGING else BATTERY) else 0,
            .messages => ONE,
        };
    }

    fn paintPiece(self: *Bar, p: Pen, piece: Piece, x: f32, w: f32) void {
        const t = theme.now();
        const middle = x + PAD + ICON / 2;
        var buf: [300]u8 = undefined;

        switch (piece) {
            .clock => {
                self.item(p, x, w, .{ .click = opener(.calendar) });
                paintClock(p, x + PAD);
            },
            .music => {
                self.item(p, x, w, .{ .click = opener(.music), .right = mpris.playPause });
                const player = mpris.current() orelse return;
                paintRecord(p, x + PAD, player, &self.cover);
                _ = p.writeFit(.text, TEXT, x + PAD + RECORD + RECORD_GAP, MID, MUSIC_MAX, song(&buf) orelse "", if (player.status == .playing) t.on else t.muted);
            },
            .workspaces => self.paintWorkspaces(p, x),
            .pinned => {
                self.item(p, x, w, .{ .click = openPinned, .right = opener(.pinned) });
                if (apps.pinned()) |app| apps.paintIcon(p, app, 16, middle, MID);
            },
            .tray => {
                self.item(p, x, w, .{ .click = opener(.tray) });
                p.icon(.chevron_down, ICON, middle, MID, t.muted);
            },
            .system => {
                self.item(p, x, w, .{ .click = opener(.system) });
                paintMeters(p, x + PAD);
            },
            .bluetooth => {
                p.icon(.bluetooth, ICON, middle, MID, if (bluetooth.connected()) t.primary else t.on);
            },
            .wifi => {
                const signal = network.signal orelse 0;
                const icon: Icon = if (network.signal == null) .wifi_off else if (signal < 0.35) .wifi_1 else if (signal < 0.65) .wifi_2 else .wifi;
                p.icon(icon, ICON, middle, MID, if (network.signal == null) t.muted else t.on);
            },
            .sound => {
                const sound = volume.state;
                const icon: Icon = if (sound.muted) .volume_off else if (sound.level < 0.01) .volume_none else if (sound.level < 0.5) .volume_low else .volume;
                p.icon(icon, ICON, middle, MID, if (sound.muted) t.muted else t.on);
            },
            .battery => paintBattery(p, x + PAD),
            .messages => {
                self.item(p, x, w, .{ .click = opener(.notes), .right = toggleQuiet });
                self.paintBell(p, middle);
            },
        }
    }

    /// The bell, or a bubble with how many messages are new. Both take the same
    /// room, so nothing in the bar moves when they're read.
    fn paintBell(self: *Bar, p: Pen, middle: f32) void {
        const t = theme.now();
        const new = messages.unread();
        if (new > 0) self.new = new;
        self.bubble.target = if (new > 0) 1 else 0;

        const shown = std.math.clamp(self.bubble.x, 0, 1);
        if (shown < 1) p.icon(if (messages.quiet) .bell_off else .bell, ICON, middle, MID, t.on.alpha(1 - shown));
        if (shown == 0) return;

        // On whole pixels, like the battery.
        const body: Rect = .{ .x = p.snap(middle - 9), .y = p.snap(MID - 7.5), .w = p.snap(18), .h = p.snap(13) };
        const col = (if (messages.quiet) t.on.alpha(0.3) else t.primary).alpha(shown);
        p.box(body, 4, col);

        // The tail, a row of pixels at a time: each a little shorter.
        const rows = @round(3 * p.s);
        var i: f32 = 0;
        while (i < rows) : (i += 1) {
            p.box(.{ .x = body.x + p.snap(4), .y = body.y + body.h + i / p.s, .w = 3.5 * (1 - (i + 0.5) / rows), .h = 1 / p.s }, 0, col);
        }

        // The list keeps 50 messages, so two digits are enough.
        var buf: [3]u8 = undefined;
        const count = std.fmt.bufPrint(&buf, "{d}", .{self.new}) catch "";
        p.writeMid(.semibold, 10.5, body.x + body.w / 2, body.y + body.h / 2, count, (if (messages.quiet) t.on else t.on_primary).alpha(shown));
    }

    fn workspacesWidth(self: *Bar) f32 {
        var buf: [MAX_WS]niri.Workspace = undefined;
        var total: f32 = 0;
        for (self.workspaces(&buf), 0..) |w, i| {
            self.ws_w[i].target = if (w.active) WS_ON else WS;
            total += self.ws_w[i].x + WS_GAP;
        }
        return @max(total - WS_GAP, 0);
    }

    fn paintWorkspaces(self: *Bar, p: Pen, from: f32) void {
        const t = theme.now();
        var buf: [MAX_WS]niri.Workspace = undefined;
        var x = from;
        for (self.workspaces(&buf), 0..) |w, i| {
            const width = self.ws_w[i].x;
            self.item(p, x, width, .{ .click = focusWorkspace, .arg = w.id });

            // How far this one is on its way to being the active one.
            const k = std.math.clamp((width - WS) / (WS_ON - WS), 0, 1);
            const idle = t.hover.alpha(if (w.occupied) 1 else 0);
            p.box(.{ .x = x, .y = MID - 9, .w = width, .h = 18 }, RADIUS, idle.mix(t.primary, k));

            var num_buf: [10]u8 = undefined;
            const num = std.fmt.bufPrint(&num_buf, "{d}", .{w.idx}) catch "";
            p.writeMid(.semibold, 12, x + width / 2, MID, num, (if (w.occupied) t.on else t.muted).mix(t.on_primary, k));
            x += width + WS_GAP;
        }
    }

    /// Scrolling over the speaker changes the volume.
    fn scroll(s: *Surface, amount: f32) void {
        const self = of(s);
        const hovered = s.hovered orelse return;
        if (hovered.right != opener(.sound)) return;

        self.scrolled += amount;
        while (@abs(self.scrolled) >= SCROLL_STEP) {
            const dir: f32 = if (self.scrolled > 0) -1 else 1;
            volume.set(volume.state.level + dir * VOLUME_STEP);
            self.scrolled += dir * SCROLL_STEP;
        }
    }
};

/// The pieces that open the quick panel.
fn opensQuick(piece: Piece) bool {
    return switch (piece) {
        .bluetooth, .wifi, .sound, .battery => true,
        else => false,
    };
}

// ---- what the pieces say ----

const CLOCK_GAP: f32 = 10;

const ClockPart = struct { text.Face, []const u8, Color };

/// The time and both dates.
fn clockParts(bufs: *[3][32]u8) [3]ClockPart {
    const t = theme.now();
    const eth = clock.now.ethiopian();
    return .{
        .{ .semibold, clock.now.time(&bufs[0]), t.on },
        .{ .text, clock.now.format("%a, %b %-d", &bufs[1]), t.muted },
        .{ .text, std.fmt.bufPrint(&bufs[2], "{s} {d}", .{ eth.month, eth.day }) catch "", t.secondary },
    };
}

fn clockWidth(p: Pen) f32 {
    var bufs: [3][32]u8 = undefined;
    var w: f32 = 2 * PAD - CLOCK_GAP;
    for (clockParts(&bufs)) |part| w += p.width(part[0], TEXT, part[1]) + CLOCK_GAP;
    return w;
}

fn paintClock(p: Pen, from: f32) void {
    var bufs: [3][32]u8 = undefined;
    var x = from;
    for (clockParts(&bufs)) |part| x = p.write(part[0], TEXT, x, MID, part[1], part[2]) + CLOCK_GAP;
}

/// The song and who plays it; null when nothing is on.
fn song(buf: []u8) ?[]const u8 {
    const player = mpris.current() orelse return null;
    if (player.status == .stopped or player.title.len == 0) return null;
    if (player.artist.len == 0) return player.title.text();
    return std.fmt.bufPrint(buf, "{s} – {s}", .{ player.title.text(), player.artist.text() }) catch player.title.text();
}

/// The song's cover in a circle, with how far it is around it. Paused, it dims
/// under the sign for that.
fn paintRecord(p: Pen, x: f32, player: *const mpris.Player, cover: *pics.Held) void {
    const t = theme.now();
    const cx = p.snap(x + RECORD / 2);
    const cy = p.snap(MID);
    const paused = player.status != .playing;
    const side = RECORD - 5;
    const disc: Rect = .{ .x = cx - side / 2, .y = cy - side / 2, .w = side, .h = side };

    const pic = cover.follow(player.art.text(), @intFromFloat(@round(side * p.s)));
    const fade = p.cv.fade;
    if (paused) p.cv.fade = fade * 0.35;
    if (pic) |px| p.image(px, disc, side / 2) else p.box(disc, side / 2, t.hover);
    p.cv.fade = fade;
    if (paused) p.icon(.pause, 11, cx, cy, t.on) else if (pic == null) p.icon(.music, 10, cx, cy, t.primary);

    const radius = (RECORD - 1.75) / 2;
    p.ring(cx, cy, radius, 1.75, 1, t.hover);
    p.ring(cx, cy, radius, 1.75, player.share(), if (paused) t.muted else t.primary);
}

/// How full the battery is: a number on a body that fills up, in two strengths of one colour.
fn paintBattery(p: Pen, x: f32) void {
    const t = theme.now();
    const bat = machine.battery;
    const low = bat.percent <= 15 and !bat.charging and !bat.plugged;
    const col = if (bat.charging) t.green else if (low) t.red else t.on;

    // On whole pixels, or the number sits unevenly in the body.
    const body: Rect = .{ .x = p.snap(x), .y = p.snap(MID - 7.5), .w = p.snap(27), .h = p.snap(15) };
    const level = @as(f32, @floatFromInt(bat.percent)) / 100;
    p.box(body, 4, col.alpha(0.16));
    const before = p.clip(.{ .x = body.x, .y = body.y, .w = p.snap(body.w * level), .h = body.h });
    p.box(body, 4, col.alpha(0.3));
    p.unclip(before);

    var buf: [3]u8 = undefined;
    p.writeMid(.semibold, 11, body.x + body.w / 2, body.y + body.h / 2, std.fmt.bufPrint(&buf, "{d}", .{bat.percent}) catch "", t.on);

    if (bat.charging) p.icon(.bolt, 12, x + 32, MID, col) else if (bat.plugged) p.icon(.plug, 12, x + 32, MID, t.muted) else p.box(.{ .x = body.x + body.w + p.snap(1), .y = MID - 2.4, .w = p.snap(1.7), .h = 4.8 }, 0.85, col.alpha(0.42));
}

/// How full the memory is and how busy the processor.
fn paintMeters(p: Pen, from: f32) void {
    const t = theme.now();
    var x = from;
    for ([_]Icon{ .memory, .cpu }, [_]u8{ machine.load.memory, machine.load.cpu }) |icon, percent| {
        const h = @max(14 * @as(f32, @floatFromInt(percent)) / 100, 1.5);
        p.icon(icon, ICON, x + ICON / 2, MID, t.muted);
        p.box(.{ .x = x + ICON + 4, .y = MID - 7, .w = 4, .h = 14 }, 2, t.hover);
        p.box(.{ .x = x + ICON + 4, .y = MID + 7 - h, .w = 4, .h = h }, 2, if (percent >= 90) t.red else t.secondary);
        x += METER + METER_GAP;
    }
}

// ---- what the pieces do ----

/// Opens or closes a panel under the bar that `arg` points to.
fn opener(comptime kind: panels.Kind) *const fn (usize) void {
    return struct {
        fn f(arg: usize) void {
            const b: *Bar = @ptrFromInt(arg);
            const under = if (b.on.middleUnder()) |x| b.buttonMiddle(x) else null;
            panels.toggle(kind, b.on.output, under);
        }
    }.f;
}

fn focusWorkspace(id: usize) void {
    niri.focusWorkspace(id);
}

fn toggleQuiet(_: usize) void {
    messages.setQuiet(!messages.quiet);
}

fn openPinned(_: usize) void {
    tray.activate(apps.pinned() orelse return);
}
