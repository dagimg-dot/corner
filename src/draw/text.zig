//! Text through FreeType: faces loaded once, glyphs rendered to masks and
//! cached by (face, pixel size, codepoint). No shaping: glyphs advance one
//! after another, which is right for Latin and Ethiopic.
const std = @import("std");
const ft = @import("ft");
const canvas = @import("canvas.zig");
const pixels = @import("pixels.zig");
const utf8 = @import("platform").utf8;

/// `ethiopic` and `emoji` step in for letters the asked face lacks.
pub const Face = enum(u3) { text, medium, semibold, display, ethiopic, emoji, icons };

/// Tabler icons, by their codepoint in the font.
pub const Icon = enum(u21) {
    alert = 0xea06,
    battery = 0xea30,
    bell = 0xea35,
    bell_off = 0xece9,
    bluetooth = 0xea37,
    check = 0xea5e,
    chevron_down = 0xea5f,
    chevron_left = 0xea60,
    chevron_right = 0xea61,
    coffee = 0xef0e,
    contrast = 0xec4e,
    cpu = 0xef8e,
    device_speaker = 0xea8b,
    download = 0xea96,
    headphones = 0xeabd,
    keyboard = 0xebd6,
    laptop = 0xeb64,
    logout = 0xeba8,
    restart = 0xeb15,
    lock = 0xeae2,
    memory = 0xea88,
    message = 0xeaef,
    microphone = 0xeaf0,
    moon = 0xeaf8,
    mouse = 0xeaf9,
    music = 0xeafc,
    next = 0xed49,
    pause = 0xed45,
    phone = 0xea8a,
    photo = 0xeb0a,
    play = 0xed46,
    plus = 0xeb0b,
    power = 0xeb0d,
    previous = 0xed48,
    sun = 0xf236,
    terminal = 0xebef,
    volume = 0xeb51,
    volume_low = 0xeb4f,
    volume_none = 0xeb50,
    volume_off = 0xf1c3,
    wifi = 0xeb52,
    wifi_0 = 0xeba3,
    wifi_1 = 0xeba4,
    wifi_2 = 0xeba5,
    wifi_off = 0xecfa,
    x = 0xeb55,
};

const tabler = @embedFile("tabler.ttf");

/// In the order of `Face`; the icons are built in.
const paths = [6][*:0]const u8{
    "/usr/share/fonts/apple-fonts/SF-Pro-Text-Regular.otf",
    "/usr/share/fonts/apple-fonts/SF-Pro-Text-Medium.otf",
    "/usr/share/fonts/apple-fonts/SF-Pro-Text-Semibold.otf",
    "/usr/share/fonts/apple-fonts/SF-Pro-Display-Semibold.otf",
    "/usr/share/fonts/noto/NotoSansEthiopic-Regular.ttf",
    "/usr/share/fonts/noto/NotoColorEmoji.ttf",
};

const LOAD_NO_HINTING: i32 = 1 << 1;
const LOAD_RENDER: i32 = 1 << 2;
const LOAD_COLOR: i32 = 1 << 20;

const Glyph = struct {
    /// One byte a pixel; empty for a blank.
    bits: []u8 = &.{},
    /// An emoji instead: its own colours.
    colors: []u32 = &.{},
    w: usize = 0,
    h: usize = 0,
    left: i32 = 0,
    top: i32 = 0,
    advance: f32 = 0,
};

/// Load with `fonts = try Fonts.init(...)` before drawing.
pub var fonts: Fonts = undefined;

pub const Fonts = struct {
    lib: ft.FT_Library,
    faces: [7]ft.FT_Face,
    arena: std.heap.ArenaAllocator,
    cache: std.AutoHashMapUnmanaged(u64, Glyph) = .empty,

    pub fn init(gpa: std.mem.Allocator) !Fonts {
        return load(gpa, paths);
    }

    /// Only `text` has to be there: a missing font must not keep a program from
    /// starting, least of all the lock.
    fn load(gpa: std.mem.Allocator, from: [paths.len][*:0]const u8) !Fonts {
        var self: Fonts = .{ .lib = null, .faces = @splat(null), .arena = .init(gpa) };
        if (ft.FT_Init_FreeType(&self.lib) != 0) return error.FreeTypeInit;
        for (from, self.faces[0..from.len], 0..) |p, *face, i| {
            if (ft.FT_New_Face(self.lib, p, 0, face) == 0) continue;
            std.log.warn("can't load font {s}", .{p});
            if (i == @backingInt(Face.text)) return error.FontLoad;

            // Emoji are drawn in their own way, which letters can't stand in for.
            face.* = if (i == @backingInt(Face.emoji)) null else self.faces[@backingInt(Face.text)];
        }
        const icons = &self.faces[@backingInt(Face.icons)];
        if (ft.FT_New_Memory_Face(self.lib, tabler, tabler.len, 0, icons) != 0) return error.FontLoad;
        return self;
    }

    fn glyph(self: *Fonts, face: Face, px: f32, cp: u21) Glyph {
        const size26: u32 = @intFromFloat(@round(px * 64));
        const key = (@as(u64, @backingInt(face)) << 56) | (@as(u64, size26) << 24) | cp;
        if (self.cache.get(key)) |g| return g;

        // A letter no font has is a blank of no width, not a box.
        const g = for ([_]Face{ face, .ethiopic, .emoji }) |f| {
            const idx = ft.FT_Get_Char_Index(self.faces[@backingInt(f)], cp);
            if (idx != 0) break self.render(f, px, idx) catch Glyph{};
        } else Glyph{};
        self.cache.put(self.arena.allocator(), key, g) catch {};
        return g;
    }

    fn render(self: *Fonts, face: Face, px: f32, idx: c_uint) !Glyph {
        const f = self.faces[@backingInt(face)];
        const alloc = self.arena.allocator();
        // The emoji are pictures of one size, shrunk to fit.
        if (face == .emoji) {
            _ = ft.FT_Select_Size(f, 0);
        } else _ = ft.FT_Set_Char_Size(f, 0, @intFromFloat(@round(px * 64)), 72, 72);
        if (ft.FT_Load_Glyph(f, idx, LOAD_RENDER | LOAD_NO_HINTING | LOAD_COLOR) != 0) return error.Glyph;

        const slot = f.*.glyph;
        const bm = slot.*.bitmap;
        const pitch: usize = @abs(bm.pitch);
        const adv = @as(f32, @floatFromInt(slot.*.advance.x)) / 64;

        if (face == .emoji) {
            const k = px / @as(f32, @floatFromInt(f.*.size.*.metrics.y_ppem));
            const w: usize = @intFromFloat(@ceil(@as(f32, @floatFromInt(bm.width)) * k));
            const h: usize = @intFromFloat(@ceil(@as(f32, @floatFromInt(bm.rows)) * k));
            const src = bm.buffer[0 .. pitch * bm.rows];
            return .{
                .colors = try pixels.shrink(alloc, .{ .bytes = src, .w = bm.width, .h = bm.rows, .stride = pitch, .order = .bgra_premultiplied }, w, h),
                .w = w,
                .h = h,
                .left = 0,
                .top = @intFromFloat(@round(@as(f32, @floatFromInt(slot.*.bitmap_top)) * k)),
                .advance = adv * k,
            };
        }

        const bits = try alloc.alloc(u8, bm.rows * bm.width);
        for (0..bm.rows) |r| @memcpy(bits[r * bm.width ..][0..bm.width], bm.buffer[r * pitch ..][0..bm.width]);
        return .{ .bits = bits, .w = bm.width, .h = bm.rows, .left = slot.*.bitmap_left, .top = slot.*.bitmap_top, .advance = adv };
    }

    /// The advance of a codepoint, digits all as wide as '0' when `tabular`.
    fn advance(self: *Fonts, face: Face, px: f32, cp: u21, tabular: bool) f32 {
        return self.glyph(face, px, if (tabular and cp >= '0' and cp <= '9') '0' else cp).advance;
    }

    pub fn width(self: *Fonts, face: Face, px: f32, s: []const u8, tabular: bool) f32 {
        var w: f32 = 0;
        var it = (std.unicode.Utf8View.init(s) catch return 0).iterator();
        while (it.nextCodepoint()) |cp| w += self.advance(face, px, cp, tabular);
        return w;
    }

    /// Draws `s` from `x`, its capitals vertically centered on `cy`; returns the end x.
    pub fn drawMid(self: *Fonts, cv: *canvas.Canvas, face: Face, px: f32, x: f32, cy: f32, s: []const u8, col: canvas.Color, tabular: bool) f32 {
        const cap: f32 = @floatFromInt(self.glyph(face, px, 'H').top);
        const base: i32 = @intFromFloat(@round(cy + cap / 2));
        var pen = x;
        var it = (std.unicode.Utf8View.init(s) catch return x).iterator();
        while (it.nextCodepoint()) |cp| {
            const adv = self.advance(face, px, cp, tabular);
            const g = self.glyph(face, px, cp);
            // A tabular digit sits centered in the '0'-wide cell.
            const gx = @as(i32, @intFromFloat(@round(pen + (adv - g.advance) / 2))) + g.left;
            if (g.colors.len > 0) {
                const r: canvas.Rect = .{ .x = @floatFromInt(gx), .y = @floatFromInt(base - g.top), .w = @floatFromInt(g.w), .h = @floatFromInt(g.h) };
                cv.image(.{ .w = g.w, .h = g.h, .px = g.colors }, r, 0);
            } else cv.mask(g.bits, g.w, g.h, gx, base - g.top, col);
            pen += adv;
        }
        return pen;
    }

    /// Draws an icon `px` wide from `x`, its square centered on `cy`.
    pub fn icon(self: *Fonts, cv: *canvas.Canvas, which: Icon, px: f32, x: f32, cy: f32, col: canvas.Color) void {
        const g = self.glyph(.icons, px, @backingInt(which));
        const f = self.faces[@backingInt(Face.icons)];
        const middle = @as(f32, @floatFromInt(f.*.ascender + f.*.descender)) / 2 / @as(f32, @floatFromInt(f.*.units_per_EM));
        const left: i32 = @intFromFloat(@round(x));
        const baseline: i32 = @intFromFloat(@round(cy + middle * px));
        cv.mask(g.bits, g.w, g.h, left + g.left, baseline - g.top, col);
    }

    /// The longest prefix of `s` that fits `max` px, with "…" when cut.
    pub fn fit(self: *Fonts, face: Face, px: f32, s: []const u8, max: f32, out: []u8) []const u8 {
        if (self.width(face, px, s, false) <= max) return s;
        const ell = "…";
        const room = max - self.width(face, px, ell, false);
        const n = @min(self.prefix(face, px, s, room), out.len - ell.len);
        const end = utf8.whole(s, n);
        @memcpy(out[0..end], s[0..end]);
        @memcpy(out[end..][0..ell.len], ell);
        return out[0 .. end + ell.len];
    }

    /// How many bytes of `s` fit in `max` px.
    fn prefix(self: *Fonts, face: Face, px: f32, s: []const u8, max: f32) usize {
        var w: f32 = 0;
        var it = (std.unicode.Utf8View.init(s) catch return 0).iterator();
        while (true) {
            const at = it.i;
            w += self.advance(face, px, it.nextCodepoint() orelse return s.len, false);
            if (w > max) return at;
        }
    }

    /// Breaks `s` into at most `out.len` lines of `max` px, between words where
    /// it can. The last line holds everything left, for `fit` to cut.
    pub fn wrap(self: *Fonts, face: Face, px: f32, s: []const u8, max: f32, out: [][]const u8) [][]const u8 {
        var rest = s;
        var n: usize = 0;
        while (rest.len > 0 and n < out.len) : (n += 1) {
            const newline = std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
            var end = self.prefix(face, px, rest[0..newline], max);
            if (end < newline) {
                if (n == out.len - 1) end = newline else if (std.mem.lastIndexOfScalar(u8, rest[0 .. end + 1], ' ')) |space| {
                    if (space > 0) end = space;
                } else if (end == 0) end = newline; // narrower than one letter
            }
            out[n] = rest[0..end];
            rest = std.mem.trimStart(u8, rest[end..], " \n");
        }
        return out[0..n];
    }
};

test "wrapping breaks between words, splits long ones and keeps the rest on the last line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var f = try Fonts.init(arena.allocator());
    const w = f.width(.text, 14, "hello world", false) + 1;
    var buf: [3][]const u8 = undefined;

    const lines = f.wrap(.text, 14, "hello world again\nand on and on and on", w, &buf);
    try std.testing.expectEqual(3, lines.len);
    try std.testing.expectEqualStrings("hello world", lines[0]);
    try std.testing.expectEqualStrings("again", lines[1]);
    try std.testing.expectEqualStrings("and on and on and on", lines[2]);

    for (f.wrap(.text, 14, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", w, buf[0..2])) |l| try std.testing.expect(l.len > 5);
    try std.testing.expectEqual(0, f.wrap(.text, 14, "", w, &buf).len);
}

test "missing fonts are drawn with the text font" {
    var from: [paths.len][*:0]const u8 = @splat("/nowhere.ttf");
    from[0] = paths[0];
    var f = try Fonts.load(std.testing.allocator, from);
    defer f.arena.deinit();
    try std.testing.expect(f.width(.semibold, 14, "abc", false) > 0);
    try std.testing.expectEqual(f.width(.text, 14, "abc", false), f.width(.display, 14, "abc", false));
    try std.testing.expectEqual(@as(f32, 0), f.width(.text, 14, "\u{1F600}", false));
    try std.testing.expectError(error.FontLoad, Fonts.load(std.testing.allocator, @splat("/nowhere.ttf")));
}
