//! Text through FreeType: faces loaded once, glyphs rendered to masks and
//! cached by (face, pixel size, codepoint, quarter of a pixel). No shaping:
//! glyphs advance one after another, which is right for Latin and Ethiopic.
const std = @import("std");
const ft = @import("ft");
const canvas = @import("canvas.zig");
const icons = @import("icons.zig");
const pixels = @import("pixels.zig");
const config = @import("platform").config;
const utf8 = @import("platform").utf8;

/// `text`, `medium` and `semibold` are the person's own font when there is one, else Geist.
/// Geist, `ethiopic` and `emoji` step in for letters the asked face lacks.
pub const Face = enum(u3) { text, medium, semibold, display, ethiopic, emoji, icons };

pub const Icon = icons.Icon;

/// Built in, in every weight.
const geist = @embedFile("geist.ttf");
const weights = [_]i32{ 400, 500, 600 };

/// The faces after Geist, in the order of `Face`.
const paths = [_][*:0]const u8{
    "/usr/share/fonts/apple-fonts/SF-Pro-Display-Semibold.otf",
    "/usr/share/fonts/noto/NotoSansEthiopic-Regular.ttf",
    "/usr/share/fonts/noto/NotoColorEmoji.ttf",
};

/// A letter is drawn at the nearest quarter of a pixel, which keeps small text evenly spaced.
const STEPS = 4;

const LOAD_NO_HINTING: i32 = 1 << 1;
const LOAD_NO_BITMAP: i32 = 1 << 3;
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
    /// Where the visible part starts and ends.
    ink: [2]f32 = .{ 0, 0 },
};

/// A face in a font file.
pub const File = struct { path: [:0]const u8, index: c_long };

/// Load with `fonts = try Fonts.init(...)` before drawing.
pub var fonts: Fonts = undefined;

pub const Fonts = struct {
    lib: ft.FT_Library,
    faces: [weights.len + paths.len]ft.FT_Face,
    /// In place of Geist.
    own: ?[weights.len]ft.FT_Face = null,
    icon_style: config.Icons = .two_tone,
    /// Icons from the person's own pictures.
    own_icons: std.EnumArray(Icon, ?*const [icons.LARGE * icons.LARGE]u8) = .initFill(null),
    arena: std.heap.ArenaAllocator,
    cache: std.AutoHashMapUnmanaged(u64, Glyph) = .empty,

    pub fn init(gpa: std.mem.Allocator) !Fonts {
        return load(gpa, paths);
    }

    /// A missing font must not keep a program from starting, least of all the lock.
    fn load(gpa: std.mem.Allocator, from: [paths.len][*:0]const u8) !Fonts {
        var self: Fonts = .{ .lib = null, .faces = @splat(null), .arena = .init(gpa) };
        if (ft.FT_Init_FreeType(&self.lib) != 0) return error.FreeTypeInit;
        for (weights, self.faces[0..weights.len]) |weight, *face| {
            if (ft.FT_New_Memory_Face(self.lib, geist, geist.len, 0, face) != 0) return error.FontLoad;
            var at: ft.FT_Fixed = weight << 16;
            if (ft.FT_Set_Var_Design_Coordinates(face.*, 1, &at) != 0) return error.FontLoad;
        }
        for (from, self.faces[weights.len..], weights.len..) |p, *face, i| {
            if (ft.FT_New_Face(self.lib, p, 0, face) == 0) continue;
            std.log.warn("can't load font {s}", .{p});

            // Emoji are drawn in their own way, which letters can't stand in for.
            face.* = if (i == @backingInt(Face.emoji)) null else self.faces[@backingInt(Face.semibold)];
        }
        return self;
    }

    /// Sets text in these, regular, medium and semibold; in Geist for null.
    /// What was there before stays when they can't be used.
    pub fn use(self: *Fonts, files: ?[weights.len]File) error{ Unreadable, NoLetters }!void {
        const next: ?[weights.len]ft.FT_Face = if (files) |all| opened: {
            var faces: [weights.len]ft.FT_Face = @splat(null);
            errdefer for (faces) |face| {
                if (face != null) _ = ft.FT_Done_Face(face);
            };
            for (all, &faces) |file, *face| {
                if (ft.FT_New_Face(self.lib, file.path, file.index, face) != 0) return error.Unreadable;
                if (face.*.*.face_flags & ft.FT_FACE_FLAG_SCALABLE == 0) return error.Unreadable;
                for ("Hx0") |letter| if (ft.FT_Get_Char_Index(face.*, letter) == 0) return error.NoLetters;
            }
            break :opened faces;
        } else null;

        if (self.own) |old| for (old) |face| {
            _ = ft.FT_Done_Face(face);
        };
        self.own = next;
        self.forget();
    }

    /// Drops everything drawn so far, after a change in how it's drawn.
    pub fn forget(self: *Fonts) void {
        self.cache = .empty;
        _ = self.arena.reset(.free_all);
    }

    fn keyOf(face: Face, px: f32, cp: u21, step: u2) u64 {
        const size26: u32 = @intFromFloat(@round(px * 64));
        return (@as(u64, @backingInt(face)) << 56) | (@as(u64, size26) << 24) | (@as(u64, step) << 21) | cp;
    }

    /// `step` quarters of a pixel to the right.
    fn glyph(self: *Fonts, face: Face, px: f32, cp: u21, step: u2) Glyph {
        const key = keyOf(face, px, cp, step);
        if (self.cache.get(key)) |g| return g;

        // A letter no font has is a blank of no width, not a box.
        const which = @backingInt(face);
        const own = if (self.own) |own| (if (which < own.len) own[which] else null) else null;
        const g = for ([_]ft.FT_Face{ own, self.faces[which], self.faces[@backingInt(Face.ethiopic)], self.faces[@backingInt(Face.emoji)] }) |f| {
            const idx = ft.FT_Get_Char_Index(f, cp);
            if (idx != 0) break self.render(f, px, idx, step) catch Glyph{};
        } else Glyph{};
        self.cache.put(self.arena.allocator(), key, g) catch {};
        return g;
    }

    fn render(self: *Fonts, f: ft.FT_Face, px: f32, idx: c_uint, step: u2) !Glyph {
        const is_emoji = f == self.faces[@backingInt(Face.emoji)];
        const alloc = self.arena.allocator();
        // The emoji are pictures of one size, shrunk to fit.
        if (is_emoji) {
            _ = ft.FT_Select_Size(f, 0);
        } else _ = ft.FT_Set_Char_Size(f, 0, @intFromFloat(@round(px * 64)), 72, 72);
        if (ft.FT_Load_Glyph(f, idx, LOAD_NO_HINTING | if (is_emoji) LOAD_COLOR else LOAD_NO_BITMAP) != 0) return error.Glyph;

        const slot = f.*.glyph;
        ft.FT_Outline_Translate(&slot.*.outline, @as(ft.FT_Pos, step) * (64 / STEPS), 0);
        if (ft.FT_Render_Glyph(slot, ft.FT_RENDER_MODE_NORMAL) != 0) return error.Glyph;
        const bm = slot.*.bitmap;
        const pitch: usize = @abs(bm.pitch);
        const adv = @as(f32, @floatFromInt(slot.*.advance.x)) / 64;

        if (is_emoji) {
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
                .ink = .{ 0, @floatFromInt(w) },
            };
        }

        const bits = try alloc.alloc(u8, bm.rows * bm.width);
        for (0..bm.rows) |r| @memcpy(bits[r * bm.width ..][0..bm.width], bm.buffer[r * pitch ..][0..bm.width]);
        const start = @as(f32, @floatFromInt(slot.*.metrics.horiBearingX)) / 64;
        const wide = @as(f32, @floatFromInt(slot.*.metrics.width)) / 64;
        return .{ .bits = bits, .w = bm.width, .h = bm.rows, .left = slot.*.bitmap_left, .top = slot.*.bitmap_top, .advance = adv, .ink = .{ start, start + wide } };
    }

    /// The advance of a codepoint, digits all as wide as '0' when `tabular`.
    fn advance(self: *Fonts, face: Face, px: f32, cp: u21, tabular: bool) f32 {
        return self.glyph(face, px, if (tabular and cp >= '0' and cp <= '9') '0' else cp, 0).advance;
    }

    pub fn width(self: *Fonts, face: Face, px: f32, s: []const u8, tabular: bool) f32 {
        var w: f32 = 0;
        var it = (std.unicode.Utf8View.init(s) catch return 0).iterator();
        while (it.nextCodepoint()) |cp| w += self.advance(face, px, cp, tabular);
        return w;
    }

    /// Where the visible part of `s` starts and ends, from where it's drawn. A "1"
    /// has more air at its sides than a "0", so the middle of `width` isn't what the eye sees.
    pub fn ink(self: *Fonts, face: Face, px: f32, s: []const u8, tabular: bool) [2]f32 {
        var start: ?f32 = null;
        var end: f32 = 0;
        var pen: f32 = 0;
        var it = (std.unicode.Utf8View.init(s) catch return .{ 0, 0 }).iterator();
        while (it.nextCodepoint()) |cp| {
            const g = self.glyph(face, px, cp, 0);
            const adv = self.advance(face, px, cp, tabular);
            const from = pen + (adv - g.advance) / 2;
            if (start == null) start = from + g.ink[0];
            end = from + g.ink[1];
            pen += adv;
        }
        return .{ start orelse 0, end };
    }

    /// Draws `s` from `x`, its capitals vertically centered on `cy`; returns the end x.
    pub fn drawMid(self: *Fonts, cv: *canvas.Canvas, face: Face, px: f32, x: f32, cy: f32, s: []const u8, col: canvas.Color, tabular: bool) f32 {
        const cap: f32 = @floatFromInt(self.glyph(face, px, 'H', 0).top);
        const base: i32 = @intFromFloat(@round(cy + cap / 2));
        var pen = x;
        var it = (std.unicode.Utf8View.init(s) catch return x).iterator();
        while (it.nextCodepoint()) |cp| {
            const adv = self.advance(face, px, cp, tabular);
            // A tabular digit sits centered in the '0'-wide cell.
            const from = pen + (adv - self.advance(face, px, cp, false)) / 2;
            const at: i32 = @intFromFloat(@round(from * STEPS));
            const g = self.glyph(face, px, cp, @intCast(@mod(at, STEPS)));
            const gx = @divFloor(at, STEPS) + g.left;
            if (g.colors.len > 0) {
                const r: canvas.Rect = .{ .x = @floatFromInt(gx), .y = @floatFromInt(base - g.top), .w = @floatFromInt(g.w), .h = @floatFromInt(g.h) };
                cv.image(.{ .w = g.w, .h = g.h, .px = g.colors }, r, 0);
            } else cv.mask(g.bits, g.w, g.h, gx, base - g.top, col);
            pen += adv;
        }
        return pen;
    }

    /// Where the visible part of an icon starts and ends, in its square.
    pub fn iconInk(self: *Fonts, which: Icon, px: f32) [2]f32 {
        const bits = self.iconBits(which, px) orelse return .{ 0, px };
        const n = icons.side(px);
        var start = n;
        var end: usize = 0;
        for (bits, 0..) |b, i| if (b > 50) {
            start = @min(start, i % n);
            end = @max(end, i % n + 1);
        };
        return if (end == 0) .{ 0, px } else .{ @floatFromInt(start), @floatFromInt(end) };
    }

    /// Draws an icon `px` wide from `x`, its square centered on `cy`.
    pub fn icon(self: *Fonts, cv: *canvas.Canvas, which: Icon, px: f32, x: f32, cy: f32, col: canvas.Color) void {
        const bits = self.iconBits(which, px) orelse return;
        const n = icons.side(px);
        cv.mask(bits, n, n, @intFromFloat(@round(x)), @intFromFloat(@round(cy - px / 2)), col);
    }

    fn iconBits(self: *Fonts, which: Icon, px: f32) ?[]const u8 {
        const alloc = self.arena.allocator();
        const key = keyOf(.icons, px, @backingInt(which), 0);
        if (self.cache.get(key)) |g| return g.bits;
        const bits = (if (self.own_icons.get(which)) |mask| icons.shrink(alloc, mask, px) else icons.draw(alloc, which, self.icon_style, px)) catch return null;
        self.cache.put(alloc, key, .{ .bits = bits }) catch {};
        return bits;
    }

    /// The longest prefix of `s` that fits `max` px, with "…" when cut.
    pub fn fit(self: *Fonts, face: Face, px: f32, s: []const u8, max: f32, out: []u8) []const u8 {
        if (self.width(face, px, s, true) <= max) return s;
        const ell = "…";
        const room = max - self.width(face, px, ell, true);
        const n = @min(self.prefix(face, px, s, room), out.len - ell.len);
        const end = utf8.whole(s, n);
        @memcpy(out[0..end], s[0..end]);
        @memcpy(out[end..][0..ell.len], ell);
        return out[0 .. end + ell.len];
    }

    /// How many bytes of `s` fit in `max` px, with tabular digits as `Pen` draws them.
    fn prefix(self: *Fonts, face: Face, px: f32, s: []const u8, max: f32) usize {
        var w: f32 = 0;
        var it = (std.unicode.Utf8View.init(s) catch return 0).iterator();
        while (true) {
            const at = it.i;
            w += self.advance(face, px, it.nextCodepoint() orelse return s.len, true);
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

test "lines with many digits are as wide as they are drawn" {
    var f = try Fonts.load(std.testing.allocator, @splat("/nowhere.ttf"));
    defer f.arena.deinit();
    const s = "(2511****1111) on 11/12/2026 17:11:11. Your transaction number is 11";
    const max = f.width(.text, 14, s, false) * 0.6;

    var lines: [4][]const u8 = undefined;
    for (f.wrap(.text, 14, s, max, &lines)) |line| try std.testing.expect(f.width(.text, 14, line, true) <= max);
    var buf: [128]u8 = undefined;
    try std.testing.expect(f.width(.text, 14, f.fit(.text, 14, s, max, &buf), true) <= max);
}

test "missing fonts are drawn with the built-in one" {
    var f = try Fonts.load(std.testing.allocator, @splat("/nowhere.ttf"));
    defer f.arena.deinit();
    try std.testing.expect(f.width(.semibold, 14, "abc", false) > 0);
    try std.testing.expectEqual(f.width(.semibold, 14, "abc", false), f.width(.display, 14, "abc", false));
    try std.testing.expectEqual(@as(f32, 0), f.width(.text, 14, "\u{1F600}", false));
    try std.testing.expect(f.width(.semibold, 14, "abc", false) > f.width(.text, 14, "abc", false));
}

test "another font takes over, one that can't is refused, and Geist comes back" {
    var f = try Fonts.load(std.testing.allocator, paths);
    defer f.arena.deinit();
    const before = f.width(.text, 14, "Hello", false);

    const other: File = .{ .path = "src/draw/geist.ttf", .index = 9 << 16 }; // its boldest
    const ethiopic: File = .{ .path = std.mem.span(paths[1]), .index = 0 };
    try std.testing.expectError(error.Unreadable, f.use(.{ other, other, .{ .path = "/nowhere.ttf", .index = 0 } }));
    try std.testing.expectError(error.NoLetters, f.use(@splat(ethiopic)));
    try std.testing.expectEqual(before, f.width(.text, 14, "Hello", false));

    try f.use(@splat(other));
    try std.testing.expect(f.width(.text, 14, "Hello", false) != before);
    try std.testing.expectEqual(f.width(.text, 14, "Hello", false), f.width(.semibold, 14, "Hello", false));
    try f.use(null);
    try std.testing.expectEqual(before, f.width(.text, 14, "Hello", false));
}

test "the visible part of a number is narrower than the number, and starts late for a 1" {
    var f = try Fonts.load(std.testing.allocator, paths);
    defer f.arena.deinit();
    const wide = f.width(.semibold, 15, "100", true);
    const ink = f.ink(.semibold, 15, "100", true);
    try std.testing.expect(ink[0] > 0 and ink[1] < wide);
    try std.testing.expect(ink[0] > wide - ink[1]);
    try std.testing.expectEqual([2]f32{ 0, 0 }, f.ink(.text, 15, "", true));
}
