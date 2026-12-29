//! The Wayland the shell speaks, declared by hand (no headers): every object is
//! a `*Proxy`, every request goes through the array marshaller with its opcode,
//! the way gize's idle-notify backend does it. The interface tables of the
//! non-core protocols come from `wayland-scanner private-code` (see build.zig).

pub const Proxy = opaque {};
pub const Display = opaque {};
pub const Fixed = i32;

pub const Interface = extern struct {
    name: [*:0]const u8,
    version: c_int,
    method_count: c_int,
    methods: ?*const anyopaque,
    event_count: c_int,
    events: ?*const anyopaque,
};

/// One marshalled argument, tagged by its letter in the message signature.
pub const Arg = extern union {
    i: i32,
    u: u32,
    f: Fixed,
    s: ?[*:0]const u8,
    o: ?*Proxy,
    n: u32,
    a: ?*anyopaque,
    h: i32,
};

pub fn fixedToF32(f: Fixed) f32 {
    return @as(f32, @floatFromInt(f)) / 256.0;
}

pub extern fn wl_display_connect(name: ?[*:0]const u8) ?*Display;
pub extern fn wl_display_disconnect(d: *Display) void;
pub extern fn wl_display_get_fd(d: *Display) c_int;
pub extern fn wl_display_roundtrip(d: *Display) c_int;
pub extern fn wl_display_flush(d: *Display) c_int;
pub extern fn wl_display_prepare_read(d: *Display) c_int;
pub extern fn wl_display_cancel_read(d: *Display) void;
pub extern fn wl_display_read_events(d: *Display) c_int;
pub extern fn wl_display_dispatch_pending(d: *Display) c_int;
pub extern fn wl_display_get_error(d: *Display) c_int;
extern fn wl_proxy_marshal_array_flags(p: *Proxy, opcode: u32, iface: ?*const Interface, version: u32, flags: u32, args: ?[*]Arg) ?*Proxy;
extern fn wl_proxy_add_listener(p: *Proxy, impl: *const anyopaque, data: ?*anyopaque) c_int;
extern fn wl_proxy_destroy(p: *Proxy) void;
pub extern fn wl_proxy_set_user_data(p: *Proxy, data: ?*anyopaque) void;
pub extern fn wl_proxy_get_user_data(p: *Proxy) ?*anyopaque;
extern fn wl_proxy_get_version(p: *Proxy) u32;

pub extern const wl_registry_interface: Interface;
pub extern const wl_compositor_interface: Interface;
pub extern const wl_surface_interface: Interface;
pub extern const wl_callback_interface: Interface;
pub extern const wl_shm_interface: Interface;
pub extern const wl_shm_pool_interface: Interface;
pub extern const wl_buffer_interface: Interface;
pub extern const wl_output_interface: Interface;
pub extern const wl_seat_interface: Interface;
pub extern const wl_pointer_interface: Interface;
pub extern const wl_keyboard_interface: Interface;
pub extern const wl_region_interface: Interface;
pub extern const zwlr_layer_shell_v1_interface: Interface;
pub extern const zwlr_layer_surface_v1_interface: Interface;
pub extern const wp_viewporter_interface: Interface;
pub extern const wp_viewport_interface: Interface;
pub extern const wp_fractional_scale_manager_v1_interface: Interface;
pub extern const wp_fractional_scale_v1_interface: Interface;
pub extern const wp_cursor_shape_manager_v1_interface: Interface;
pub extern const wp_cursor_shape_device_v1_interface: Interface;
pub extern const zwp_idle_inhibit_manager_v1_interface: Interface;
pub extern const zwp_idle_inhibitor_v1_interface: Interface;

const FLAG_DESTROY: u32 = 1;

pub fn req(p: *Proxy, op: u32, iface: ?*const Interface, args: []Arg) ?*Proxy {
    return wl_proxy_marshal_array_flags(p, op, iface, wl_proxy_get_version(p), 0, args.ptr);
}

/// A destructor request (no arguments) that also frees the proxy.
pub fn destroy(p: *Proxy, op: u32) void {
    _ = wl_proxy_marshal_array_flags(p, op, null, wl_proxy_get_version(p), FLAG_DESTROY, null);
}

/// Frees a proxy whose interface has no destructor request (wl_callback).
pub fn free(p: *Proxy) void {
    wl_proxy_destroy(p);
}

/// `listener` must outlive the proxy: libwayland keeps the pointer.
pub fn listen(p: *Proxy, listener: *const anyopaque, data: ?*anyopaque) void {
    _ = wl_proxy_add_listener(p, listener, data);
}

pub fn version(p: *Proxy) u32 {
    return wl_proxy_get_version(p);
}

// ---- wl_display / wl_registry ----

pub fn getRegistry(d: *Display) ?*Proxy {
    var a = [_]Arg{.{ .n = 0 }};
    return req(@ptrCast(d), 1, &wl_registry_interface, &a);
}

pub fn bind(registry: *Proxy, name: u32, iface: *const Interface, ver: u32) ?*Proxy {
    var a = [_]Arg{ .{ .u = name }, .{ .s = iface.name }, .{ .u = ver }, .{ .n = 0 } };
    return wl_proxy_marshal_array_flags(registry, 0, iface, ver, 0, &a);
}

// ---- wl_compositor / wl_surface ----

pub fn createSurface(compositor: *Proxy) ?*Proxy {
    var a = [_]Arg{.{ .n = 0 }};
    return req(compositor, 0, &wl_surface_interface, &a);
}

pub fn surfaceAttach(s: *Proxy, buffer: ?*Proxy) void {
    var a = [_]Arg{ .{ .o = buffer }, .{ .i = 0 }, .{ .i = 0 } };
    _ = req(s, 1, null, &a);
}

pub fn surfaceFrame(s: *Proxy) ?*Proxy {
    var a = [_]Arg{.{ .n = 0 }};
    return req(s, 3, &wl_callback_interface, &a);
}

/// Only this part of the surface takes clicks.
pub fn surfaceSetInput(compositor: *Proxy, s: *Proxy, x: i32, y: i32, w: i32, h: i32) void {
    var none = [_]Arg{.{ .n = 0 }};
    const region = req(compositor, 1, &wl_region_interface, &none) orelse return;
    defer destroy(region, 0);
    var a = [_]Arg{ .{ .i = x }, .{ .i = y }, .{ .i = w }, .{ .i = h } };
    _ = req(region, 1, null, &a);
    var set = [_]Arg{.{ .o = region }};
    _ = req(s, 5, null, &set);
}

pub fn surfaceCommit(s: *Proxy) void {
    _ = req(s, 6, null, &[_]Arg{});
}

pub fn surfaceSetBufferScale(s: *Proxy, scale: i32) void {
    var a = [_]Arg{.{ .i = scale }};
    _ = req(s, 8, null, &a);
}

pub fn surfaceDamageBuffer(s: *Proxy, x: i32, y: i32, w: i32, h: i32) void {
    var a = [_]Arg{ .{ .i = x }, .{ .i = y }, .{ .i = w }, .{ .i = h } };
    _ = req(s, 9, null, &a);
}

pub fn surfaceDestroy(s: *Proxy) void {
    destroy(s, 0);
}

// ---- wl_shm ----

pub const SHM_FORMAT_ARGB8888: u32 = 0;

pub fn shmCreatePool(shm: *Proxy, fd: i32, size: i32) ?*Proxy {
    var a = [_]Arg{ .{ .n = 0 }, .{ .h = fd }, .{ .i = size } };
    return req(shm, 0, &wl_shm_pool_interface, &a);
}

pub fn poolCreateBuffer(pool: *Proxy, offset: i32, w: i32, h: i32, stride: i32, format: u32) ?*Proxy {
    var a = [_]Arg{ .{ .n = 0 }, .{ .i = offset }, .{ .i = w }, .{ .i = h }, .{ .i = stride }, .{ .u = format } };
    return req(pool, 0, &wl_buffer_interface, &a);
}

pub fn poolDestroy(pool: *Proxy) void {
    destroy(pool, 1);
}

pub fn bufferDestroy(b: *Proxy) void {
    destroy(b, 0);
}

// ---- wl_seat / wl_pointer / wl_output ----

pub const SEAT_CAP_POINTER: u32 = 1;
pub const SEAT_CAP_KEYBOARD: u32 = 2;

pub fn seatGetPointer(seat: *Proxy) ?*Proxy {
    var a = [_]Arg{.{ .n = 0 }};
    return req(seat, 0, &wl_pointer_interface, &a);
}

pub fn seatGetKeyboard(seat: *Proxy) ?*Proxy {
    var a = [_]Arg{.{ .n = 0 }};
    return req(seat, 1, &wl_keyboard_interface, &a);
}

// ---- zwlr_layer_shell_v1 ----

pub const Layer = enum(u32) { background = 0, bottom = 1, top = 2, overlay = 3 };
pub const ANCHOR_TOP: u32 = 1;
pub const ANCHOR_BOTTOM: u32 = 2;
pub const ANCHOR_LEFT: u32 = 4;
pub const ANCHOR_RIGHT: u32 = 8;

pub fn getLayerSurface(shell: *Proxy, surface: *Proxy, output: ?*Proxy, layer: Layer, namespace: [*:0]const u8) ?*Proxy {
    var a = [_]Arg{ .{ .n = 0 }, .{ .o = surface }, .{ .o = output }, .{ .u = @backingInt(layer) }, .{ .s = namespace } };
    return req(shell, 0, &zwlr_layer_surface_v1_interface, &a);
}

pub fn layerSetSize(ls: *Proxy, w: u32, h: u32) void {
    var a = [_]Arg{ .{ .u = w }, .{ .u = h } };
    _ = req(ls, 0, null, &a);
}

pub fn layerSetAnchor(ls: *Proxy, anchor: u32) void {
    var a = [_]Arg{.{ .u = anchor }};
    _ = req(ls, 1, null, &a);
}

pub fn layerSetExclusiveZone(ls: *Proxy, zone: i32) void {
    var a = [_]Arg{.{ .i = zone }};
    _ = req(ls, 2, null, &a);
}

pub fn layerSetMargin(ls: *Proxy, top: i32, right: i32, bottom: i32, left: i32) void {
    var a = [_]Arg{ .{ .i = top }, .{ .i = right }, .{ .i = bottom }, .{ .i = left } };
    _ = req(ls, 3, null, &a);
}

pub fn layerSetKeyboardInteractivity(ls: *Proxy, mode: u32) void {
    var a = [_]Arg{.{ .u = mode }};
    _ = req(ls, 4, null, &a);
}

pub fn layerAckConfigure(ls: *Proxy, serial: u32) void {
    var a = [_]Arg{.{ .u = serial }};
    _ = req(ls, 6, null, &a);
}

pub fn layerDestroy(ls: *Proxy) void {
    destroy(ls, 7);
}

// ---- wp_viewporter / wp_fractional_scale ----

pub fn getViewport(viewporter: *Proxy, surface: *Proxy) ?*Proxy {
    var a = [_]Arg{ .{ .n = 0 }, .{ .o = surface } };
    return req(viewporter, 1, &wp_viewport_interface, &a);
}

pub fn viewportSetDestination(vp: *Proxy, w: i32, h: i32) void {
    var a = [_]Arg{ .{ .i = w }, .{ .i = h } };
    _ = req(vp, 2, null, &a);
}

pub fn getFractionalScale(mgr: *Proxy, surface: *Proxy) ?*Proxy {
    var a = [_]Arg{ .{ .n = 0 }, .{ .o = surface } };
    return req(mgr, 1, &wp_fractional_scale_v1_interface, &a);
}

// ---- wp_cursor_shape ----

pub const CURSOR_DEFAULT: u32 = 1;
pub const CURSOR_POINTER: u32 = 4;

pub fn cursorShapeGetPointer(mgr: *Proxy, pointer: *Proxy) ?*Proxy {
    var a = [_]Arg{ .{ .n = 0 }, .{ .o = pointer } };
    return req(mgr, 1, &wp_cursor_shape_device_v1_interface, &a);
}

pub fn cursorShapeSet(dev: *Proxy, serial: u32, shape: u32) void {
    var a = [_]Arg{ .{ .u = serial }, .{ .u = shape } };
    _ = req(dev, 1, null, &a);
}

// ---- zwp_idle_inhibit ----

/// While this and the surface exist, the screen doesn't count as idle. Ends with `destroy(it, 0)`.
pub fn idleInhibit(mgr: *Proxy, surface: *Proxy) ?*Proxy {
    var a = [_]Arg{ .{ .n = 0 }, .{ .o = surface } };
    return req(mgr, 1, &zwp_idle_inhibitor_v1_interface, &a);
}

// ---- listeners (extern layouts libwayland calls into) ----

pub const RegistryListener = extern struct {
    global: *const fn (?*anyopaque, *Proxy, u32, [*:0]const u8, u32) callconv(.c) void,
    global_remove: *const fn (?*anyopaque, *Proxy, u32) callconv(.c) void,
};

pub const CallbackListener = extern struct {
    done: *const fn (?*anyopaque, *Proxy, u32) callconv(.c) void,
};

pub const BufferListener = extern struct {
    release: *const fn (?*anyopaque, *Proxy) callconv(.c) void,
};

pub const OutputListener = extern struct {
    geometry: *const fn (?*anyopaque, *Proxy, i32, i32, i32, i32, i32, ?[*:0]const u8, ?[*:0]const u8, i32) callconv(.c) void,
    mode: *const fn (?*anyopaque, *Proxy, u32, i32, i32, i32) callconv(.c) void,
    done: *const fn (?*anyopaque, *Proxy) callconv(.c) void,
    scale: *const fn (?*anyopaque, *Proxy, i32) callconv(.c) void,
    name: *const fn (?*anyopaque, *Proxy, [*:0]const u8) callconv(.c) void,
    description: *const fn (?*anyopaque, *Proxy, [*:0]const u8) callconv(.c) void,
};

pub const SeatListener = extern struct {
    capabilities: *const fn (?*anyopaque, *Proxy, u32) callconv(.c) void,
    name: *const fn (?*anyopaque, *Proxy, [*:0]const u8) callconv(.c) void,
};

/// The events of wl_pointer up to version 5 (the seat is bound at 5).
pub const PointerListener = extern struct {
    enter: *const fn (?*anyopaque, *Proxy, u32, ?*Proxy, Fixed, Fixed) callconv(.c) void,
    leave: *const fn (?*anyopaque, *Proxy, u32, ?*Proxy) callconv(.c) void,
    motion: *const fn (?*anyopaque, *Proxy, u32, Fixed, Fixed) callconv(.c) void,
    button: *const fn (?*anyopaque, *Proxy, u32, u32, u32, u32) callconv(.c) void,
    axis: *const fn (?*anyopaque, *Proxy, u32, u32, Fixed) callconv(.c) void,
    frame: *const fn (?*anyopaque, *Proxy) callconv(.c) void,
    axis_source: *const fn (?*anyopaque, *Proxy, u32) callconv(.c) void,
    axis_stop: *const fn (?*anyopaque, *Proxy, u32, u32) callconv(.c) void,
    axis_discrete: *const fn (?*anyopaque, *Proxy, u32, i32) callconv(.c) void,
};

/// The events of wl_keyboard up to version 5.
pub const KeyboardListener = extern struct {
    keymap: *const fn (?*anyopaque, *Proxy, u32, i32, u32) callconv(.c) void,
    enter: *const fn (?*anyopaque, *Proxy, u32, ?*Proxy, ?*anyopaque) callconv(.c) void,
    leave: *const fn (?*anyopaque, *Proxy, u32, ?*Proxy) callconv(.c) void,
    key: *const fn (?*anyopaque, *Proxy, u32, u32, u32, u32) callconv(.c) void,
    modifiers: *const fn (?*anyopaque, *Proxy, u32, u32, u32, u32, u32) callconv(.c) void,
    repeat_info: *const fn (?*anyopaque, *Proxy, i32, i32) callconv(.c) void,
};

pub const LayerSurfaceListener = extern struct {
    configure: *const fn (?*anyopaque, *Proxy, u32, u32, u32) callconv(.c) void,
    closed: *const fn (?*anyopaque, *Proxy) callconv(.c) void,
};

pub const FractionalScaleListener = extern struct {
    preferred_scale: *const fn (?*anyopaque, *Proxy, u32) callconv(.c) void,
};
