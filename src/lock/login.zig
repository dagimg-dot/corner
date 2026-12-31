//! The photo, the name and the password field, and the password itself until it
//! has been checked.
const std = @import("std");
const canvas = @import("draw").canvas;
const text = @import("draw").text;
const utf8 = @import("platform").utf8;
const pics = @import("draw").pics;
const surface = @import("draw").surface;
const keyboard = @import("platform").keyboard;
const job = @import("platform").job;
const c = @import("platform").c;
const auth = @import("auth.zig");
const part = @import("part.zig");
const Base = part.Base;
const Part = part.Part;
const Surface = surface.Surface;
const Pen = surface.Pen;

const gpa = std.heap.c_allocator;
const white: canvas.Color = .hex(0xffffff);

/// Called when the password was right.
pub var accepted: *const fn () void = undefined;
/// Whether the lock may be opened: not before every screen is covered.
pub var ready = false;

/// The only place the password is ever kept.
pub var password: [auth.MAX]u8 = @splat(0);
var typed: usize = 0;
var checking = false;
/// What went wrong with the last try.
var trouble: [200]u8 = undefined;
var trouble_len: usize = 0;
var shown: ?*Login = null;

pub const Login = struct {
    piece: Part,
    field: part.Pane,
    face: ?*pics.Pic,
    /// Seconds since a wrong try; the field shakes for the first half.
    since: f32 = 10,
    turn: f32 = 0,

    const W = 260;
    const H = 172;
    const FIELD: canvas.Rect = .{ .x = (W - 166) / 2, .y = 99, .w = 166, .h = 28 };
    const FACE = 50;

    pub fn create(base: *Base) !*Login {
        const l = try gpa.create(Login);
        errdefer gpa.destroy(l);
        l.* = .{ .piece = undefined, .field = undefined, .face = null };
        try l.piece.create(base, &login_view, .{ .x = -W / 2, .y = 945 - 39 - 168, .w = W, .h = H });
        errdefer l.piece.destroy();
        l.field = try l.piece.pane(FIELD, 100);

        if (auth.user()) |me| {
            var a: [160]u8 = undefined;
            var b: [160]u8 = undefined;
            const side: usize = @intFromFloat(@round(FACE * base.unit() * base.root.scale()));
            l.face = pics.get(&.{
                std.fmt.bufPrint(&a, "{s}/.face", .{c.getenv("HOME") orelse me.home}) catch "",
                std.fmt.bufPrint(&b, "/usr/share/sddm/faces/{s}.face.icon", .{me.name}) catch "",
            }, side, side, .cover);
        }
        l.piece.show();
        shown = l;
        return l;
    }

    pub fn destroy(l: *Login) void {
        shown = null;
        pics.drop(l.face);
        gpa.free(l.field.px);
        l.piece.destroy();
        gpa.destroy(l);
    }
};

const login_view: surface.View = .{ .paint = paintLogin, .step = stepLogin, .closed = part.never };

fn paintLogin(on: *Surface, view_pen: Pen) void {
    const l: *Login = @fieldParentPtr("piece", @as(*Part, @fieldParentPtr("on", on)));
    const shake: f32 = if (l.since < 0.48) -9 * @sin(l.since / 0.16 * 2 * std.math.pi) else 0;
    const pen = part.layout(view_pen, &l.piece).at(shake, 0);
    const mid = Login.W / 2;

    const face: canvas.Rect = .{ .x = mid - Login.FACE / 2, .y = 0, .w = Login.FACE, .h = Login.FACE };
    const me = auth.user();
    const name = if (me) |m| std.mem.sliceTo(std.mem.span(if (m.about[0] != 0) m.about else m.name), ',') else "";
    if (if (l.face) |f| f.picture() else null) |p| pen.image(p, face, Login.FACE / 2) else {
        pen.box(face, Login.FACE / 2, white.alpha(0.35));
        pen.writeMid(.semibold, 22, mid, Login.FACE / 2, name[0..utf8.whole(name, @min(name.len, 1))], white);
    }
    pen.writeMid(.semibold, 14, mid, 75, name, white);

    const f = Login.FIELD;
    const cy = f.y + f.h / 2;
    l.field.draw(pen, shake);
    const left = f.x + 13;
    if (typed == 0) {
        pen.box(.{ .x = left, .y = cy - 8, .w = 1.5, .h = 16 }, 0.75, white);
        _ = pen.write(.medium, 13, left + 1, cy, "Enter Password", white.alpha(0.8));
    } else {
        // The last ones that fit.
        const dots = @min(count(password[0..typed]), 13);
        for (0..dots) |i| pen.box(.{ .x = left + @as(f32, @floatFromInt(i)) * 9, .y = cy - 3, .w = 6, .h = 6 }, 3, white);
        if (!checking) {
            pen.box(.{ .x = left + @as(f32, @floatFromInt(dots)) * 9, .y = cy - 8, .w = 1.5, .h = 16 }, 0.75, white);
            const go: canvas.Rect = .{ .x = f.x + f.w - 24, .y = cy - 10, .w = 20, .h = 20 };
            const over = part.hit(view_pen, &l.piece, go, .{ .click = clickedGo });
            pen.box(go, 10, white.alpha(if (over) 0.45 else 0.28));
            pen.icon(.chevron_right, 14, go.x + 10, cy, white);
        }
    }
    if (checking) for (0..8) |i| {
        const n: f32 = @floatFromInt(i);
        const a = n / 8 * 2 * std.math.pi;
        const age = @mod(n / 8 - l.turn, 1);
        pen.box(.{ .x = f.x + f.w - 14 + 5.5 * @cos(a) - 1, .y = cy + 5.5 * @sin(a) - 1, .w = 2, .h = 2 }, 1, white.alpha(0.2 + 0.8 * age));
    };

    var note: [240]u8 = undefined;
    var lines: [2][]const u8 = undefined;
    const size = 11;
    for (text.fonts.wrap(.semibold, size * pen.s, message(&note), 240 * pen.s, &lines), 0..) |line, i| {
        pen.writeMid(.semibold, size, mid, 142 + 15 * @as(f32, @floatFromInt(i)), line, white);
    }
}

/// What to say below the field: the trouble first, then what may cause some.
fn message(buf: []u8) []const u8 {
    if (trouble_len > 0) return trouble[0..trouble_len];
    const caps = if (keyboard.capsLock()) "Caps Lock is on" else "";
    const layout_name = keyboard.layout() orelse return caps;
    return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ caps, if (caps.len > 0) ", " else "", layout_name }) catch caps;
}

fn stepLogin(on: *Surface, dt: f32) bool {
    const l: *Login = @fieldParentPtr("piece", @as(*Part, @fieldParentPtr("on", on)));
    l.since += dt;
    l.turn = @mod(l.turn + dt / 0.9, 1);
    return checking or l.since < 0.5;
}

pub fn draw() void {
    if (shown) |l| l.piece.on.draw();
}

fn count(typed_so_far: []const u8) usize {
    var n: usize = 0;
    for (typed_so_far) |b| n += @intFromBool(b & 0xC0 != 0x80);
    return n;
}

pub fn onKey(_: *Surface, key: keyboard.Key) void {
    if (checking or !ready) return;
    trouble_len = 0;
    switch (key) {
        .text => |t| if (typed + t.len <= password.len) {
            @memcpy(password[typed..][0..t.len], t);
            typed += t.len;
        },
        .backspace => {
            const end = utf8.whole(&password, typed -| 1);
            wipe(end);
        },
        .escape => wipe(0),
        .enter => return submit(),
    }
    draw();
}

/// Forgets what was typed after the first `keep` bytes.
fn wipe(keep: usize) void {
    std.crypto.secureZero(u8, password[keep..]);
    typed = keep;
}

fn clickedGo(_: usize) void {
    submit();
}

fn submit() void {
    if (typed == 0 or checking or !ready) return;
    checking = true;
    const dots = count(password[0..typed]); // they stay until the answer
    // Our own program again, even if the file was replaced meanwhile.
    const started = job.run(&.{ "/proc/self/exe", if (auth.at_login) "login" else "lock", "check-password" }, password[0..typed], answered, 0);
    wipe(0);
    if (started != null) typed = dots else complain("Couldn't check the password. Try again.");
    draw();
}

fn answered(_: usize, right: bool, said: []const u8) void {
    checking = false;
    if (right) {
        ready = false;
        return accepted();
    }

    const why = std.mem.trim(u8, said, " \n");
    const line = if (why.len > 0) why else "Incorrect password. Try again.";
    typed = 0;
    if (shown) |l| l.since = 0;
    complain(line);
}

/// Says it below the field.
pub fn complain(line: []const u8) void {
    trouble_len = utf8.whole(line, trouble.len);
    @memcpy(trouble[0..trouble_len], line[0..trouble_len]);
    draw();
}

test "deleting takes a whole letter, and leaves nothing behind" {
    const name = "aሰb";
    @memcpy(password[0..name.len], name);
    typed = name.len;
    wipe(utf8.whole(&password, typed - 1));
    try std.testing.expectEqual(2, count(password[0..typed]));
    wipe(utf8.whole(&password, typed - 1));
    try std.testing.expectEqual(1, typed);
    for (password[1..]) |b| try std.testing.expectEqual(0, b);
}

test "only a right answer opens the lock, once, and only when it may" {
    const seen = struct {
        var opened: usize = 0;
        fn open() void {
            opened += 1;
        }
    };
    accepted = seen.open;
    typed = 3;
    submit(); // the screens aren't covered yet
    try std.testing.expect(!checking);

    ready = true;
    checking = true;
    answered(0, false, "");
    try std.testing.expectEqual(0, seen.opened);
    try std.testing.expectEqual(0, typed);
    try std.testing.expect(ready and trouble_len > 0);

    answered(0, true, "");
    try std.testing.expectEqual(1, seen.opened);
    try std.testing.expect(!ready);
}
