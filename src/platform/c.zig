//! The libc calls the shell makes, declared by hand so the std API churn
//! between Zig releases never touches the event loop.
const std = @import("std");

pub const pollfd = extern struct { fd: c_int, events: c_short, revents: c_short = 0 };
pub const POLLIN: c_short = 0x001;
pub const POLLOUT: c_short = 0x004;
pub const POLLERR: c_short = 0x008;
pub const POLLHUP: c_short = 0x010;

pub const timespec = extern struct { sec: i64, nsec: i64 };

/// glibc's `struct tm`.
pub const tm = extern struct {
    sec: c_int,
    min: c_int,
    hour: c_int,
    mday: c_int,
    mon: c_int,
    year: c_int,
    wday: c_int,
    yday: c_int,
    isdst: c_int,
    gmtoff: c_long,
    zone: ?[*:0]const u8,
};

pub const O_RDONLY: c_int = 0;
const O_WRONLY_CREAT_TRUNC: c_int = 0o1 | 0o100 | 0o1000;
pub const O_NONBLOCK: c_int = 0o4000;
pub const F_SETFL: c_int = 4;
pub const F_SETFD: c_int = 2;
pub const FD_CLOEXEC: c_int = 1;
pub const F_DUPFD_CLOEXEC: c_int = 1030;
pub const SIGTERM: c_int = 15;
pub const O_CLOEXEC: c_int = 0o2000000;
pub const AF_UNIX: c_int = 1;
pub const SOCK_STREAM: c_int = 1;
pub const SOCK_NONBLOCK: c_int = 0o4000;
pub const SOCK_CLOEXEC: c_int = 0o2000000;
pub const PROT_READ: c_int = 1;
pub const PROT_WRITE: c_int = 2;
pub const MAP_SHARED: c_int = 1;
pub const MAP_PRIVATE: c_int = 2;
pub const MFD_CLOEXEC: c_uint = 1;
pub const CLOCK_MONOTONIC: c_int = 1;
pub const EAGAIN: c_int = 11;

pub extern "c" fn poll(fds: [*]pollfd, nfds: c_ulong, timeout: c_int) c_int;
pub extern "c" fn read(fd: c_int, buf: [*]u8, n: usize) isize;
pub extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;
pub extern "c" fn close(fd: c_int) c_int;
pub extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
pub extern "c" fn rename(from: [*:0]const u8, to: [*:0]const u8) c_int;
pub extern "c" fn memfd_create(name: [*:0]const u8, flags: c_uint) c_int;
pub extern "c" fn ftruncate(fd: c_int, len: i64) c_int;
pub extern "c" fn mmap(addr: ?*anyopaque, len: usize, prot: c_int, flags: c_int, fd: c_int, off: i64) usize;
pub extern "c" fn munmap(addr: *anyopaque, len: usize) c_int;
pub extern "c" fn socket(domain: c_int, ty: c_int, proto: c_int) c_int;
pub extern "c" fn connect(fd: c_int, addr: *const anyopaque, len: u32) c_int;
pub extern "c" fn clock_gettime(clk: c_int, ts: *timespec) c_int;
pub extern "c" fn time(t: ?*i64) i64;
pub extern "c" fn localtime_r(t: *const i64, out: *tm) ?*tm;
pub extern "c" fn strftime(s: [*]u8, max: usize, fmt: [*:0]const u8, t: *const tm) usize;
/// glibc's posix_spawn_file_actions_t, with room to spare.
pub const SpawnActions = extern struct { data: [16]u64 };
pub extern "c" var environ: [*:null]const ?[*:0]const u8;
pub extern "c" fn posix_spawn_file_actions_init(a: *SpawnActions) c_int;
pub extern "c" fn posix_spawn_file_actions_destroy(a: *SpawnActions) c_int;
pub extern "c" fn posix_spawn_file_actions_adddup2(a: *SpawnActions, from: c_int, to: c_int) c_int;
pub const SIGCHLD = 17;
pub const SIG_DFL = 0;
pub const SIG_IGN = 1;
pub extern "c" fn signal(sig: c_int, handler: usize) usize;
pub extern "c" fn posix_spawnp(pid: *c_int, file: [*:0]const u8, actions: *const SpawnActions, attr: ?*const anyopaque, argv: [*:null]const ?[*:0]const u8, env: [*:null]const ?[*:0]const u8) c_int;
pub extern "c" fn waitpid(pid: c_int, status: *c_int, options: c_int) c_int;
pub extern "c" fn kill(pid: c_int, sig: c_int) c_int;
pub extern "c" fn pipe2(fds: *[2]c_int, flags: c_int) c_int;
pub extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;
pub extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
pub extern "c" fn mkdir(path: [*:0]const u8, mode: c_uint) c_int;
pub extern "c" fn realpath(path: [*:0]const u8, into: ?*[4096]u8) ?[*:0]u8;
pub extern "c" fn inotify_init1(flags: c_int) c_int;
pub extern "c" fn inotify_add_watch(fd: c_int, path: [*:0]const u8, mask: u32) c_int;
pub const IN_MODIFY: u32 = 0x2;
pub const IN_CLOSE_WRITE: u32 = 0x8;
pub const IN_MOVED_FROM: u32 = 0x40;
pub const IN_MOVED_TO: u32 = 0x80;
pub const IN_CREATE: u32 = 0x100;
pub const IN_DELETE: u32 = 0x200;
/// Followed by `len` bytes of name.
pub const InotifyEvent = extern struct { wd: c_int, mask: u32, cookie: u32, len: u32 };
pub extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
pub extern "c" fn __errno_location() *c_int;

pub fn errno() c_int {
    return __errno_location().*;
}

pub fn monoMs() i64 {
    var ts: timespec = undefined;
    _ = clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.sec * 1000 + @divTrunc(ts.nsec, 1_000_000);
}

/// Reads a file into `buf`, or as much of it as fits; null when it can't. To the
/// end: the kernel hands out its own long ones (/proc) in pieces.
pub fn readSmall(path: [*:0]const u8, buf: []u8) ?[]u8 {
    const fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return null;
    defer _ = close(fd);

    var len: usize = 0;
    while (len < buf.len) {
        const n = read(fd, buf[len..].ptr, buf.len - len);
        if (n <= 0) break;
        len += @intCast(n);
    }
    return if (len > 0) buf[0..len] else null;
}

/// Writes a file that only this person can read. It's never half there: it is
/// written beside the old one, then takes its place.
pub fn replaceFile(path: [*:0]const u8, bytes: []const u8) !void {
    var buf: [260]u8 = undefined;
    const new = try std.fmt.bufPrintSentinel(&buf, "{s}.new", .{path}, 0);
    const fd = open(new, O_WRONLY_CREAT_TRUNC | O_CLOEXEC, @as(c_uint, 0o600));
    if (fd < 0) return error.Open;

    var done: usize = 0;
    while (done < bytes.len) {
        const n = write(fd, bytes.ptr + done, bytes.len - done);
        if (n <= 0) break;
        done += @intCast(n);
    }
    _ = close(fd);
    if (done != bytes.len or rename(new, path) != 0) return error.Write;
}

test "a long file of the kernel's is read past its first piece" {
    const buf = try std.testing.allocator.alloc(u8, 256 * 1024);
    defer std.testing.allocator.free(buf);
    const all = readSmall("/proc/kallsyms", buf) orelse return error.SkipZigTest;
    try std.testing.expectEqual(buf.len, all.len);
    try std.testing.expectEqual(null, readSmall("/proc/not/there", buf));
}

test "a file is replaced whole, and stays when it can't be" {
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    var pb: [128]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&pb, ".zig-cache/tmp/{s}/kept", .{dir.sub_path}, 0);
    var buf: [32]u8 = undefined;

    try replaceFile(path, "a longer one");
    try replaceFile(path, "short");
    try std.testing.expectEqualStrings("short", readSmall(path, &buf).?);

    var nb: [128]u8 = undefined;
    const in_the_way = try std.fmt.bufPrintSentinel(&nb, "{s}.new", .{path}, 0);
    try std.testing.expectEqual(0, mkdir(in_the_way, 0o700));
    try std.testing.expectError(error.Open, replaceFile(path, "lost"));
    try std.testing.expectEqualStrings("short", readSmall(path, &buf).?);
}

pub const sockaddr_un = extern struct {
    family: u16 = @intCast(AF_UNIX),
    path: [108]u8 = @splat(0),
};
