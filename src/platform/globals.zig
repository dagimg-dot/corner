//! What the compositor offers: the Wayland globals and the outputs. Knows
//! nothing about what is drawn, so any program of ours can start from here.
const std = @import("std");
const wl = @import("wl.zig");

const gpa = std.heap.c_allocator;

pub const Output = struct {
    proxy: *wl.Proxy,
    id: u32,
    name: [32]u8 = undefined,
    name_len: u8 = 0,
    scale: i32 = 1,

    pub fn nameText(o: *const Output) []const u8 {
        return o.name[0..o.name_len];
    }
};

/// The output with this name, else any; null when there's none.
pub fn outputNamed(name: []const u8) ?*Output {
    for (outputs.items) |o| if (std.mem.eql(u8, o.nameText(), name)) return o;
    return if (outputs.items.len > 0) outputs.items[0] else null;
}

pub var display: ?*wl.Display = null;
pub var compositor: ?*wl.Proxy = null;
pub var shm: ?*wl.Proxy = null;
pub var layer_shell: ?*wl.Proxy = null;
pub var viewporter: ?*wl.Proxy = null;
pub var frac_mgr: ?*wl.Proxy = null;
pub var cursor_mgr: ?*wl.Proxy = null;
pub var idle_mgr: ?*wl.Proxy = null;
pub var seat: ?*wl.Proxy = null;
pub var outputs: std.ArrayList(*Output) = .empty;

/// Called as soon as the seat is there. It says only once what it has (pointer,
/// keyboard), during `connect`, so set this before.
pub var seat_ready: ?*const fn (*wl.Proxy) void = null;
/// Called when an output has said all about itself, also when it changes.
/// Unset during `connect`: go through `outputs` after it.
pub var output_ready: ?*const fn (*Output) void = null;
/// Called just before an output that was unplugged goes away.
pub var output_gone: ?*const fn (*Output) void = null;
/// Set before `connect` to get the globals this file has no use for.
pub var other: ?*const fn (registry: *wl.Proxy, name: u32, iface: []const u8, version: u32) void = null;

/// Connects and waits until the globals and the outputs are known.
pub fn connect() !void {
    const d = wl.wl_display_connect(null) orelse return error.NoDisplay;
    display = d;
    const registry = wl.getRegistry(d) orelse return error.Registry;
    wl.listen(registry, &registry_listener, null);
    _ = wl.wl_display_roundtrip(d); // globals
    _ = wl.wl_display_roundtrip(d); // output names and scales
    if (compositor == null or shm == null) return error.MissingGlobals;
}

fn onGlobal(_: ?*anyopaque, reg: *wl.Proxy, name: u32, iface_z: [*:0]const u8, ver: u32) callconv(.c) void {
    const iface = std.mem.span(iface_z);
    const eql = std.mem.eql;
    if (eql(u8, iface, "wl_compositor")) {
        compositor = wl.bind(reg, name, &wl.wl_compositor_interface, @min(ver, 4));
    } else if (eql(u8, iface, "wl_shm")) {
        shm = wl.bind(reg, name, &wl.wl_shm_interface, 1);
    } else if (eql(u8, iface, "zwlr_layer_shell_v1")) {
        layer_shell = wl.bind(reg, name, &wl.zwlr_layer_shell_v1_interface, @min(ver, 4));
    } else if (eql(u8, iface, "wp_viewporter")) {
        viewporter = wl.bind(reg, name, &wl.wp_viewporter_interface, 1);
    } else if (eql(u8, iface, "wp_fractional_scale_manager_v1")) {
        frac_mgr = wl.bind(reg, name, &wl.wp_fractional_scale_manager_v1_interface, 1);
    } else if (eql(u8, iface, "wp_cursor_shape_manager_v1")) {
        cursor_mgr = wl.bind(reg, name, &wl.wp_cursor_shape_manager_v1_interface, 1);
    } else if (eql(u8, iface, "zwp_idle_inhibit_manager_v1")) {
        idle_mgr = wl.bind(reg, name, &wl.zwp_idle_inhibit_manager_v1_interface, 1);
    } else if (eql(u8, iface, "wl_seat")) {
        if (seat != null) return;
        seat = wl.bind(reg, name, &wl.wl_seat_interface, @min(ver, 5));
        if (seat) |s| if (seat_ready) |f| f(s);
    } else if (eql(u8, iface, "wl_output")) {
        const proxy = wl.bind(reg, name, &wl.wl_output_interface, @min(ver, 4)) orelse return;
        const o = gpa.create(Output) catch return;
        o.* = .{ .proxy = proxy, .id = name };
        outputs.append(gpa, o) catch return;
        wl.listen(proxy, &output_listener, o);
    } else if (other) |f| f(reg, name, iface, ver);
}

fn onGlobalRemove(_: ?*anyopaque, _: *wl.Proxy, name: u32) callconv(.c) void {
    for (outputs.items, 0..) |o, i| if (o.id == name) {
        if (output_gone) |f| f(o);
        if (wl.version(o.proxy) >= 3) wl.destroy(o.proxy, 0) else wl.free(o.proxy);
        _ = outputs.swapRemove(i);
        gpa.destroy(o);
        return;
    };
}

const registry_listener = wl.RegistryListener{ .global = onGlobal, .global_remove = onGlobalRemove };

fn outGeometry(_: ?*anyopaque, _: *wl.Proxy, _: i32, _: i32, _: i32, _: i32, _: i32, _: ?[*:0]const u8, _: ?[*:0]const u8, _: i32) callconv(.c) void {}
fn outMode(_: ?*anyopaque, _: *wl.Proxy, _: u32, _: i32, _: i32, _: i32) callconv(.c) void {}
fn outDescription(_: ?*anyopaque, _: *wl.Proxy, _: [*:0]const u8) callconv(.c) void {}

fn outScale(data: ?*anyopaque, _: *wl.Proxy, scale: i32) callconv(.c) void {
    const o: *Output = @ptrCast(@alignCast(data.?));
    o.scale = @max(scale, 1);
}

fn outName(data: ?*anyopaque, _: *wl.Proxy, name: [*:0]const u8) callconv(.c) void {
    const o: *Output = @ptrCast(@alignCast(data.?));
    const s = std.mem.span(name);
    const n = @min(s.len, o.name.len);
    @memcpy(o.name[0..n], s[0..n]);
    o.name_len = @intCast(n);
}

fn outDone(data: ?*anyopaque, _: *wl.Proxy) callconv(.c) void {
    if (output_ready) |f| f(@ptrCast(@alignCast(data.?)));
}

const output_listener = wl.OutputListener{
    .geometry = outGeometry,
    .mode = outMode,
    .done = outDone,
    .scale = outScale,
    .name = outName,
    .description = outDescription,
};
