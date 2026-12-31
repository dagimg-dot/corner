//! One layer-shell surface: two shared-memory buffers, sharp at fractional
//! scales, drawn again only when something asks for it. What it shows comes
//! from a `View`. The view draws with a `Pen` and says there which parts react
//! to the pointer.
const std = @import("std");
const c = @import("platform").c;
const wl = @import("platform").wl;
const canvas = @import("canvas.zig");
const Canvas = canvas.Canvas;
const Color = canvas.Color;
pub const Rect = canvas.Rect;
const text = @import("text.zig");
const Key = @import("platform").keyboard.Key;
const globals = @import("platform").globals;

const log = std.log.scoped(.surface);

/// The surfaces under the pointer and with the keyboard; `input.zig` keeps them.
pub var pointer_on: ?*Surface = null;
pub var keyboard_on: ?*Surface = null;

/// The pointer's shape, and the serial that allows changing it.
pub var cursor: ?*wl.Proxy = null;
var cursor_serial: u32 = 0;
var cursor_shape: u32 = 0;

pub fn pointerEntered(serial: u32) void {
    cursor_serial = serial;
    cursor_shape = 0;
}

fn setCursor(shape: u32) void {
    if (cursor_shape == shape) return;
    cursor_shape = shape;
    if (cursor) |d| wl.cursorShapeSet(d, cursor_serial, shape);
}

/// What a surface does. Only `paint` is needed.
pub const View = struct {
    paint: *const fn (*Surface, Pen) void,
    /// Moves everything on by some seconds; true while it isn't there yet.
    step: *const fn (*Surface, f32) bool = still,
    scroll: ?*const fn (*Surface, f32) void = null,
    key: ?*const fn (*Surface, Key) void = null,
    /// The keyboard went to something else.
    unfocused: ?*const fn (*Surface) void = null,
    /// The compositor took it away. Destroy it here.
    closed: *const fn (*Surface) void,

    fn still(_: *Surface, _: f32) bool {
        return false;
    }
};

/// A part that reacts to the pointer. Stays the same part when drawn again if
/// its functions and `arg` are the same.
pub const Hit = struct {
    click: ?*const fn (arg: usize) void = null,
    right: ?*const fn (arg: usize) void = null,
    /// A slider: called with 0 to 1 while dragged, and with `done` at the end.
    slide: ?*const fn (arg: usize, to: f32, done: bool) void = null,
    /// For a slider that is a ring around the middle: the radius of what's inside it.
    ring: f32 = 0,
    arg: usize = 0,
};

const Area = struct {
    r: Rect,
    hit: Hit,

    fn contains(a: Area, x: f32, y: f32) bool {
        if (!a.r.contains(x, y)) return false;
        if (a.hit.ring == 0) return true;
        const far = std.math.hypot(x - a.r.x - a.r.w / 2, y - a.r.y - a.r.h / 2);
        return far >= a.hit.ring and far <= a.r.w / 2;
    }

    /// What a slider says when it's held at `p`; `last` is what it said before.
    fn at(a: Area, p: [2]f32, last: ?f32) f32 {
        if (a.hit.ring == 0) return std.math.clamp((p[0] - a.r.x - KNOB) / (a.r.w - 2 * KNOB), 0, 1);

        const to = canvas.turnOf(p[0] - a.r.x - a.r.w / 2, p[1] - a.r.y - a.r.h / 2);
        // Past the top it stays at the end it came to.
        const before = last orelse return to;
        return if (@abs(to - before) < 0.5) to else @round(before);
    }
};

pub const Options = struct {
    name: [*:0]const u8,
    output: *globals.Output,
    layer: wl.Layer = .top,
    anchor: u32,
    /// In logical points; 0 stretches between two anchored edges.
    w: u32,
    h: u32,
    /// Top, right, bottom, left.
    margin: [4]i32 = .{ 0, 0, 0, 0 },
    /// Room kept free of windows; -1 ignores what others keep.
    zone: i32 = 0,
    /// One colour all over: a single pixel, stretched.
    flat: bool = false,
    keyboard: enum(u32) { none = 0, always = 1, on_click = 2 } = .none,
};

pub const Surface = struct {
    view: *const View,
    output: *globals.Output,
    proxy: *wl.Proxy,
    layer: ?*wl.Proxy = null,
    viewport: ?*wl.Proxy = null,
    frac: ?*wl.Proxy = null,
    scale120: u32 = 0,
    flat: bool = false,
    w: u32 = 0,
    h: u32 = 0,

    buffers: [2]Buffer = .{ .{}, .{} },
    frame_cb: ?*wl.Proxy = null,
    last_frame_ms: u32 = 0,
    moving: bool = false,
    dirty: bool = false,

    areas: [160]Area = undefined,
    area_count: usize = 0,
    pointer: ?[2]f32 = null,
    hovered: ?Hit = null,
    /// The slider being dragged, and where it is.
    dragged: ?Area = null,
    dragged_to: ?f32 = null,
    input: ?[4]i32 = null,

    /// A layer-shell surface. `self` must stay where it is until `deinit`.
    pub fn init(self: *Surface, view: *const View, o: Options) !void {
        const shell = globals.layer_shell orelse return error.NoLayerShell;
        try self.create(view, o.output);
        errdefer self.deinit();

        const layer = wl.getLayerSurface(shell, self.proxy, o.output.proxy, o.layer, o.name) orelse return error.LayerSurface;
        self.layer = layer;
        self.flat = o.flat and self.viewport != null;
        wl.layerSetSize(layer, o.w, o.h);
        wl.layerSetAnchor(layer, o.anchor);
        wl.layerSetExclusiveZone(layer, o.zone);
        wl.layerSetMargin(layer, o.margin[0], o.margin[1], o.margin[2], o.margin[3]);
        wl.layerSetKeyboardInteractivity(layer, @backingInt(o.keyboard));
        wl.listen(layer, &layer_listener, self);
        wl.surfaceCommit(self.proxy);
    }

    /// Only the wl_surface, for a caller that gives it another role (a lock
    /// screen) and passes on the size with `configured`.
    pub fn create(self: *Surface, view: *const View, output: *globals.Output) !void {
        const proxy = wl.createSurface(globals.compositor.?) orelse return error.Surface;
        self.* = .{ .view = view, .output = output, .proxy = proxy };
        for (&self.buffers) |*b| b.owner = self;
        wl.wl_proxy_set_user_data(proxy, self); // finds us from pointer and keyboard events

        if (globals.viewporter) |vp| self.viewport = wl.getViewport(vp, proxy);
        if (globals.frac_mgr) |fm| if (self.viewport != null) {
            self.frac = wl.getFractionalScale(fm, proxy);
            if (self.frac) |f| wl.listen(f, &frac_listener, self);
        };
    }

    /// The compositor gave it a size, in points.
    pub fn configured(self: *Surface, w: u32, h: u32) void {
        self.w = w;
        self.h = h;
        self.draw();
    }

    pub fn deinit(self: *Surface) void {
        if (pointer_on == self) pointer_on = null;
        if (keyboard_on == self) keyboard_on = null;
        if (self.frame_cb) |cb| wl.free(cb);
        for (&self.buffers) |*b| b.release();
        if (self.frac) |f| wl.destroy(f, 0);
        if (self.viewport) |v| wl.destroy(v, 0);
        if (self.layer) |l| wl.layerDestroy(l);
        wl.surfaceDestroy(self.proxy);
    }

    /// Asks for another size; it's drawn when the compositor agrees.
    pub fn resize(self: *Surface, w: u32, h: u32) void {
        wl.layerSetSize(self.layer.?, w, h);
        wl.surfaceCommit(self.proxy);
    }

    /// Only this part (in points) takes clicks from now on.
    pub fn setInput(self: *Surface, r: Rect) void {
        const box = [4]i32{ @intFromFloat(@floor(r.x)), @intFromFloat(@floor(r.y)), @intFromFloat(@ceil(r.w)), @intFromFloat(@ceil(r.h)) };
        if (self.input) |now| if (std.mem.eql(i32, &now, &box)) return;
        self.input = box;
        wl.surfaceSetInput(globals.compositor.?, self.proxy, box[0], box[1], box[2], box[3]);
    }

    /// Buffer pixels in one point.
    pub fn scale(self: *const Surface) f32 {
        if (self.viewport != null and self.scale120 != 0) return @as(f32, @floatFromInt(self.scale120)) / 120;
        return @floatFromInt(self.output.scale);
    }

    /// Draws a frame now, or as soon as the compositor is ready for one.
    pub fn draw(self: *Surface) void {
        if (self.w == 0 or self.h == 0) return; // not configured yet
        self.dirty = true;
        if (self.frame_cb != null) return;

        const s = self.scale();
        const pw: usize = if (self.flat) 1 else @intFromFloat(@round(@as(f32, @floatFromInt(self.w)) * s));
        const ph: usize = if (self.flat) 1 else @intFromFloat(@round(@as(f32, @floatFromInt(self.h)) * s));
        const buf = for (&self.buffers) |*b| {
            if (!b.busy) break b;
        } else return; // both on screen; a release brings us back
        if (buf.w != pw or buf.h != ph) if (!buf.make(pw, ph)) return log.err("can't allocate a {d}x{d} buffer", .{ pw, ph });
        self.dirty = false;

        @memset(buf.px, 0);
        var cv = Canvas.init(buf.px, pw, ph);
        self.area_count = 0;
        self.view.paint(self, .{ .cv = &cv, .s = s, .on = self });

        if (self.flat or (self.viewport != null and self.scale120 != 0)) {
            wl.viewportSetDestination(self.viewport.?, @intCast(self.w), @intCast(self.h));
        } else wl.surfaceSetBufferScale(self.proxy, self.output.scale);
        wl.surfaceAttach(self.proxy, buf.proxy);
        wl.surfaceDamageBuffer(self.proxy, 0, 0, @intCast(pw), @intCast(ph));
        self.frame_cb = wl.surfaceFrame(self.proxy);
        if (self.frame_cb) |cb| wl.listen(cb, &frame_listener, self);
        wl.surfaceCommit(self.proxy);
        buf.busy = true;

        self.findHovered(); // something else may be under a resting pointer now
    }

    fn onFrame(self: *Surface, ms: u32) void {
        // The first frame of a movement has nothing to measure from.
        const dt: f32 = if (!self.moving) 0.008 else @as(f32, @floatFromInt(ms -% self.last_frame_ms)) / 1000;
        self.last_frame_ms = ms;

        const before = self.moving;
        self.moving = self.view.step(self, std.math.clamp(dt, 0.001, 1.0 / 30.0));
        // `before`: the step that arrives moved it too.
        if (before or self.moving or self.dirty) self.draw();
    }

    // ---- pointer ----

    pub fn pointerMoved(self: *Surface, at: ?[2]f32) void {
        self.pointer = at;
        if (self.dragged) |d| {
            if (at) |p| self.slide(d, p, false);
            return;
        }
        self.findHovered();
    }

    fn areaAt(self: *const Surface, p: [2]f32) ?Area {
        var i = self.area_count;
        while (i > 0) {
            i -= 1;
            if (self.areas[i].contains(p[0], p[1])) return self.areas[i];
        }
        return null;
    }

    fn findHovered(self: *Surface) void {
        const p = self.pointer orelse return self.setHovered(null);
        const now = self.areaAt(p);
        setCursor(if (now != null) wl.CURSOR_POINTER else wl.CURSOR_DEFAULT);
        self.setHovered(if (now) |a| a.hit else null);
    }

    fn setHovered(self: *Surface, hit: ?Hit) void {
        if (std.meta.eql(self.hovered, hit)) return;
        self.hovered = hit;
        self.draw();
    }

    /// May destroy the surface: nothing here comes after calling a part.
    pub fn button(self: *Surface, right: bool, down: bool) void {
        if (!down) {
            const d = self.dragged orelse return;
            self.dragged = null;
            return self.slide(d, self.pointer orelse return, true);
        }

        const a = self.areaAt(self.pointer orelse return) orelse return;
        if (right) {
            if (a.hit.right) |f| f(a.hit.arg);
        } else if (a.hit.slide != null) {
            self.dragged = a;
            self.dragged_to = null;
            self.slide(a, self.pointer.?, false);
        } else if (a.hit.click) |f| f(a.hit.arg);
    }

    fn slide(self: *Surface, a: Area, p: [2]f32, done: bool) void {
        const to = a.at(p, self.dragged_to);
        self.dragged_to = to;
        a.hit.slide.?(a.hit.arg, to, done);
    }

    /// The middle of the part under the pointer.
    pub fn middleUnder(self: *const Surface) ?f32 {
        const a = self.areaAt(self.pointer orelse return null) orelse return null;
        return a.r.x + a.r.w / 2;
    }

    /// The middle of the part that opens `click`, for a panel to hang under. One
    /// that does it with a right click only counts when no other does.
    pub fn middleOf(self: *const Surface, click: *const fn (usize) void) ?f32 {
        const areas = self.areas[0..self.area_count];
        for (areas) |a| if (a.hit.click == click) return a.r.x + a.r.w / 2;
        for (areas) |a| if (a.hit.right == click) return a.r.x + a.r.w / 2;
        return null;
    }
};

/// Half of a slider's handle: its middle stops this far from the ends.
pub const KNOB: f32 = 7;

/// Draws on a surface in points, from where it stands. Copies can stand
/// elsewhere: `pen.at(10, 20)`.
pub const Pen = struct {
    cv: *Canvas,
    s: f32,
    on: *Surface,
    x: f32 = 0,
    y: f32 = 0,

    pub fn at(p: Pen, dx: f32, dy: f32) Pen {
        var q = p;
        q.x += dx;
        q.y += dy;
        return q;
    }

    /// Points to buffer pixels.
    pub fn px(p: Pen, r: Rect) Rect {
        return .{ .x = (r.x + p.x) * p.s, .y = (r.y + p.y) * p.s, .w = r.w * p.s, .h = r.h * p.s };
    }

    /// The nearest whole pixel.
    pub fn snap(p: Pen, v: f32) f32 {
        return @round(v * p.s) / p.s;
    }

    /// Keeps the drawing and the clicks inside `r`, until `unclip` with what this returns.
    pub fn clip(p: Pen, r: Rect) [4]f32 {
        const before = p.cv.clip;
        const b = p.px(r);
        p.cv.clip = .{ @max(before[0], @floor(b.x)), @max(before[1], @floor(b.y)), @min(before[2], @ceil(b.x + b.w)), @min(before[3], @ceil(b.y + b.h)) };
        return before;
    }

    pub fn unclip(p: Pen, before: [4]f32) void {
        p.cv.clip = before;
    }

    /// How much of what ends at `y` lies below `shown`, a clip: `p.cv.clip`, or
    /// what `clip` returned for the one around it. Negative is room to spare.
    pub fn below(p: Pen, shown: [4]f32, y: f32) f32 {
        return y - (shown[3] / p.s - p.y);
    }

    pub fn box(p: Pen, r: Rect, radius: f32, col: Color) void {
        p.cv.fillRect(p.px(r), radius * p.s, col);
    }

    pub fn image(p: Pen, pic: canvas.Picture, r: Rect, radius: f32) void {
        p.cv.image(pic, p.px(r), radius * p.s);
    }

    /// The first `share` of a circle around (cx, cy), clockwise from the top.
    pub fn ring(p: Pen, cx: f32, cy: f32, radius: f32, w: f32, share: f32, col: Color) void {
        p.cv.ring((p.x + cx) * p.s, (p.y + cy) * p.s, radius * p.s, w * p.s, share, col);
    }

    /// The part of `r` that is inside `in` and outside `out`.
    pub fn cut(p: Pen, r: Rect, in: ?canvas.Circle, out: ?canvas.Circle, col: Color) void {
        p.cv.cut(p.px(r), if (in) |a| p.circle(a) else null, if (out) |b| p.circle(b) else null, col);
    }

    fn circle(p: Pen, o: canvas.Circle) canvas.Circle {
        return .{ .x = (p.x + o.x) * p.s, .y = (p.y + o.y) * p.s, .r = o.r * p.s };
    }

    pub fn width(p: Pen, face: text.Face, size: f32, str: []const u8) f32 {
        return text.fonts.width(face, size * p.s, str, true) / p.s;
    }

    /// Where the visible part of `str` starts and ends.
    pub fn ink(p: Pen, face: text.Face, size: f32, str: []const u8) [2]f32 {
        const edges = text.fonts.ink(face, size * p.s, str, true);
        return .{ edges[0] / p.s, edges[1] / p.s };
    }

    /// Text from `x`, its capitals centered on `cy`. Returns where it ends.
    pub fn write(p: Pen, face: text.Face, size: f32, x: f32, cy: f32, str: []const u8, col: Color) f32 {
        return text.fonts.drawMid(p.cv, face, size * p.s, (p.x + x) * p.s, (p.y + cy) * p.s, str, col, true) / p.s - p.x;
    }

    /// Text whose last letter ends exactly at `right`.
    pub fn writeEnd(p: Pen, face: text.Face, size: f32, right: f32, cy: f32, str: []const u8, col: Color) void {
        _ = p.write(face, size, right - p.ink(face, size, str)[1], cy, str, col);
    }

    pub fn writeMid(p: Pen, face: text.Face, size: f32, cx: f32, cy: f32, str: []const u8, col: Color) void {
        const seen = p.ink(face, size, str);
        _ = p.write(face, size, cx - (seen[0] + seen[1]) / 2, cy, str, col);
    }

    /// Centered text, cut with "…" when it's wider than `max`.
    pub fn writeMidFit(p: Pen, face: text.Face, size: f32, cx: f32, cy: f32, max: f32, str: []const u8, col: Color) void {
        var buf: [320]u8 = undefined;
        p.writeMid(face, size, cx, cy, text.fonts.fit(face, size * p.s, str, max * p.s, &buf), col);
    }

    /// Text cut with "…" when it's wider than `max`.
    pub fn writeFit(p: Pen, face: text.Face, size: f32, x: f32, cy: f32, max: f32, str: []const u8, col: Color) f32 {
        var buf: [320]u8 = undefined;
        return p.write(face, size, x, cy, text.fonts.fit(face, size * p.s, str, max * p.s, &buf), col);
    }

    /// An icon `size` wide with its middle at (cx, cy).
    pub fn icon(p: Pen, which: text.Icon, size: f32, cx: f32, cy: f32, col: Color) void {
        text.fonts.icon(p.cv, which, size * p.s, (p.x + cx - size / 2) * p.s, (p.y + cy) * p.s, col);
    }

    /// Where the middle of an icon goes for its visible part to start, or end, at `x`.
    pub fn iconFrom(p: Pen, which: text.Icon, size: f32, x: f32) f32 {
        return x + size / 2 - text.fonts.iconInk(which, size * p.s)[0] / p.s;
    }

    pub fn iconTo(p: Pen, which: text.Icon, size: f32, x: f32) f32 {
        return x + size / 2 - text.fonts.iconInk(which, size * p.s)[1] / p.s;
    }

    /// Makes `r` react to the pointer. Returns whether the pointer is on it.
    pub fn hit(p: Pen, r: Rect, h: Hit) bool {
        const b = p.px(r);
        const x0 = @max(b.x, p.cv.clip[0]) / p.s;
        const y0 = @max(b.y, p.cv.clip[1]) / p.s;
        const x1 = @min(b.x + b.w, p.cv.clip[2]) / p.s;
        const y1 = @min(b.y + b.h, p.cv.clip[3]) / p.s;
        const f = p.on;
        if (x1 <= x0 or y1 <= y0 or f.area_count == f.areas.len) return false;

        f.areas[f.area_count] = .{ .r = .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 }, .hit = h };
        f.area_count += 1;
        return std.meta.eql(f.hovered, h);
    }
};

const Buffer = struct {
    proxy: ?*wl.Proxy = null,
    px: []u32 = &.{},
    w: usize = 0,
    h: usize = 0,
    busy: bool = false,
    owner: *Surface = undefined,

    fn release(self: *Buffer) void {
        if (self.proxy) |p| wl.bufferDestroy(p);
        if (self.px.len > 0) _ = c.munmap(self.px.ptr, self.px.len * 4);
        self.* = .{ .owner = self.owner };
    }

    fn make(self: *Buffer, w: usize, h: usize) bool {
        self.release();
        const len = w * h * 4;
        const fd = c.memfd_create("corner", c.MFD_CLOEXEC);
        if (fd < 0) return false;
        defer _ = c.close(fd);
        if (c.ftruncate(fd, @intCast(len)) != 0) return false;
        const addr = c.mmap(null, len, c.PROT_READ | c.PROT_WRITE, c.MAP_SHARED, fd, 0);
        if (addr == std.math.maxInt(usize)) return false;
        const ptr: [*]u32 = @ptrFromInt(addr);
        self.px = ptr[0 .. w * h];

        const pool = wl.shmCreatePool(globals.shm.?, fd, @intCast(len)) orelse return false;
        defer wl.poolDestroy(pool);
        self.proxy = wl.poolCreateBuffer(pool, 0, @intCast(w), @intCast(h), @intCast(w * 4), wl.SHM_FORMAT_ARGB8888) orelse return false;
        wl.listen(self.proxy.?, &buffer_listener, self);
        self.w = w;
        self.h = h;
        return true;
    }
};

// ---- listeners ----

fn of(data: ?*anyopaque) *Surface {
    return @ptrCast(@alignCast(data.?));
}

fn onConfigure(data: ?*anyopaque, ls: *wl.Proxy, serial: u32, w: u32, h: u32) callconv(.c) void {
    wl.layerAckConfigure(ls, serial);
    of(data).configured(w, h);
}

fn onClosed(data: ?*anyopaque, _: *wl.Proxy) callconv(.c) void {
    of(data).view.closed(of(data));
}

fn onFrameDone(data: ?*anyopaque, cb: *wl.Proxy, ms: u32) callconv(.c) void {
    wl.free(cb);
    of(data).frame_cb = null;
    of(data).onFrame(ms);
}

fn onRelease(data: ?*anyopaque, _: *wl.Proxy) callconv(.c) void {
    const b: *Buffer = @ptrCast(@alignCast(data.?));
    b.busy = false;
    if (b.owner.dirty) b.owner.draw();
}

fn onPreferredScale(data: ?*anyopaque, _: *wl.Proxy, scale120: u32) callconv(.c) void {
    of(data).scale120 = scale120;
    of(data).draw();
}

const layer_listener = wl.LayerSurfaceListener{ .configure = onConfigure, .closed = onClosed };
const frame_listener = wl.CallbackListener{ .done = onFrameDone };
const buffer_listener = wl.BufferListener{ .release = onRelease };
const frac_listener = wl.FractionalScaleListener{ .preferred_scale = onPreferredScale };

test "a slider in a ring stops at its ends" {
    const a: Area = .{ .r = .{ .x = 0, .y = 0, .w = 100, .h = 100 }, .hit = .{ .ring = 40 } };
    try std.testing.expect(a.contains(50, 5) and !a.contains(50, 50) and !a.contains(2, 2));
    try std.testing.expectApproxEqAbs(0.25, a.at(.{ 95, 50 }, null), 0.001);

    // Dragged over the top, forwards and back.
    try std.testing.expectEqual(1, a.at(.{ 60, 5 }, 0.95));
    try std.testing.expectEqual(0, a.at(.{ 40, 5 }, 0.05));
}

test "a movement's last step is drawn too, and then nothing more" {
    const view: View = .{ .paint = undefined, .closed = undefined, .step = struct {
        var left: u32 = 2;
        fn step(_: *Surface, _: f32) bool {
            left -|= 1;
            return left > 0;
        }
    }.step };
    // A frame that's still waiting: `draw` only says that it wants another.
    var s: Surface = .{ .view = &view, .output = undefined, .proxy = undefined, .w = 1, .h = 1, .frame_cb = @ptrFromInt(8) };
    for ([_]bool{ true, true, false }) |drawn| {
        s.dirty = false;
        s.onFrame(0);
        try std.testing.expectEqual(drawn, s.dirty);
    }
}

test "what lies below is measured against the clip that's asked for" {
    var cv: Canvas = .init(&.{}, 400, 200);
    const p: Pen = .{ .cv = &cv, .s = 2, .on = undefined, .y = 10 };
    const before = p.clip(.{ .x = 0, .y = 60, .w = 200, .h = 50 });
    try std.testing.expectEqual(20, p.below(before, 110)); // the card ends at 100
    try std.testing.expectEqual(0, p.below(cv.clip, 90)); // and so does what's left of the row

    p.unclip(before);
    const row = p.clip(.{ .x = 0, .y = 20, .w = 200, .h = 30 });
    defer p.unclip(row);
    try std.testing.expectEqual(0, p.below(cv.clip, 50)); // never more than its own row
    try std.testing.expectEqual(-40, p.below(row, 50));
}
