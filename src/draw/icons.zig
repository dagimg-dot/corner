//! Corner's own icons. Each is a few shapes on a 24 x 24 grid, in two
//! strengths of one colour: the main shape bright, what belongs to it faint.
const std = @import("std");
const canvas = @import("canvas.zig");
const Style = @import("platform").config.Icons;

const GRID: f32 = 24;

/// How far a body reaches over its path, and half a line's width.
const BODY: f32 = 0.75;
const LINE: f32 = 0.875;
const SLASH_GAP: f32 = 2.5;
/// Half a line's width in the outline style, so both styles are as large.
const THIN: f32 = BODY;

/// Before `Canvas.mask` lifts them: 0.42 and 0.3 on screen.
const FAINT: f32 = 0.34;
const MISSING: f32 = 0.22;

const Look = enum {
    body,
    faint_body,
    /// Without the body's rim.
    shape,
    faint_shape,
    line,
    faint_line,
    /// What isn't there right now, such as a sound wave.
    missing_line,
    missing_shape,
    cut_shape,
    cut_line,
    /// A line over everything else, with a gap around it.
    slash,
};

const Shape = union(enum) {
    /// Left, top, right, bottom, corner radius.
    box: [5]f32,
    /// Middle and radius.
    disc: [3]f32,
    /// SVG path data: M L H V C A Z, a letter before each step, arcs of circles only.
    path: []const u8,
};

const Part = struct { Look, Shape };

pub const Icon = enum {
    alert,
    battery,
    bell,
    bell_off,
    bluetooth,
    bolt,
    check,
    chevron_down,
    chevron_left,
    chevron_right,
    chevron_up,
    coffee,
    contrast,
    cpu,
    device_speaker,
    download,
    earbud_left,
    earbud_right,
    earbuds_case,
    globe,
    headphones,
    keyboard,
    laptop,
    lock,
    logout,
    memory,
    message,
    microphone,
    microphone_off,
    moon,
    mouse,
    music,
    next,
    noise_cancelling,
    noise_off,
    noise_transparency,
    pause,
    phone,
    photo,
    plug,
    plug_in,
    plug_out,
    qr,
    play,
    plus,
    power,
    previous,
    restart,
    router,
    sun,
    terminal,
    trash,
    trash_open,
    volume,
    volume_low,
    volume_none,
    volume_off,
    wifi,
    wifi_0,
    wifi_1,
    wifi_2,
    wifi_off,
    x,
};

const drawings: std.enums.EnumArray(Icon, []const Part) = .init(.{
    .alert = &.{
        .{ .faint_body, .{ .path = "M9.95 4.45A2.37 2.37 0 0 1 14.05 4.45L21.1 16.6A2.4 2.4 0 0 1 19 20.25H5A2.4 2.4 0 0 1 2.9 16.6Z" } },
        .{ .line, .{ .path = "M12 9V12.75" } },
        .{ .shape, .{ .disc = .{ 12, 16.25, 1 } } },
    },
    .battery = &.{
        .{ .faint_body, .{ .box = .{ 2.25, 6.75, 18.75, 17.25, 2.5 } } },
        .{ .shape, .{ .box = .{ 5.25, 9.75, 11.75, 14.25, 0.75 } } },
        .{ .line, .{ .path = "M21.75 10.5V13.5" } },
    },
    .bell = &.{
        .{ .body, .{ .path = "M12 3.25C8.6 3.25 6.25 5.8 6.25 9.1V12C6.25 13 5.95 13.85 5.35 14.65L4.6 15.65C4 16.45 4.45 17.25 5.45 17.25H18.55C19.55 17.25 20 16.45 19.4 15.65L18.65 14.65C18.05 13.85 17.75 13 17.75 12V9.1C17.75 5.8 15.4 3.25 12 3.25Z" } },
        .{ .faint_line, .{ .path = "M9.6 20.25C10.2 20.9 11.05 21.25 12 21.25C12.95 21.25 13.8 20.9 14.4 20.25" } },
    },
    .bell_off = &.{
        .{ .faint_body, .{ .path = "M12 3.25C8.6 3.25 6.25 5.8 6.25 9.1V12C6.25 13 5.95 13.85 5.35 14.65L4.6 15.65C4 16.45 4.45 17.25 5.45 17.25H18.55C19.55 17.25 20 16.45 19.4 15.65L18.65 14.65C18.05 13.85 17.75 13 17.75 12V9.1C17.75 5.8 15.4 3.25 12 3.25Z" } },
        .{ .faint_line, .{ .path = "M9.6 20.25C10.2 20.9 11.05 21.25 12 21.25C12.95 21.25 13.8 20.9 14.4 20.25" } },
        .{ .slash, .{ .path = "M3.75 3.75L20.25 20.25" } },
    },
    .bluetooth = &.{
        .{ .faint_shape, .{ .path = "M12 3L17 7.5L12 12ZM12 12L17 16.5L12 21Z" } },
        .{ .line, .{ .path = "M7 7.5L17 16.5L12 21V3L17 7.5L7 16.5" } },
    },
    .bolt = &.{
        // Solid in both styles: it's tiny.
        .{ .shape, .{ .path = "M13.9 3L6.6 12.6H11L10 21L17.4 11.4H13Z" } },
        .{ .line, .{ .path = "M13.9 3L6.6 12.6H11L10 21L17.4 11.4H13Z" } },
    },
    .check = &.{
        .{ .line, .{ .path = "M4.75 12.75L9.5 17.5L19.25 7" } },
    },
    .chevron_down = &.{
        .{ .line, .{ .path = "M6.5 9.25L12 14.75L17.5 9.25" } },
    },
    .chevron_left = &.{
        .{ .line, .{ .path = "M14.75 6.5L9.25 12L14.75 17.5" } },
    },
    .chevron_right = &.{
        .{ .line, .{ .path = "M9.25 6.5L14.75 12L9.25 17.5" } },
    },
    .chevron_up = &.{
        .{ .line, .{ .path = "M6.5 14.75L12 9.25L17.5 14.75" } },
    },
    .coffee = &.{
        .{ .body, .{ .path = "M3.75 9.25H16.25V15.25A4.5 4.5 0 0 1 11.75 19.75H8.25A4.5 4.5 0 0 1 3.75 15.25Z" } },
        .{ .line, .{ .path = "M16.25 10.75H17.75A2.75 2.75 0 0 1 17.75 16.25H16.1" } },
        .{ .faint_line, .{ .path = "M8 3.5V6M12 3.5V6" } },
    },
    .contrast = &.{
        .{ .faint_body, .{ .disc = .{ 12, 12, 8.75 } } },
        .{ .shape, .{ .path = "M12 6.25A5.75 5.75 0 0 1 12 17.75Z" } },
    },
    .cpu = &.{
        .{ .body, .{ .box = .{ 5.25, 5.25, 18.75, 18.75, 2.5 } } },
        .{ .cut_shape, .{ .box = .{ 9.25, 9.25, 14.75, 14.75, 1 } } },
        .{ .faint_line, .{ .path = "M9 2.5V5.25M15 2.5V5.25M9 18.75V21.5M15 18.75V21.5M2.5 9H5.25M2.5 15H5.25M18.75 9H21.5M18.75 15H21.5" } },
    },
    .device_speaker = &.{
        .{ .faint_body, .{ .box = .{ 5.25, 2.75, 18.75, 21.25, 2.5 } } },
        .{ .shape, .{ .disc = .{ 12, 14.5, 3 } } },
        .{ .shape, .{ .disc = .{ 12, 7, 1.15 } } },
    },
    .download = &.{
        .{ .faint_shape, .{ .path = "M3.75 15.5H20.25V17.75A2.5 2.5 0 0 1 17.75 20.25H6.25A2.5 2.5 0 0 1 3.75 17.75Z" } },
        .{ .faint_line, .{ .path = "M3.75 15.5V17.75A2.5 2.5 0 0 0 6.25 20.25H17.75A2.5 2.5 0 0 0 20.25 17.75V15.5" } },
        .{ .line, .{ .path = "M12 3.5V14.75M7.5 10.25L12 14.75L16.5 10.25" } },
    },
    .earbud_left = &.{
        .{ .shape, .{ .path = "M6.15 6.15C6.15 3.22 8.18 1.2 10.88 1.2C13.8 1.2 15.6 3.22 15.6 5.92C15.6 8.85 13.57 10.65 10.65 10.65V20.55A2.25 2.25 0 0 1 6.15 20.55Z" } },
        .{ .shape, .{ .path = "M16.27 3C18.07 3.09 19.43 4.35 19.43 5.97C19.43 7.59 18.07 8.85 16.27 8.94C17.18 7.27 17.18 4.66 16.27 3Z" } },
    },
    .earbud_right = &.{
        .{ .shape, .{ .path = "M17.85 6.15C17.85 3.22 15.82 1.2 13.12 1.2C10.2 1.2 8.4 3.22 8.4 5.92C8.4 8.85 10.43 10.65 13.35 10.65V20.55A2.25 2.25 0 0 0 17.85 20.55Z" } },
        .{ .shape, .{ .path = "M7.72 3C5.92 3.09 4.58 4.35 4.58 5.97C4.58 7.59 5.92 8.85 7.72 8.94C6.83 7.27 6.83 4.66 7.72 3Z" } },
    },
    .earbuds_case = &.{
        .{ .shape, .{ .path = "M6.08 4.34H17.92A4.88 4.88 0 0 1 22.8 9.21V14.79A4.88 4.88 0 0 1 17.92 19.66H6.08A4.88 4.88 0 0 1 1.2 14.79V9.21A4.88 4.88 0 0 1 6.08 4.34Z" } },
        .{ .cut_shape, .{ .box = .{ 1.2, 10.02, 22.8, 10.5, 0 } } },
        .{ .cut_shape, .{ .box = .{ 9.91, 9.56, 14.09, 10.95, 0.7 } } },
    },
    .globe = &.{
        .{ .faint_shape, .{ .disc = .{ 12, 12, 8.75 } } },
        .{ .line, .{ .path = "M3.25 12A8.75 8.75 0 1 1 20.75 12A8.75 8.75 0 1 1 3.25 12ZM3.75 12H20.25" } },
        .{ .line, .{ .path = "M12 3.25C9.6 5.5 8.5 8.6 8.5 12C8.5 15.4 9.6 18.5 12 20.75C14.4 18.5 15.5 15.4 15.5 12C15.5 8.6 14.4 5.5 12 3.25Z" } },
    },
    .headphones = &.{
        .{ .faint_line, .{ .path = "M4 14.5V12A8 8 0 0 1 20 12V14.5" } },
        .{ .body, .{ .box = .{ 3.25, 13.5, 7.25, 20.25, 1.5 } } },
        .{ .body, .{ .box = .{ 16.75, 13.5, 20.75, 20.25, 1.5 } } },
    },
    .keyboard = &.{
        .{ .faint_body, .{ .box = .{ 2.25, 5.75, 21.75, 18.25, 2.5 } } },
        .{ .shape, .{ .disc = .{ 6.5, 10, 1 } } },
        .{ .shape, .{ .disc = .{ 10.2, 10, 1 } } },
        .{ .shape, .{ .disc = .{ 13.8, 10, 1 } } },
        .{ .shape, .{ .disc = .{ 17.5, 10, 1 } } },
        .{ .line, .{ .path = "M8.5 14.25H15.5" } },
    },
    .laptop = &.{
        .{ .faint_body, .{ .box = .{ 4.25, 4.75, 19.75, 15.75, 2.25 } } },
        .{ .line, .{ .path = "M2.25 19.25H21.75" } },
    },
    .lock = &.{
        .{ .body, .{ .box = .{ 4.75, 10.25, 19.25, 20.75, 2.5 } } },
        .{ .faint_line, .{ .path = "M8 10.25V7.25A4 4 0 0 1 16 7.25V10.25" } },
        .{ .cut_line, .{ .path = "M12 14.25V16.75" } },
    },
    .logout = &.{
        .{ .faint_shape, .{ .box = .{ 3.75, 3.25, 14.25, 20.75, 2.5 } } },
        .{ .faint_line, .{ .path = "M14.25 7.5V5.75A2.5 2.5 0 0 0 11.75 3.25H6.25A2.5 2.5 0 0 0 3.75 5.75V18.25A2.5 2.5 0 0 0 6.25 20.75H11.75A2.5 2.5 0 0 0 14.25 18.25V16.5" } },
        .{ .line, .{ .path = "M10 12H21M17.5 8.25L21.25 12L17.5 15.75" } },
    },
    .memory = &.{
        .{ .body, .{ .box = .{ 2.25, 5.75, 21.75, 15.75, 2.5 } } },
        .{ .cut_shape, .{ .box = .{ 5.5, 8.75, 8, 12.75, 0.5 } } },
        .{ .cut_shape, .{ .box = .{ 10.75, 8.75, 13.25, 12.75, 0.5 } } },
        .{ .cut_shape, .{ .box = .{ 16, 8.75, 18.5, 12.75, 0.5 } } },
        .{ .faint_line, .{ .path = "M6 15.75V18.75M10 15.75V18.75M14 15.75V18.75M18 15.75V18.75" } },
    },
    .message = &.{
        .{ .faint_body, .{ .path = "M5.75 4H18.25A2.5 2.5 0 0 1 20.75 6.5V14.5A2.5 2.5 0 0 1 18.25 17H10.75L6.85 20.15C6.2 20.7 5.25 20.2 5.25 19.4V16.95A2.5 2.5 0 0 1 3.25 14.5V6.5A2.5 2.5 0 0 1 5.75 4Z" } },
        .{ .line, .{ .path = "M7.75 8.75H16.25M7.75 12.25H13" } },
    },
    .microphone = &.{
        .{ .faint_body, .{ .box = .{ 8.75, 2.75, 15.25, 14.25, 3.25 } } },
        .{ .line, .{ .path = "M5 11.5A7 7 0 0 0 19 11.5M12 18.5V21.25" } },
    },
    .microphone_off = &.{
        .{ .faint_body, .{ .box = .{ 8.75, 2.75, 15.25, 14.25, 3.25 } } },
        .{ .faint_line, .{ .path = "M5 11.5A7 7 0 0 0 19 11.5M12 18.5V21.25" } },
        .{ .slash, .{ .path = "M3.75 3.75L20.25 20.25" } },
    },
    .moon = &.{
        .{ .faint_shape, .{ .disc = .{ 12, 12, 8.75 } } },
        .{ .body, .{ .path = "M20.5 14.2A8.75 8.75 0 1 1 9.8 3.5A7.25 7.25 0 0 0 20.5 14.2Z" } },
    },
    .mouse = &.{
        .{ .faint_body, .{ .box = .{ 6.25, 2.75, 17.75, 21.25, 5.75 } } },
        .{ .line, .{ .path = "M12 6.75V9.75" } },
    },
    .music = &.{
        .{ .faint_shape, .{ .path = "M9.5 6.4L20 4.2V8L9.5 10.25Z" } },
        .{ .body, .{ .disc = .{ 6.75, 17.5, 2.75 } } },
        .{ .body, .{ .disc = .{ 17.25, 15.5, 2.75 } } },
        .{ .line, .{ .path = "M9.5 17.5V6.6C9.5 5.65 10.15 4.85 11.1 4.65L18.1 3.2C19.1 3 20 3.75 20 4.75V15.5M9.5 10.25L20 8" } },
    },
    .next = &.{
        .{ .body, .{ .path = "M4.25 6.05C4.25 4.6 5.85 3.7 7.05 4.5L15.3 10.35C16.45 11.15 16.45 12.85 15.3 13.65L7.05 19.5C5.85 20.3 4.25 19.4 4.25 17.95Z" } },
        .{ .faint_line, .{ .path = "M19.75 5V19" } },
    },
    .noise_cancelling = &.{
        .{ .shape, .{ .disc = .{ 12, 12, 3.2 } } },
        .{ .line, .{ .disc = .{ 12, 12, 8 } } },
        .{ .line, .{ .disc = .{ 12, 12, 8.8 } } },
    },
    .noise_off = &.{
        .{ .shape, .{ .disc = .{ 12, 12, 3.2 } } },
        .{ .faint_line, .{ .disc = .{ 12, 12, 8.4 } } },
    },
    .noise_transparency = &.{
        .{ .shape, .{ .disc = .{ 12, 12, 3.2 } } },
        .{ .line, .{ .path = "M7.4 7.2A6.6 6.6 0 0 0 7.4 16.8M16.6 7.2A6.6 6.6 0 0 1 16.6 16.8" } },
        .{ .faint_line, .{ .path = "M5.1 5A10.5 10.5 0 0 0 5.1 19M18.9 5A10.5 10.5 0 0 1 18.9 19" } },
    },
    .pause = &.{
        .{ .body, .{ .box = .{ 5.75, 4.25, 9.75, 19.75, 1.25 } } },
        .{ .body, .{ .box = .{ 14.25, 4.25, 18.25, 19.75, 1.25 } } },
    },
    .phone = &.{
        .{ .faint_body, .{ .box = .{ 6.25, 2.25, 17.75, 21.75, 2.5 } } },
        .{ .line, .{ .path = "M10.75 18.25H13.25" } },
    },
    .photo = &.{
        .{ .faint_body, .{ .box = .{ 3.25, 4.25, 20.75, 19.75, 2.5 } } },
        .{ .shape, .{ .disc = .{ 8.4, 9.1, 1.5 } } },
        .{ .line, .{ .path = "M4 17L8.4 13.4L11.9 16.2L15.7 12L20 15.8" } },
    },
    .play = &.{
        .{ .body, .{ .path = "M6.75 5.55C6.75 4 8.45 3.05 9.75 3.9L19.4 10.35C20.6 11.15 20.6 12.85 19.4 13.65L9.75 20.1C8.45 20.95 6.75 20 6.75 18.45Z" } },
    },
    // Its three corners, and what it says.
    .qr = &.{
        .{ .faint_shape, .{ .box = .{ 14, 14, 16.6, 16.6, 0.6 } } },
        .{ .faint_shape, .{ .box = .{ 18.4, 14, 21, 16.6, 0.6 } } },
        .{ .faint_shape, .{ .box = .{ 16.2, 16.2, 18.8, 18.8, 0.6 } } },
        .{ .faint_shape, .{ .box = .{ 14, 18.4, 16.6, 21, 0.6 } } },
        .{ .faint_shape, .{ .box = .{ 18.4, 18.4, 21, 21, 0.6 } } },
        .{ .line, .{ .path = "M5.3 3.9H8A1.4 1.4 0 0 1 9.4 5.3V8A1.4 1.4 0 0 1 8 9.4H5.3A1.4 1.4 0 0 1 3.9 8V5.3A1.4 1.4 0 0 1 5.3 3.9ZM16 3.9H18.7A1.4 1.4 0 0 1 20.1 5.3V8A1.4 1.4 0 0 1 18.7 9.4H16A1.4 1.4 0 0 1 14.6 8V5.3A1.4 1.4 0 0 1 16 3.9ZM5.3 14.6H8A1.4 1.4 0 0 1 9.4 16V18.7A1.4 1.4 0 0 1 8 20.1H5.3A1.4 1.4 0 0 1 3.9 18.7V16A1.4 1.4 0 0 1 5.3 14.6Z" } },
    },
    // A plug and its socket, together and apart.
    .plug_in = &.{
        .{ .faint_body, .{ .path = "M9.74 8.04L15.96 14.26L17.16 13.06A4.4 4.4 0 0 0 10.94 6.84Z" } },
        .{ .faint_line, .{ .path = "M17.37 6.63L19.07 4.93" } },
        .{ .body, .{ .path = "M8.04 9.74L14.26 15.96L13.06 17.16A4.4 4.4 0 0 1 6.84 10.94Z" } },
        .{ .line, .{ .path = "M6.63 17.37L4.93 19.07" } },
    },
    .plug_out = &.{
        .{ .faint_body, .{ .path = "M11.43 6.34L17.66 12.57L18.86 11.36A4.4 4.4 0 0 0 12.64 5.14Z" } },
        .{ .faint_line, .{ .path = "M19.07 4.93L20.77 3.23" } },
        .{ .body, .{ .path = "M6.34 11.43L12.57 17.66L11.36 18.86A4.4 4.4 0 0 1 5.14 12.64Z" } },
        .{ .line, .{ .path = "M4.93 19.07L3.23 20.77M8.18 12.99L9.88 11.29M11.01 15.82L12.71 14.12" } },
    },
    .plug = &.{
        // Solid in both styles, as the bolt it stands in for.
        .{ .shape, .{ .path = "M6.5 8H17.5V11.5A5.5 5.5 0 0 1 6.5 11.5Z" } },
        .{ .line, .{ .path = "M6.5 8H17.5V11.5A5.5 5.5 0 0 1 6.5 11.5ZM9.25 3.5V8M14.75 3.5V8M12 17V21" } },
    },
    .plus = &.{
        .{ .line, .{ .path = "M12 4.75V19.25M4.75 12H19.25" } },
    },
    .power = &.{
        .{ .faint_shape, .{ .disc = .{ 12, 12.75, 8 } } },
        .{ .line, .{ .path = "M7.6 6.05A8 8 0 1 0 16.4 6.05" } },
        .{ .line, .{ .path = "M12 2.75V11.25" } },
    },
    .previous = &.{
        .{ .body, .{ .path = "M19.75 6.05C19.75 4.6 18.15 3.7 16.95 4.5L8.7 10.35C7.55 11.15 7.55 12.85 8.7 13.65L16.95 19.5C18.15 20.3 19.75 19.4 19.75 17.95Z" } },
        .{ .faint_line, .{ .path = "M4.25 5V19" } },
    },
    .restart = &.{
        .{ .faint_shape, .{ .disc = .{ 12, 12, 7.75 } } },
        .{ .line, .{ .path = "M19.75 12A7.75 7.75 0 1 1 17.5 6.5" } },
        .{ .line, .{ .path = "M17.9 2.75V6.9H13.75" } },
    },
    .router = &.{
        .{ .faint_body, .{ .box = .{ 3.25, 13.25, 20.75, 20.25, 2.5 } } },
        .{ .shape, .{ .disc = .{ 7.25, 16.75, 1.1 } } },
        .{ .shape, .{ .disc = .{ 10.75, 16.75, 1.1 } } },
        .{ .line, .{ .path = "M16.25 13.25V9M13.3 6.6A4.25 4.25 0 0 1 19.2 6.6" } },
    },
    .sun = &.{
        .{ .body, .{ .disc = .{ 12, 12, 4.25 } } },
        .{ .faint_line, .{ .path = "M19.60 12.00L21.40 12.00M17.37 17.37L18.65 18.65M12.00 19.60L12.00 21.40M6.63 17.37L5.35 18.65M4.40 12.00L2.60 12.00M6.63 6.63L5.35 5.35M12.00 4.40L12.00 2.60M17.37 6.63L18.65 5.35" } },
    },
    .terminal = &.{
        .{ .faint_body, .{ .box = .{ 2.75, 4.25, 21.25, 19.75, 2.5 } } },
        .{ .line, .{ .path = "M6.75 9L9.75 12L6.75 15M12.75 15.25H17" } },
    },
    .trash = &.{
        .{ .faint_body, .{ .path = "M5.75 9.75H18.25L17.55 18.7A2.2 2.2 0 0 1 15.35 20.75H8.65A2.2 2.2 0 0 1 6.45 18.7Z" } },
        .{ .line, .{ .path = "M10 13.25V17.25M14 13.25V17.25" } },
        .{ .line, .{ .path = "M4.25 5.9H19.75M9 5.9L9.6 4.2A1.4 1.4 0 0 1 10.9 3.3H13.1A1.4 1.4 0 0 1 14.4 4.2L15 5.9" } },
    },
    .trash_open = &.{
        .{ .faint_body, .{ .path = "M5.75 9.75H18.25L17.55 18.7A2.2 2.2 0 0 1 15.35 20.75H8.65A2.2 2.2 0 0 1 6.45 18.7Z" } },
        .{ .line, .{ .path = "M10 13.25V17.25M14 13.25V17.25" } },
        // The same lid, tipped up by 9 degrees.
        .{ .line, .{ .path = "M4.43 3.55L19.74 5.98M9.13 4.3L9.98 2.71A1.4 1.4 0 0 1 11.41 2.03L13.58 2.37A1.4 1.4 0 0 1 14.73 3.46L15.05 5.24" } },
    },
    .volume = &.{
        .{ .body, .{ .path = "M11.25 5.45V18.55C11.25 19.5 10.15 20 9.45 19.35L6.1 16.25H4.25C3.15 16.25 2.25 15.35 2.25 14.25V9.75C2.25 8.65 3.15 7.75 4.25 7.75H6.1L9.45 4.65C10.15 4 11.25 4.5 11.25 5.45Z" } },
        .{ .line, .{ .path = "M14.75 9C16.1 10.7 16.1 13.3 14.75 15" } },
        .{ .line, .{ .path = "M17.6 6.25C20.6 9.5 20.6 14.5 17.6 17.75" } },
    },
    .volume_low = &.{
        .{ .body, .{ .path = "M11.25 5.45V18.55C11.25 19.5 10.15 20 9.45 19.35L6.1 16.25H4.25C3.15 16.25 2.25 15.35 2.25 14.25V9.75C2.25 8.65 3.15 7.75 4.25 7.75H6.1L9.45 4.65C10.15 4 11.25 4.5 11.25 5.45Z" } },
        .{ .line, .{ .path = "M14.75 9C16.1 10.7 16.1 13.3 14.75 15" } },
        .{ .missing_line, .{ .path = "M17.6 6.25C20.6 9.5 20.6 14.5 17.6 17.75" } },
    },
    .volume_none = &.{
        .{ .body, .{ .path = "M11.25 5.45V18.55C11.25 19.5 10.15 20 9.45 19.35L6.1 16.25H4.25C3.15 16.25 2.25 15.35 2.25 14.25V9.75C2.25 8.65 3.15 7.75 4.25 7.75H6.1L9.45 4.65C10.15 4 11.25 4.5 11.25 5.45Z" } },
        .{ .missing_line, .{ .path = "M14.75 9C16.1 10.7 16.1 13.3 14.75 15" } },
        .{ .missing_line, .{ .path = "M17.6 6.25C20.6 9.5 20.6 14.5 17.6 17.75" } },
    },
    .volume_off = &.{
        .{ .faint_body, .{ .path = "M11.25 5.45V18.55C11.25 19.5 10.15 20 9.45 19.35L6.1 16.25H4.25C3.15 16.25 2.25 15.35 2.25 14.25V9.75C2.25 8.65 3.15 7.75 4.25 7.75H6.1L9.45 4.65C10.15 4 11.25 4.5 11.25 5.45Z" } },
        .{ .line, .{ .path = "M15.5 9.5L20.5 14.5M20.5 9.5L15.5 14.5" } },
    },
    .wifi = &.{
        .{ .shape, .{ .path = "M11.29 18.59L2.78 10.08A1.3 1.3 0 0 1 2.88 8.16A14.4 14.4 0 0 1 21.12 8.16A1.3 1.3 0 0 1 21.22 10.08L12.71 18.59A1.0 1.0 0 0 1 11.29 18.59Z" } },
    },
    .wifi_0 = &.{
        .{ .missing_shape, .{ .path = "M11.29 18.59L2.78 10.08A1.3 1.3 0 0 1 2.88 8.16A14.4 14.4 0 0 1 21.12 8.16A1.3 1.3 0 0 1 21.22 10.08L12.71 18.59A1.0 1.0 0 0 1 11.29 18.59Z" } },
        .{ .shape, .{ .path = "M11.29 18.59L9.55 16.85A1.3 1.3 0 0 1 9.93 14.75A5 5 0 0 1 14.07 14.75A1.3 1.3 0 0 1 14.45 16.85L12.71 18.59A1.0 1.0 0 0 1 11.29 18.59Z" } },
    },
    .wifi_1 = &.{
        .{ .missing_shape, .{ .path = "M11.29 18.59L2.78 10.08A1.3 1.3 0 0 1 2.88 8.16A14.4 14.4 0 0 1 21.12 8.16A1.3 1.3 0 0 1 21.22 10.08L12.71 18.59A1.0 1.0 0 0 1 11.29 18.59Z" } },
        .{ .shape, .{ .path = "M11.29 18.59L7.21 14.51A1.3 1.3 0 0 1 7.40 12.51A8.2 8.2 0 0 1 16.60 12.51A1.3 1.3 0 0 1 16.79 14.51L12.71 18.59A1.0 1.0 0 0 1 11.29 18.59Z" } },
    },
    .wifi_2 = &.{
        .{ .missing_shape, .{ .path = "M11.29 18.59L2.78 10.08A1.3 1.3 0 0 1 2.88 8.16A14.4 14.4 0 0 1 21.12 8.16A1.3 1.3 0 0 1 21.22 10.08L12.71 18.59A1.0 1.0 0 0 1 11.29 18.59Z" } },
        .{ .shape, .{ .path = "M11.29 18.59L4.99 12.29A1.3 1.3 0 0 1 5.12 10.34A11.3 11.3 0 0 1 18.88 10.34A1.3 1.3 0 0 1 19.01 12.29L12.71 18.59A1.0 1.0 0 0 1 11.29 18.59Z" } },
    },
    .wifi_off = &.{
        .{ .missing_shape, .{ .path = "M11.29 18.59L2.78 10.08A1.3 1.3 0 0 1 2.88 8.16A14.4 14.4 0 0 1 21.12 8.16A1.3 1.3 0 0 1 21.22 10.08L12.71 18.59A1.0 1.0 0 0 1 11.29 18.59Z" } },
        .{ .slash, .{ .path = "M3.75 3.75L20.25 20.25" } },
    },
    .x = &.{
        .{ .line, .{ .path = "M6.25 6.25L17.75 17.75M17.75 6.25L6.25 17.75" } },
    },
});

const Point = [2]f32;
const Segment = [2]Point;

/// The straight pieces of `data`.
fn flatten(data: []const u8, out: []Segment) []Segment {
    var n: usize = 0;
    var i: usize = 0;
    var start: Point = .{ 0, 0 };
    var at: Point = .{ 0, 0 };

    while (i < data.len) {
        const step = data[i];
        i += 1;
        const count: usize = switch (step) {
            'M', 'L' => 2,
            'H', 'V' => 1,
            'C' => 6,
            'A' => 7,
            'Z' => 0,
            else => unreachable,
        };
        var v: [7]f32 = undefined;
        for (v[0..count]) |*value| {
            while (data[i] == ' ') i += 1;
            const end = std.mem.indexOfNonePos(u8, data, i, "-.0123456789") orelse data.len;
            value.* = std.fmt.parseFloat(f32, data[i..end]) catch unreachable;
            i = end;
        }

        const from = at;
        at = switch (step) {
            'M', 'L' => .{ v[0], v[1] },
            'H' => .{ v[0], at[1] },
            'V' => .{ at[0], v[0] },
            'C' => .{ v[4], v[5] },
            'A' => .{ v[5], v[6] },
            else => start,
        };
        if (step == 'M') {
            start = at;
            continue;
        }

        const arc: Arc = if (step == 'A') .init(from, at, v[0], v[3] != 0, v[4] != 0) else undefined;
        // Enough that a piece is never further than a fiftieth of a unit from the curve.
        const bend: f32 = switch (step) {
            'A' => @abs(arc.turn) * @sqrt(arc.radius),
            'C' => @sqrt(gap(from, .{ v[0], v[1] }) + gap(.{ v[0], v[1] }, .{ v[2], v[3] }) + gap(.{ v[2], v[3] }, at)),
            else => 0,
        };
        const pieces: usize = @max(1, @as(usize, @intFromFloat(@ceil(bend * 2.5))));
        var last = from;
        for (1..pieces + 1) |p| {
            const t = @as(f32, @floatFromInt(p)) / @as(f32, @floatFromInt(pieces));
            const next = if (p == pieces) at else if (step == 'C') cubic(from, .{ v[0], v[1] }, .{ v[2], v[3] }, at, t) else arc.point(t);
            out[n] = .{ last, next };
            n += 1;
            last = next;
        }
    }
    return out[0..n];
}

fn gap(a: Point, b: Point) f32 {
    return std.math.hypot(b[0] - a[0], b[1] - a[1]);
}

fn cubic(a: Point, b: Point, c: Point, d: Point, t: f32) Point {
    const u = 1 - t;
    var p: Point = undefined;
    for (&p, a, b, c, d) |*r, x0, x1, x2, x3| r.* = u * u * u * x0 + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t * x3;
    return p;
}

const Arc = struct {
    middle: Point,
    radius: f32,
    from: f32,
    turn: f32,

    fn init(a: Point, b: Point, r: f32, large: bool, clockwise: bool) Arc {
        const dx = b[0] - a[0];
        const dy = b[1] - a[1];
        const half = std.math.hypot(dx, dy) / 2;
        // From halfway between the ends to the middle; the circle grows when it can't reach both.
        const radius = @max(r, half);
        const off = @sqrt(radius * radius - half * half) / (2 * half) * @as(f32, if (large == clockwise) 1 else -1);
        const middle: Point = .{ (a[0] + b[0]) / 2 + dy * off, (a[1] + b[1]) / 2 - dx * off };

        const from = std.math.atan2(a[1] - middle[1], a[0] - middle[0]);
        var turn = std.math.atan2(b[1] - middle[1], b[0] - middle[0]) - from;
        if (clockwise and turn < 0) turn += std.math.tau;
        if (!clockwise and turn > 0) turn -= std.math.tau;
        return .{ .middle = middle, .radius = radius, .from = from, .turn = turn };
    }

    fn point(a: Arc, t: f32) Point {
        const angle = a.from + a.turn * t;
        return .{ a.middle[0] + a.radius * @cos(angle), a.middle[1] + a.radius * @sin(angle) };
    }
};

/// How far (x, y) is from the edge of what `segments` go around; below zero inside.
fn distance(segments: []const Segment, x: f32, y: f32) f32 {
    var nearest: f32 = std.math.floatMax(f32);
    var winding: i32 = 0;
    for (segments) |s| {
        const a, const b = s;
        const dx = b[0] - a[0];
        const dy = b[1] - a[1];
        const long = dx * dx + dy * dy;
        const t = if (long == 0) 0 else std.math.clamp(((x - a[0]) * dx + (y - a[1]) * dy) / long, 0, 1);
        const ex = x - a[0] - t * dx;
        const ey = y - a[1] - t * dy;
        nearest = @min(nearest, ex * ex + ey * ey);

        if ((a[1] <= y) != (b[1] <= y) and x < a[0] + (y - a[1]) / dy * dx) winding += if (dy > 0) 1 else -1;
    }
    return if (winding != 0) -@sqrt(nearest) else @sqrt(nearest);
}

const Pixel = struct { bright: f32 = 0, faint: f32 = 0, cut: f32 = 0, over: f32 = 0 };

/// How a part is drawn in the outline style; null for one only the two tones need.
fn outlined(look: Look) ?Look {
    return switch (look) {
        .body, .faint_body, .faint_line, .cut_line => .line,
        .cut_shape => .shape,
        .faint_shape => null,
        .shape, .line, .missing_line, .missing_shape, .slash => look,
    };
}

/// The side of the picture `draw` makes.
pub fn side(px: f32) usize {
    return @intFromFloat(@ceil(px));
}

/// `which`, `px` wide, as one byte of coverage a pixel.
pub fn draw(gpa: std.mem.Allocator, which: Icon, style: Style, px: f32) ![]u8 {
    const n = side(px);
    const k = px / GRID;
    const line = if (style == .outline) THIN else LINE;
    const pixels = try gpa.alloc(Pixel, n * n);
    defer gpa.free(pixels);
    @memset(pixels, .{});

    for (drawings.get(which)) |part| {
        const own_look, const shape = part;
        const look = if (style == .outline) outlined(own_look) orelse continue else own_look;
        var buf: [192]Segment = undefined;
        const segments: []const Segment = if (shape == .path) flatten(shape.path, &buf) else &.{};

        for (pixels, 0..) |*p, i| {
            const x = (@as(f32, @floatFromInt(i % n)) + 0.5) / k;
            const y = (@as(f32, @floatFromInt(i / n)) + 0.5) / k;
            const d = switch (shape) {
                .box => |b| canvas.sdBox(x - (b[0] + b[2]) / 2, y - (b[1] + b[3]) / 2, (b[2] - b[0]) / 2, (b[3] - b[1]) / 2, b[4]),
                .disc => |c| std.math.hypot(x - c[0], y - c[1]) - c[2],
                .path => distance(segments, x, y),
            };
            switch (look) {
                .body => p.bright = @max(p.bright, coverage(d - BODY, k)),
                .faint_body => p.faint = @max(p.faint, FAINT * coverage(d - BODY, k)),
                .shape => p.bright = @max(p.bright, coverage(d, k)),
                .faint_shape => p.faint = @max(p.faint, FAINT * coverage(d, k)),
                .line => p.bright = @max(p.bright, coverage(@abs(d) - line, k)),
                .faint_line => p.faint = @max(p.faint, FAINT * coverage(@abs(d) - line, k)),
                .missing_line => p.faint = @max(p.faint, MISSING * coverage(@abs(d) - line, k)),
                .missing_shape => p.faint = @max(p.faint, FAINT * coverage(if (style == .outline) @abs(d + line) - line else d, k)),
                .cut_shape => p.cut = @max(p.cut, coverage(d, k)),
                .cut_line => p.cut = @max(p.cut, coverage(@abs(d) - line, k)),
                .slash => {
                    p.cut = @max(p.cut, coverage(@abs(d) - SLASH_GAP, k));
                    p.over = @max(p.over, coverage(@abs(d) - line, k));
                },
            }
        }
    }

    const bits = try gpa.alloc(u8, n * n);
    for (bits, pixels) |*b, p| {
        const under = (p.bright + p.faint * (1 - p.bright)) * (1 - p.cut);
        b.* = @intFromFloat(@round(255 * @max(under, p.over)));
    }
    return bits;
}

fn coverage(d: f32, k: f32) f32 {
    return std.math.clamp(0.5 - d * k, 0, 1);
}

/// The side of a mask for `shrink`.
pub const LARGE = 96;

/// `mask`, one byte a pixel, brought from `LARGE` down to what `draw` makes.
pub fn shrink(gpa: std.mem.Allocator, mask: *const [LARGE * LARGE]u8, px: f32) ![]u8 {
    const n = side(px);
    const step = LARGE / px;
    const bits = try gpa.alloc(u8, n * n);
    for (bits, 0..) |*b, i| {
        const x = @as(f32, @floatFromInt(i % n)) * step;
        const y = @as(f32, @floatFromInt(i / n)) * step;

        var sum: f32 = 0;
        var row: usize = @intFromFloat(y);
        while (row < LARGE and @as(f32, @floatFromInt(row)) < y + step) : (row += 1) {
            var col: usize = @intFromFloat(x);
            while (col < LARGE and @as(f32, @floatFromInt(col)) < x + step) : (col += 1) {
                sum += shared(row, y, step) * shared(col, x, step) * @as(f32, @floatFromInt(mask[row * LARGE + col]));
            }
        }
        b.* = @intFromFloat(@min(255, @round(sum / (step * step))));
    }
    return bits;
}

/// How much of pixel `at` lies between `from` and `from + long`.
fn shared(at: usize, from: f32, long: f32) f32 {
    const a: f32 = @floatFromInt(at);
    return @min(a + 1, from + long) - @max(a, from);
}

test "a picture keeps its strength at every size" {
    const gpa = std.testing.allocator;
    const mask: [LARGE * LARGE]u8 = @splat(200);
    for ([_]f32{ 13, 16, 22.5, 24, 96, 130 }) |px| {
        const bits = try shrink(gpa, &mask, px);
        defer gpa.free(bits);
        try std.testing.expectEqual(side(px) * side(px), bits.len);
        try std.testing.expectApproxEqAbs(200, @as(f32, @floatFromInt(bits[bits.len / 2])), 1);
        try std.testing.expectApproxEqAbs(200, @as(f32, @floatFromInt(bits[0])), 1);
    }
}

test "the settings explain every icon's name" {
    const explained = @import("platform").config.explained;
    for (std.enums.values(Icon)) |which| {
        var words = std.mem.tokenizeAny(u8, explained, " \n");
        const found = while (words.next()) |word| {
            if (std.mem.eql(u8, word, @tagName(which))) break true;
        } else false;
        errdefer std.debug.print("icon {t}\n", .{which});
        try std.testing.expect(found);
    }
}

test "every icon has something bright and stays inside its square, in both styles" {
    for (std.enums.values(Icon)) |which| for (std.enums.values(Style)) |style| {
        const bits = try draw(std.testing.allocator, which, style, 24);
        defer std.testing.allocator.free(bits);

        errdefer std.debug.print("icon {t}, {t}\n", .{ which, style });
        try std.testing.expect(std.mem.max(u8, bits) > 180); // a thin line lies across two pixels
        for (0..24) |i| for ([_]usize{ i, 23 * 24 + i, i * 24, i * 24 + 23 }) |edge| try std.testing.expectEqual(0, bits[edge]);
    };
}

test "arcs go around the right side" {
    var buf: [64]Segment = undefined;
    // A circle of radius 8 in two arcs, then a quarter of it.
    const circle = flatten("M4 12A8 8 0 1 1 20 12A8 8 0 0 1 4 12Z", &buf);
    try std.testing.expectApproxEqAbs(-8, distance(circle, 12, 12), 0.05);
    try std.testing.expectApproxEqAbs(2, distance(circle, 12, 2), 0.05);

    const near = flatten("M12 4A8 8 0 0 1 20 12", &buf);
    try std.testing.expectApproxEqAbs(0, @abs(distance(near, 12 + 5.657, 12 - 5.657)), 0.05);
    const far = flatten("M12 4A8 8 0 1 0 20 12", &buf);
    try std.testing.expectApproxEqAbs(0, @abs(distance(far, 12 - 5.657, 12 + 5.657)), 0.05);
}
