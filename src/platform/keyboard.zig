//! The keyboard, through libxkbcommon: turns key events into characters with
//! the layout the compositor uses.
const std = @import("std");
const c = @import("c.zig");
const wl = @import("wl.zig");

pub const Key = union(enum) {
    escape,
    enter,
    backspace,
    /// What was typed, in UTF-8. Only valid during the call.
    text: []const u8,
};

const Context = opaque {};
const Keymap = opaque {};
const State = opaque {};
extern fn xkb_context_new(flags: c_int) ?*Context;
extern fn xkb_keymap_new_from_buffer(ctx: *Context, text: [*]const u8, len: usize, format: c_int, flags: c_int) ?*Keymap;
extern fn xkb_keymap_unref(m: *Keymap) void;
extern fn xkb_state_new(m: *Keymap) ?*State;
extern fn xkb_state_unref(s: *State) void;
extern fn xkb_state_update_mask(s: *State, depressed: u32, latched: u32, locked: u32, g0: u32, g1: u32, group: u32) c_int;
extern fn xkb_state_key_get_one_sym(s: *State, key: u32) u32;
extern fn xkb_state_mod_name_is_active(s: *State, name: [*:0]const u8, kind: c_int) c_int;
extern fn xkb_state_serialize_layout(s: *State, kind: c_int) u32;
extern fn xkb_state_get_keymap(s: *State) *Keymap;
extern fn xkb_keymap_num_layouts(m: *Keymap) u32;
extern fn xkb_keymap_layout_get_name(m: *Keymap, i: u32) ?[*:0]const u8;
extern fn xkb_state_key_get_utf8(s: *State, key: u32, buf: [*]u8, size: usize) c_int;

const FORMAT_TEXT_V1: c_int = 1;

var context: ?*Context = null;
var state: ?*State = null;

/// Handles wl_keyboard.keymap. Closes `fd`.
pub fn setKeymap(fd: i32, size: u32) void {
    defer _ = c.close(fd);
    const addr = c.mmap(null, size, c.PROT_READ, c.MAP_PRIVATE, fd, 0);
    if (addr == std.math.maxInt(usize)) return;
    const map: [*]const u8 = @ptrFromInt(addr);
    defer _ = c.munmap(@ptrFromInt(addr), size);

    if (context == null) context = xkb_context_new(0);
    // The size counts the closing zero.
    const keymap = xkb_keymap_new_from_buffer(context orelse return, map, size -| 1, FORMAT_TEXT_V1, 0) orelse return;
    defer xkb_keymap_unref(keymap);
    if (state) |s| xkb_state_unref(s);
    state = xkb_state_new(keymap);
}

pub fn setModifiers(depressed: u32, latched: u32, locked: u32, group: u32) void {
    if (state) |s| _ = xkb_state_update_mask(s, depressed, latched, locked, 0, 0, group);
}

pub fn capsLock() bool {
    const LOCKED = 4;
    return xkb_state_mod_name_is_active(state orelse return false, "Lock", LOCKED) > 0;
}

/// The layout in use, when there's another one to mistake it for.
pub fn layout() ?[]const u8 {
    const EFFECTIVE = 128;
    const s = state orelse return null;
    const m = xkb_state_get_keymap(s);
    if (xkb_keymap_num_layouts(m) < 2) return null;
    return std.mem.span(xkb_keymap_layout_get_name(m, xkb_state_serialize_layout(s, EFFECTIVE)) orelse return null);
}

/// What pressing the key with this evdev code means; null for Shift and such.
// shortcut: holding a key doesn't repeat it; add a timer if a long text field ever comes.
pub fn read(code: u32, buf: *[16]u8) ?Key {
    const s = state orelse return null;
    switch (xkb_state_key_get_one_sym(s, code + 8)) {
        0xff1b => return .escape,
        0xff0d, 0xff8d => return .enter,
        0xff08 => return .backspace,
        else => {},
    }
    const n = xkb_state_key_get_utf8(s, code + 8, buf, buf.len);
    if (n <= 0 or n >= buf.len or buf[0] < ' ' or buf[0] == 0x7f) return null;
    return .{ .text = buf[0..@intCast(n)] };
}
