//! The picture behind everything, one per output, and a blurred one behind
//! niri's overview. Another program decodes it straight into the buffer niri
//! reads. The buffer goes away once niri has drawn it, so it costs nothing to show.
//! Until one is chosen, Corner's mark fills the screen.
const std = @import("std");
const c = @import("platform").c;
const wl = @import("platform").wl;
const globals = @import("platform").globals;
const job = @import("platform").job;
const state = @import("platform").state;
const canvas = @import("draw").canvas;
const theme = @import("draw").theme;
const logo = @import("ui").logo;
const share = @import("share.zig");

const gpa = std.heap.c_allocator;
const log = std.log.scoped(.wallpaper);

extern "c" fn getpid() c_int;
extern "c" fn lseek(fd: c_int, offset: i64, whence: c_int) i64;
const SEEK_END: c_int = 2;

extern "c" fn fallocate(fd: c_int, mode: c_int, offset: i64, len: i64) c_int;
const PUNCH_HOLE: c_int = 1 | 2; // and keep the size

const SHM_FORMAT_XRGB8888: u32 = 1;

const Sheet = struct {
    output: *globals.Output,
    blurred: bool,
    proxy: *wl.Proxy,
    layer: *wl.Proxy,
    viewport: *wl.Proxy,
    frac: *wl.Proxy,
    scale120: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,

    /// Chosen, but not known to be a picture yet.
    next: ?[]u8 = null,

    /// Here until niri has drawn it.
    buffer: ?*wl.Proxy = null,
    memory: c_int = -1,
    drawn: ?*wl.Proxy = null,
    /// Being decoded into, and at what size.
    fd: c_int = -1,
    pw: u32 = 0,
    ph: u32 = 0,
    /// It shows the mark, in the theme's colours.
    marked: bool = false,
    /// Something changed while decoding: do it again.
    stale: bool = false,
    /// The output went away while decoding: free it at the end.
    gone: bool = false,
};

var sheets: std.ArrayList(*Sheet) = .empty;

/// Covers an output that has no wallpaper yet.
pub fn ensure(o: *globals.Output) void {
    for (sheets.items) |s| if (s.output == o) return;
    if (o.name_len == 0) return;
    // The wallpaper goes above: without niri's rule for the backdrop it hides it.
    for ([_]bool{ true, false }) |blurred| {
        add(o, blurred) catch |err| return log.err("on {s}: {t}", .{ o.nameText(), err });
    }
}

pub fn remove(o: *globals.Output) void {
    var i = sheets.items.len;
    while (i > 0) {
        i -= 1;
        if (sheets.items[i].output == o) take(i);
    }
}

/// Shows `path` on one output, or on all of them. Remembered once it's shown.
/// False when there is no such output.
pub fn set(path: []const u8, output: ?[]const u8) bool {
    var found = false;
    for (sheets.items) |s| {
        if (output) |name| if (!std.mem.eql(u8, name, s.output.nameText())) continue;

        found = true;
        const copy = gpa.dupe(u8, path) catch return false;
        if (s.next) |old| gpa.free(old);
        s.next = copy;
        decode(s);
    }
    return found;
}

/// `next` is settled: remember it if it was a picture. A screen we haven't
/// seen before gets the last one chosen.
fn settle(s: *Sheet, good: bool) void {
    const path = s.next orelse return;
    defer gpa.free(path);
    s.next = null;
    if (!good or s.blurred) return;

    var key: [48]u8 = undefined;
    state.set(keyOf(s.output, &key), path);
    state.set("wallpaper", path);
    share.update();
}

fn keyOf(o: *const globals.Output, buf: *[48]u8) []const u8 {
    return std.fmt.bufPrint(buf, "wallpaper:{s}", .{o.nameText()}) catch unreachable; // a name is at most 32
}

fn add(o: *globals.Output, blurred: bool) !void {
    const s = try gpa.create(Sheet);
    errdefer gpa.destroy(s);
    const proxy = wl.createSurface(globals.compositor.?) orelse return error.Surface;
    errdefer wl.surfaceDestroy(proxy);
    const viewport = wl.getViewport(globals.viewporter orelse return error.NoViewporter, proxy) orelse return error.Viewport;
    errdefer wl.destroy(viewport, 0);
    const frac = wl.getFractionalScale(globals.frac_mgr orelse return error.NoFractionalScale, proxy) orelse return error.Scale;
    errdefer wl.destroy(frac, 0);
    const layer = wl.getLayerSurface(globals.layer_shell.?, proxy, o.proxy, .background, if (blurred) "corner-backdrop" else "corner-wallpaper") orelse return error.LayerSurface;
    errdefer wl.layerDestroy(layer);

    s.* = .{ .output = o, .blurred = blurred, .proxy = proxy, .layer = layer, .viewport = viewport, .frac = frac };
    try sheets.append(gpa, s);

    wl.layerSetSize(layer, 0, 0);
    wl.layerSetAnchor(layer, wl.ANCHOR_TOP | wl.ANCHOR_BOTTOM | wl.ANCHOR_LEFT | wl.ANCHOR_RIGHT);
    wl.layerSetExclusiveZone(layer, -1);
    wl.surfaceSetInput(globals.compositor.?, proxy, 0, 0, 0, 0);
    wl.listen(layer, &layer_listener, s);
    wl.listen(frac, &frac_listener, s);
    wl.surfaceCommit(proxy);
}

fn take(i: usize) void {
    const s = sheets.swapRemove(i);
    letGo(s);
    wl.destroy(s.frac, 0);
    wl.destroy(s.viewport, 0);
    wl.layerDestroy(s.layer);
    wl.surfaceDestroy(s.proxy);
    if (s.fd < 0) free(s) else s.gone = true;
}

fn free(s: *Sheet) void {
    if (s.next) |path| gpa.free(path);
    gpa.destroy(s);
}

fn decode(s: *Sheet) void {
    if (s.w == 0 or s.scale120 == 0) return; // still finding out how big it is
    if (s.fd >= 0) {
        s.stale = true;
        return;
    }
    var key: [48]u8 = undefined;
    // The blurred one is small: niri stretches it, and nobody sees the pixels.
    const divide: u32 = if (s.blurred) 8 else 1;
    s.pw = (s.w * s.scale120 + 60) / 120 / divide;
    s.ph = (s.h * s.scale120 + 60) / 120 / divide;
    s.fd = c.memfd_create("corner-wallpaper", c.MFD_CLOEXEC);
    if (s.fd < 0) return log.err("no memory for it", .{});

    const path = s.next orelse state.get(keyOf(s.output, &key)) orelse state.get("wallpaper") orelse {
        const fd = s.fd;
        s.fd = -1;
        return mark(s, fd) catch |err| {
            log.err("can't draw the mark: {t}", .{err});
            _ = c.close(fd);
        };
    };

    run(s, path) catch |err| {
        log.err("can't start on {s}: {t}", .{ path, err });
        _ = c.close(s.fd);
        s.fd = -1;
    };
}

fn mark(s: *Sheet, fd: c_int) !void {
    const len = s.pw * s.ph * 4;
    if (c.ftruncate(fd, len) != 0) return error.Resize;
    const map = c.mmap(null, len, c.PROT_READ | c.PROT_WRITE, c.MAP_SHARED, fd, 0);
    if (map == std.math.maxInt(usize)) return error.Map;
    const px: [*]u32 = @ptrFromInt(map);

    var cv: canvas.Canvas = .init(px[0 .. s.pw * s.ph], s.pw, s.ph);
    const t = theme.now();
    logo.fill(&cv, t.surface.mix(t.primary, 0.11), t.surface, t.raised);
    _ = c.munmap(px, len);

    show(s, fd, len);
    s.marked = true;
}

/// The theme's colours are different.
pub fn recolor() void {
    for (sheets.items) |s| if (s.marked) decode(s);
}

fn run(s: *Sheet, path: []const u8) !void {
    var in: [4200]u8 = undefined;
    var filter: [160]u8 = undefined;
    var out: [48]u8 = undefined;
    _ = job.run(&.{
        "ffmpeg",                                                            "-v",                                           "error",    "-nostdin",                                                                                                                                                                "-y",
        "-i",                                                                try std.fmt.bufPrint(&in, "file:{s}", .{path}), "-vf",      try std.fmt.bufPrint(&filter, "scale={d}:{d}:force_original_aspect_ratio=increase,crop={d}:{d}{s}", .{ s.pw, s.ph, s.pw, s.ph, if (s.blurred) ",gblur=sigma=6" else "" }), "-frames:v",
        "1",                                                                 "-f",                                           "rawvideo", "-pix_fmt",                                                                                                                                                                "bgr0",
        try std.fmt.bufPrint(&out, "/proc/{d}/fd/{d}", .{ getpid(), s.fd }),
    }, "", decoded, @intFromPtr(s));
}

fn decoded(arg: usize, ok: bool, _: []const u8) void {
    const s: *Sheet = @ptrFromInt(arg);
    const fd = s.fd;
    s.fd = -1;
    const len = s.pw * s.ph * 4;
    if (ok and !s.gone and !s.stale and lseek(fd, 0, SEEK_END) == len) {
        settle(s, true);
        return show(s, fd, len);
    }

    _ = c.close(fd);
    if (s.gone) return free(s);
    if (s.stale) {
        s.stale = false;
        return decode(s);
    }
    settle(s, false);
    log.err("{s} keeps its old one: that isn't a picture", .{s.output.nameText()});
}

fn show(s: *Sheet, fd: c_int, len: u32) void {
    letGo(s);
    s.marked = false;
    s.memory = fd;
    const pool = wl.shmCreatePool(globals.shm.?, fd, @intCast(len)) orelse return;
    defer wl.poolDestroy(pool);
    s.buffer = wl.poolCreateBuffer(pool, 0, @intCast(s.pw), @intCast(s.ph), @intCast(s.pw * 4), SHM_FORMAT_XRGB8888);
    if (s.buffer == null) return;
    s.drawn = wl.surfaceFrame(s.proxy);
    if (s.drawn) |cb| wl.listen(cb, &drawn_listener, s);

    wl.viewportSetDestination(s.viewport, @intCast(s.w), @intCast(s.h));
    wl.surfaceAttach(s.proxy, s.buffer);
    wl.surfaceDamageBuffer(s.proxy, 0, 0, @intCast(s.pw), @intCast(s.ph));
    wl.surfaceCommit(s.proxy);
}

fn of(data: ?*anyopaque) *Sheet {
    return @ptrCast(@alignCast(data.?));
}

fn onConfigure(data: ?*anyopaque, layer: *wl.Proxy, serial: u32, w: u32, h: u32) callconv(.c) void {
    const s = of(data);
    wl.layerAckConfigure(layer, serial);
    if (s.w == w and s.h == h) return;
    s.w = w;
    s.h = h;
    decode(s);
}

fn onScale(data: ?*anyopaque, _: *wl.Proxy, scale120: u32) callconv(.c) void {
    const s = of(data);
    if (s.scale120 == scale120) return;
    s.scale120 = scale120;
    decode(s);
}

fn onClosed(data: ?*anyopaque, _: *wl.Proxy) callconv(.c) void {
    take(std.mem.indexOfScalar(*Sheet, sheets.items, of(data)).?);
}

/// niri has its own copy now, on the graphics card. It would hold on to ours
/// until the next picture and never look at it again. If niri ever had to start
/// over on the card, the screen would stay black until the next `set`.
fn onDrawn(data: ?*anyopaque, _: *wl.Proxy, _: u32) callconv(.c) void {
    letGo(of(data));
}

fn letGo(s: *Sheet) void {
    if (s.drawn) |cb| wl.free(cb);
    if (s.buffer) |b| wl.bufferDestroy(b);
    if (s.memory >= 0) {
        // Destroying the buffer isn't enough: niri keeps the memory mapped.
        _ = fallocate(s.memory, PUNCH_HOLE, 0, lseek(s.memory, 0, SEEK_END));
        _ = c.close(s.memory);
    }
    s.drawn = null;
    s.buffer = null;
    s.memory = -1;
}

const layer_listener = wl.LayerSurfaceListener{ .configure = onConfigure, .closed = onClosed };
const frac_listener = wl.FractionalScaleListener{ .preferred_scale = onScale };
const drawn_listener = wl.CallbackListener{ .done = onDrawn };
