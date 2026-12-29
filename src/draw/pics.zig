//! Pictures: app icons, faces, album covers. Another program decodes each one
//! at the size it's shown, so no picture library stays in memory. Those who
//! show the same picture share it.
const std = @import("std");
const job = @import("platform").job;
const loop = @import("platform").loop;
const pixels = @import("pixels.zig");
const Picture = @import("canvas.zig").Picture;

const gpa = std.heap.c_allocator;
pub const script = @embedFile("picture.sh");

pub const Pic = struct {
    key: []const u8,
    w: usize,
    h: usize,
    px: []u32 = &.{},
    state: enum { loading, ready, missing } = .loading,
    users: usize = 1,

    /// Null while there's nothing to see, also when it came without pixels.
    pub fn picture(p: *const Pic) ?Picture {
        return if (p.px.len > 0) .{ .w = p.w, .h = p.h, .px = p.px } else null;
    }
};

var all: std.ArrayList(*Pic) = .empty;

/// Called each time a picture is ready, or turns out to be missing.
pub var changed: *const fn () void = loop.nothing;

/// The first of `names` that is a picture, `w` x `h` pixels. A name is a path,
/// a web address, an app or an icon. Give it back with `drop`.
pub fn get(names: []const []const u8, w: usize, h: usize, fit: enum { cover, contain }) ?*Pic {
    return find(names, w, h, @tagName(fit)) catch null;
}

fn find(names: []const []const u8, w: usize, h: usize, fit: []const u8) !*Pic {
    var argv: [12][]const u8 = undefined;
    var size_buf: [24]u8 = undefined;
    const size = try std.fmt.bufPrint(&size_buf, "{d}x{d}", .{ w, h });
    const head = [_][]const u8{ "sh", "-c", script, "picture", size, fit };
    @memcpy(argv[0..head.len], &head);
    const n = @min(names.len, argv.len - head.len);
    var decoded: [6][1024]u8 = undefined;
    for (argv[head.len..][0..n], names[0..n], decoded[0..n]) |*to, name, *buf| to.* = plainPath(name, buf);
    const args = argv[0 .. head.len + n];

    const key = try std.mem.join(gpa, "\n", args[4..]);
    for (all.items) |p| if (std.mem.eql(u8, p.key, key)) {
        gpa.free(key);
        p.users += 1;
        return p;
    };

    const p = try gpa.create(Pic);
    p.* = .{ .key = key, .w = w, .h = h };
    try all.append(gpa, p);
    _ = job.run(args, "", loaded, @intFromPtr(p));
    return p;
}

/// A picture from pixels already here: `px` now belongs to it.
pub fn own(px: []u32, w: usize, h: usize) !*Pic {
    const p = try gpa.create(Pic);
    p.* = .{ .key = "", .w = w, .h = h, .px = px, .state = .ready };
    try all.append(gpa, p);
    return p;
}

/// One more who shows it, and gives it back with `drop`.
pub fn keep(pic: ?*Pic) ?*Pic {
    if (pic) |p| p.users += 1;
    return pic;
}

pub fn drop(pic: ?*Pic) void {
    const p = pic orelse return;
    p.users -= 1;
    if (p.users == 0 and p.state != .loading) free(p); // one still loading goes when it's done
}

/// A picture that follows its name: asked for anew only when that changes.
pub const Held = struct {
    pic: ?*Pic = null,
    name: [512]u8 = undefined,
    len: usize = 0,

    /// The picture called `name`, `side` pixels square; null until it's there.
    pub fn follow(h: *Held, name: []const u8, side: usize) ?Picture {
        const short = name[0..@min(name.len, h.name.len)];
        const same = h.pic != null and h.pic.?.w == side and std.mem.eql(u8, h.name[0..h.len], short);
        if (!same) {
            h.forget();
            @memcpy(h.name[0..short.len], short);
            h.len = short.len;
            if (name.len > 0) h.pic = get(&.{name}, side, side, .cover);
        }
        return if (h.pic) |p| p.picture() else null;
    }

    pub fn forget(h: *Held) void {
        drop(h.pic);
        h.pic = null;
    }
};

fn free(p: *Pic) void {
    _ = all.swapRemove(std.mem.indexOfScalar(*Pic, all.items, p).?);
    gpa.free(p.key);
    gpa.free(p.px);
    gpa.destroy(p);
}

fn loaded(arg: usize, _: bool, out: []const u8) void {
    const p: *Pic = @ptrFromInt(arg);
    p.state = .missing;
    if (out.len == p.w * p.h * 4) if (gpa.alloc(u32, p.w * p.h)) |px| {
        for (px, 0..) |*to, i| to.* = pixels.premultiply(out[i * 4 ..][0..4].*);
        p.px = px;
        p.state = .ready;
    } else |_| {};

    if (p.users == 0) return free(p);
    changed();
}

/// "file:///a%20b" to "/a b"; anything else stays as it is.
fn plainPath(name: []const u8, buf: []u8) []const u8 {
    const scheme = "file://";
    if (!std.mem.startsWith(u8, name, scheme) or name.len > buf.len) return name;
    return std.Uri.percentDecodeBackwards(buf, name[scheme.len..]);
}

test "a picture without pixels is none, and one that's kept stays" {
    const empty = try own(&.{}, 0, 0);
    try std.testing.expectEqual(null, empty.picture());
    drop(empty);

    const p = try own(try gpa.dupe(u32, &.{7}), 1, 1);
    drop(keep(p));
    try std.testing.expectEqual(7, p.picture().?.px[0]);
    drop(p);
    try std.testing.expectEqual(0, all.items.len);
}

test "file addresses" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("/a b/ሰ.png", plainPath("file:///a%20b/%E1%88%B0.png", &buf));
    try std.testing.expectEqualStrings("spotify", plainPath("spotify", &buf));
}
