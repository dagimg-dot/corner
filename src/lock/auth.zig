//! Checks the password with PAM, in a process of its own: PAM takes seconds to
//! say no, and the lock screen must not freeze meanwhile. The password comes in
//! on stdin, the answer is the exit code, and what PAM wants to say (a locked
//! account) goes to stdout. At the login screen greetd does the checking.
const std = @import("std");
const c = @import("platform").c;
const options = @import("options");
const greetd = @import("greetd.zig");

/// The rules sudo uses here, so failed tries count together.
const SERVICE = "system-auth";

/// The longest password, as PAM has it.
pub const MAX = 512;

/// This is the login screen: nobody is logged in yet.
pub var at_login = false;

const Handle = opaque {};
const Message = extern struct { style: c_int, text: ?[*:0]const u8 };
const Response = extern struct { text: ?[*:0]u8 = null, code: c_int = 0 };
const Conversation = extern struct {
    talk: *const fn (c_int, [*]const *const Message, *?[*]Response, ?*anyopaque) callconv(.c) c_int,
    data: ?*anyopaque = null,
};

extern fn pam_start(service: [*:0]const u8, user: [*:0]const u8, conv: *const Conversation, out: *?*Handle) c_int;
extern fn pam_start_confdir(service: [*:0]const u8, user: [*:0]const u8, conv: *const Conversation, dir: [*:0]const u8, out: *?*Handle) c_int;
extern fn pam_authenticate(h: *Handle, flags: c_int) c_int;
extern fn pam_acct_mgmt(h: *Handle, flags: c_int) c_int;
extern fn pam_end(h: *Handle, status: c_int) c_int;
extern fn calloc(n: usize, size: usize) ?*anyopaque;
extern fn strdup(s: [*:0]const u8) ?[*:0]u8;

const PROMPT_ECHO_OFF = 1;
const PROMPT_ECHO_ON = 2;
const SUCCESS = 0;
const CONV_ERR = 19;

/// glibc's `struct passwd`. `about` starts with the full name.
const passwd = extern struct { name: [*:0]const u8, _: [*:0]const u8, uid: c_uint, gid: c_uint, about: [*:0]const u8, home: [*:0]const u8, program: [*:0]const u8 };
extern fn getpwuid(uid: c_uint) ?*const passwd;
extern fn getuid() c_uint;

extern fn prctl(option: c_int, value: c_ulong, ...) c_int;
extern fn setrlimit(what: c_int, limit: *const [2]u64) c_int;
extern fn mlock(at: *const anyopaque, len: usize) c_int;

/// Keeps `buf` out of swap, and this process out of core dumps and other
/// programs' reach. If that fails it only warns: a screen that can't lock, or
/// can't open again, is worse.
pub fn guard(buf: []u8) void {
    const SET_DUMPABLE = 4;
    const CORE = 4;
    if (prctl(SET_DUMPABLE, 0) != 0 or setrlimit(CORE, &.{ 0, 0 }) != 0 or mlock(buf.ptr, buf.len) != 0) {
        std.log.warn("the password isn't fully guarded in memory", .{});
    }
}

/// Who is logged in. At the login screen, who the screen is for: the owner of the
/// home it was given. Only root could make that folder, so nobody else can choose.
pub fn user() ?*const passwd {
    if (!at_login) return getpwuid(getuid());

    const linux = std.os.linux;
    var about: linux.Statx = undefined;
    const home = c.getenv("HOME") orelse return null;
    if (linux.statx(linux.AT.FDCWD, home, 0, .BASIC_STATS, &about) != 0 or about.uid == 0) return null;
    return getpwuid(about.uid);
}

var secret: [MAX + 1]u8 = @splat(0);

/// `corner lock check-password`, or `corner login check-password`. 0 means it's right.
pub fn main() u8 {
    defer std.crypto.secureZero(u8, &secret);
    guard(&secret);

    var len: usize = 0;
    while (len < MAX) {
        const n = c.read(0, secret[len..].ptr, MAX - len);
        if (n < 0) return 2;
        if (n == 0) break;
        len += @intCast(n);
    }
    if (len == 0) return 1;

    const me = user() orelse return 2;
    const right = if (at_login) greetd.logIn(std.mem.span(me.name), secret[0..len]) else check(me.name);
    return if (right) 0 else 1;
}

fn check(name: [*:0]const u8) bool {
    var handle: ?*Handle = null;
    const conv: Conversation = .{ .talk = talk };
    // Only a build made for testing has another place to look for the rules.
    const started = if (options.test_pam) |dir|
        pam_start_confdir(SERVICE, name, &conv, dir ++ "\x00", &handle)
    else
        pam_start(SERVICE, name, &conv, &handle);
    const h = handle orelse return false;

    var status = started;
    if (status == SUCCESS) status = pam_authenticate(h, 0);
    if (status == SUCCESS) status = pam_acct_mgmt(h, 0);
    _ = pam_end(h, status);
    return status == SUCCESS;
}

/// Answers PAM's questions. PAM frees the answers, and its modules wipe them.
fn talk(n: c_int, messages: [*]const *const Message, out: *?[*]Response, _: ?*anyopaque) callconv(.c) c_int {
    if (n <= 0) return CONV_ERR;
    const answers: [*]Response = @ptrCast(@alignCast(calloc(@intCast(n), @sizeOf(Response)) orelse return CONV_ERR));
    for (answers[0..@intCast(n)], messages) |*a, m| switch (m.style) {
        PROMPT_ECHO_OFF => a.text = strdup(@ptrCast(&secret)),
        PROMPT_ECHO_ON => {},
        else => if (m.text) |t| {
            const line = std.mem.span(t);
            _ = c.write(1, line.ptr, line.len);
            _ = c.write(1, "\n", 1);
        },
    };
    out.* = answers;
    return SUCCESS;
}
