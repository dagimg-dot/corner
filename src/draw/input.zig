//! The mouse, the touchpad and the keyboard: hands what they do to the surface
//! they're on.
const std = @import("std");
const wl = @import("platform").wl;
const globals = @import("platform").globals;
const keyboard = @import("platform").keyboard;
const surface = @import("surface.zig");
const Surface = surface.Surface;

var pointer: ?*wl.Proxy = null;
var key_device: ?*wl.Proxy = null;

/// Listens to the seat. Call once, before `globals.connect`: what the seat has
/// is only said while connecting.
pub fn start() void {
    globals.seat_ready = seatReady;
}

fn seatReady(s: *wl.Proxy) void {
    wl.listen(s, &seat_listener, null);
}

fn seatCaps(_: ?*anyopaque, seat: *wl.Proxy, caps: u32) callconv(.c) void {
    if (caps & wl.SEAT_CAP_POINTER != 0 and pointer == null) {
        pointer = wl.seatGetPointer(seat);
        if (pointer) |p| {
            wl.listen(p, &pointer_listener, null);
            if (globals.cursor_mgr) |m| surface.cursor = wl.cursorShapeGetPointer(m, p);
        }
    }
    if (caps & wl.SEAT_CAP_KEYBOARD != 0 and key_device == null) {
        key_device = wl.seatGetKeyboard(seat);
        if (key_device) |k| wl.listen(k, &keyboard_listener, null);
    }
}

fn seatName(_: ?*anyopaque, _: *wl.Proxy, _: [*:0]const u8) callconv(.c) void {}

const seat_listener = wl.SeatListener{ .capabilities = seatCaps, .name = seatName };

fn surfaceOf(proxy: ?*wl.Proxy) ?*Surface {
    return @ptrCast(@alignCast(wl.wl_proxy_get_user_data(proxy orelse return null)));
}

// ---- pointer ----

fn ptrEnter(_: ?*anyopaque, _: *wl.Proxy, serial: u32, on: ?*wl.Proxy, x: wl.Fixed, y: wl.Fixed) callconv(.c) void {
    surface.pointerEntered(serial);
    surface.pointer_on = surfaceOf(on);
    if (surface.pointer_on) |s| s.pointerMoved(.{ wl.fixedToF32(x), wl.fixedToF32(y) });
}

fn ptrLeave(_: ?*anyopaque, _: *wl.Proxy, _: u32, _: ?*wl.Proxy) callconv(.c) void {
    if (surface.pointer_on) |s| s.pointerMoved(null);
    surface.pointer_on = null;
}

fn ptrMotion(_: ?*anyopaque, _: *wl.Proxy, _: u32, x: wl.Fixed, y: wl.Fixed) callconv(.c) void {
    if (surface.pointer_on) |s| s.pointerMoved(.{ wl.fixedToF32(x), wl.fixedToF32(y) });
}

const BTN_LEFT: u32 = 0x110;
const BTN_RIGHT: u32 = 0x111;

fn ptrButton(_: ?*anyopaque, _: *wl.Proxy, _: u32, _: u32, button: u32, state: u32) callconv(.c) void {
    if (button != BTN_LEFT and button != BTN_RIGHT) return;
    if (surface.pointer_on) |s| s.button(button == BTN_RIGHT, state == 1);
}

/// A wheel's notch counts for more than a finger's move of the same size.
const WHEEL: f32 = 3;
var wheel = false;

fn ptrAxisSource(_: ?*anyopaque, _: *wl.Proxy, source: u32) callconv(.c) void {
    wheel = source == 0;
}

fn ptrAxis(_: ?*anyopaque, _: *wl.Proxy, _: u32, axis: u32, value: wl.Fixed) callconv(.c) void {
    const s = surface.pointer_on orelse return;
    if (axis == 0) if (s.view.scroll) |f| f(s, wl.fixedToF32(value) * if (wheel) WHEEL else 1);
}

fn ptrFrame(_: ?*anyopaque, _: *wl.Proxy) callconv(.c) void {}
fn ptrAxisStop(_: ?*anyopaque, _: *wl.Proxy, _: u32, _: u32) callconv(.c) void {}
fn ptrAxisDiscrete(_: ?*anyopaque, _: *wl.Proxy, _: u32, _: i32) callconv(.c) void {}

const pointer_listener = wl.PointerListener{
    .enter = ptrEnter,
    .leave = ptrLeave,
    .motion = ptrMotion,
    .button = ptrButton,
    .axis = ptrAxis,
    .frame = ptrFrame,
    .axis_source = ptrAxisSource,
    .axis_stop = ptrAxisStop,
    .axis_discrete = ptrAxisDiscrete,
};

// ---- keyboard ----

fn keyKeymap(_: ?*anyopaque, _: *wl.Proxy, _: u32, fd: i32, size: u32) callconv(.c) void {
    keyboard.setKeymap(fd, size);
}

fn keyEnter(_: ?*anyopaque, _: *wl.Proxy, _: u32, on: ?*wl.Proxy, _: ?*anyopaque) callconv(.c) void {
    surface.keyboard_on = surfaceOf(on);
}

fn keyLeave(_: ?*anyopaque, _: *wl.Proxy, _: u32, on: ?*wl.Proxy) callconv(.c) void {
    surface.keyboard_on = null;
    // Null when the surface that had it is gone already.
    if (surfaceOf(on)) |s| if (s.view.unfocused) |f| f(s);
}

fn keyKey(_: ?*anyopaque, _: *wl.Proxy, _: u32, _: u32, code: u32, state: u32) callconv(.c) void {
    if (state != 1) return;
    const s = surface.keyboard_on orelse return;
    const f = s.view.key orelse return;
    var buf: [16]u8 = undefined;
    if (keyboard.read(code, &buf)) |k| f(s, k);
    std.crypto.secureZero(u8, &buf); // it may be part of a password
}

fn keyModifiers(_: ?*anyopaque, _: *wl.Proxy, _: u32, depressed: u32, latched: u32, locked: u32, group: u32) callconv(.c) void {
    keyboard.setModifiers(depressed, latched, locked, group);
}

fn keyRepeat(_: ?*anyopaque, _: *wl.Proxy, _: i32, _: i32) callconv(.c) void {}

const keyboard_listener = wl.KeyboardListener{
    .keymap = keyKeymap,
    .enter = keyEnter,
    .leave = keyLeave,
    .key = keyKey,
    .modifiers = keyModifiers,
    .repeat_info = keyRepeat,
};
