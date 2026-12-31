//! The pieces of the lock screen that change on their own, each a surface above
//! the wallpaper, so that the wallpaper is never drawn again.
const std = @import("std");
const wl = @import("platform").wl;
const canvas = @import("draw").canvas;
const surface = @import("draw").surface;
const glass = @import("glass.zig");
const Surface = surface.Surface;
const Pen = surface.Pen;

const gpa = std.heap.c_allocator;

/// The screen a piece is on. The layout is made for one 945 points high.
pub const Base = struct {
    /// The wallpaper, and what the glass shows of it.
    root: Surface,
    back: ?glass.Back = null,

    /// Logical points in one point of the layout.
    pub fn unit(b: *const Base) f32 {
        return @as(f32, @floatFromInt(b.root.h)) / 945;
    }
};

pub const Part = struct {
    on: Surface,
    sub: *wl.Proxy,
    base: *Base,
    /// Where it is, in logical points.
    r: canvas.Rect,
    /// Where its layout starts in it: surfaces only go to whole pixels.
    from: f32,

    /// `at` is in points of the layout, `x` from the middle of the screen.
    pub fn create(p: *Part, base: *Base, view: *const surface.View, at: canvas.Rect) !void {
        const u = base.unit();
        const middle = @as(f32, @floatFromInt(base.root.w)) / 2;
        p.base = base;
        const x = middle + at.x * u;
        const left = @floor(x / WHOLE) * WHOLE;
        p.from = x - left;
        p.r = .{ .x = left, .y = whole(at.y * u), .w = @ceil((p.from + at.w * u) / WHOLE) * WHOLE, .h = whole(at.h * u) };

        try p.on.create(view, base.root.output);
        errdefer p.on.deinit();
        p.on.scale120 = base.root.scale120;
        p.on.w = @intFromFloat(p.r.w);
        p.on.h = @intFromFloat(p.r.h);
        p.sub = getSubsurface(p.on.proxy, base.root.proxy) orelse return error.Subsurface;
        placeSubsurface(p.sub, @intFromFloat(p.r.x), @intFromFloat(p.r.y));
    }

    pub fn show(p: *Part) void {
        p.on.draw();
        wl.surfaceCommit(p.base.root.proxy); // that's when its place counts
    }

    pub fn destroy(p: *Part) void {
        wl.destroy(p.sub, 0);
        p.on.deinit();
        wl.surfaceCommit(p.base.root.proxy);
    }

    /// Glass behind the box `r` of this part, both in layout points.
    pub fn pane(p: *const Part, r: canvas.Rect, radius: f32) !Pane {
        const k = p.base.root.scale();
        const u = p.base.unit() * k;
        const x = @round((r.x - PANE_PAD) * u + p.from * k);
        const y = @round((r.y - PANE_PAD) * u);
        const w: usize = @intFromFloat(@round((r.w + 2 * PANE_PAD) * u));
        const h: usize = @intFromFloat(@round((r.h + 2 * PANE_PAD) * u));
        const px = try gpa.alloc(u32, w * h);
        const g: glass.Glass = .{ .back = p.base.back.?, .pt = u, .x = p.r.x * k + x, .y = p.r.y * k + y, .light = 0.29 * 0.75, .rim = 0.7 * 0.45, .thick = 7 * 1.6 * u, .bevel = @min(9, r.h / 2) * u };
        glass.pane(&g, px, w, h, PANE_PAD * u, radius * u);
        return .{ .px = px, .w = w, .h = h, .x = x, .y = y };
    }

    /// The same, smoked, so that white words read on a bright wallpaper too.
    pub fn smoked(p: *const Part, r: canvas.Rect, radius: f32) !Pane {
        const made = try p.pane(r, radius);
        const u = p.base.unit() * p.base.root.scale();
        var cv = canvas.Canvas.init(made.px, made.w, made.h);
        cv.roundRect(.{ .x = PANE_PAD * u, .y = PANE_PAD * u, .w = r.w * u, .h = r.h * u }, @splat(radius * u), canvas.Color.hex(0x05070d).alpha(0.42));
        return made;
    }
};

/// Room for the shadow around a pane.
pub const PANE_PAD: f32 = 18;

pub const Pane = struct {
    px: []u32,
    w: usize,
    h: usize,
    /// In pixels of its part.
    x: f32,
    y: f32,

    pub fn draw(p: Pane, pen: Pen, shift: f32) void {
        const r: canvas.Rect = .{ .x = p.x + @round(shift * pen.s), .y = p.y, .w = @floatFromInt(p.w), .h = @floatFromInt(p.h) };
        pen.cv.image(.{ .w = p.w, .h = p.h, .px = p.px }, r, 0);
    }
};

/// Points that are a whole number of pixels at every scale in quarters.
const WHOLE = 4;

fn whole(x: f32) f32 {
    return @round(x / WHOLE) * WHOLE;
}

pub fn pixels(points: u32, k: f32) usize {
    return @intFromFloat(@round(@as(f32, @floatFromInt(points)) * k));
}

/// The view's pen, but one point is a point of the layout.
pub fn layout(pen: Pen, in: *const Part) Pen {
    const u = in.base.unit();
    var p = pen.at(in.from, 0);
    p.x /= u;
    p.y /= u;
    p.s *= u;
    return p;
}

/// `r` in points of the layout, which clicks don't know about.
pub fn hit(pen: Pen, in: *const Part, r: canvas.Rect, h: surface.Hit) bool {
    const u = in.base.unit();
    return pen.hit(.{ .x = in.from + r.x * u, .y = r.y * u, .w = r.w * u, .h = r.h * u }, h);
}

/// The pixels the compositor shows for `on` right now.
pub fn onScreen(on: *Surface) ?canvas.Picture {
    var out: ?canvas.Picture = null;
    for (&on.buffers) |*b| if (b.px.len > 0 and (b.busy or out == null)) {
        out = .{ .w = b.w, .h = b.h, .px = b.px };
    };
    return out;
}

/// These surfaces only go away when we say so.
pub fn never(_: *Surface) void {}

// ---- wl_subcompositor ----

pub var subcompositor: ?*wl.Proxy = null;
pub extern const wl_subcompositor_interface: wl.Interface;
extern const wl_subsurface_interface: wl.Interface;

/// Above `parent`, updating on its own.
fn getSubsurface(on: *wl.Proxy, parent: *wl.Proxy) ?*wl.Proxy {
    var a = [_]wl.Arg{ .{ .n = 0 }, .{ .o = on }, .{ .o = parent } };
    const sub = wl.req(subcompositor orelse return null, 1, &wl_subsurface_interface, &a) orelse return null;
    _ = wl.req(sub, 5, null, &[_]wl.Arg{}); // set_desync
    return sub;
}

fn placeSubsurface(sub: *wl.Proxy, x: i32, y: i32) void {
    var a = [_]wl.Arg{ .{ .i = x }, .{ .i = y } };
    _ = wl.req(sub, 1, null, &a);
}
