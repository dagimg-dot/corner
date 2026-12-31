//! Logs in through greetd, the service that starts the login screen and then the
//! session: greetd-ipc(7). Each message is its length and then JSON. Runs in the
//! process that checks the password, so it may wait for every answer. What the
//! person should read goes to stdout, the rest to the log.
const std = @import("std");
const c = @import("platform").c;

const gpa = std.heap.c_allocator;
const log = std.log.scoped(.greetd);

const SIGPIPE = 13;

/// What it starts. Its output would show on the bare console in between.
const session = [_][]const u8{ "systemd-cat", "--identifier=niri-session", "niri-session" };
/// greetd doesn't know what kind of session it is, and logind wants to be told.
const about = [_][]const u8{ "XDG_SESSION_TYPE=wayland", "XDG_SESSION_DESKTOP=niri", "XDG_CURRENT_DESKTOP=niri", "DESKTOP_SESSION=niri" };

const Reply = struct {
    type: enum { success, @"error", auth_message },
    error_type: enum { none, @"error", auth_error } = .none,
    description: []const u8 = "",
    auth_message_type: enum { none, visible, secret, info, @"error" } = .none,
    auth_message: []const u8 = "",
};

/// Every letter of the longest password may take six: "\u001f".
var message: [4 + 256 + 6 * 512]u8 = undefined;
var answer: [16 * 1024]u8 = undefined;

/// Whether the password was right. The session starts once the login screen is gone.
pub fn logIn(name: []const u8, password: []const u8) bool {
    defer std.crypto.secureZero(u8, &message);
    _ = c.signal(SIGPIPE, c.SIG_IGN);

    const fd = connect() catch |err| return fail(err);
    defer _ = c.close(fd);
    return converse(fd, name, password) catch |err| fail(err);
}

fn fail(err: anyerror) bool {
    log.warn("{t}", .{err});
    say("Couldn't log in. Try again.");
    return false;
}

/// Where the person's lines go. Tests need stdout for themselves.
var told: c_int = 1;

fn say(line: []const u8) void {
    _ = c.write(told, line.ptr, line.len);
    _ = c.write(told, "\n", 1);
}

fn connect() !c_int {
    const path = std.mem.span(c.getenv("GREETD_SOCK") orelse return error.NoGreetd);
    var addr: c.sockaddr_un = .{};
    if (path.len >= addr.path.len) return error.LongPath;
    @memcpy(addr.path[0..path.len], path);

    const fd = c.socket(c.AF_UNIX, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
    if (fd < 0) return error.Socket;
    errdefer _ = c.close(fd);
    if (c.connect(fd, &addr, @sizeOf(c.sockaddr_un)) != 0) return error.Connect;
    return fd;
}

fn converse(fd: c_int, name: []const u8, password: []const u8) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    // greetd keeps a try that failed, and takes no other until it's cancelled.
    // One may be left from a check that was cut short.
    _ = try ask(fd, arena.allocator(), .{ .type = "cancel_session" });

    var answered = false;
    var reply = try ask(fd, arena.allocator(), .{ .type = "create_session", .username = name });
    while (true) switch (reply.type) {
        .success => break,
        .@"error" => {
            _ = ask(fd, arena.allocator(), .{ .type = "cancel_session" }) catch {};
            if (reply.error_type == .auth_error) return false;
            log.warn("{s}", .{reply.description});
            return error.Refused;
        },
        .auth_message => switch (reply.auth_message_type) {
            .info, .@"error" => {
                say(reply.auth_message);
                reply = try ask(fd, arena.allocator(), .{ .type = "post_auth_message_response" });
            },
            else => {
                // Another question is about something else, like a new password:
                // the old one is no answer to that.
                if (answered or reply.auth_message_type != .secret) {
                    log.warn("can't answer \"{s}\"", .{reply.auth_message});
                    say("This account needs more than a password. Press Ctrl+Alt+F2 to log in there.");
                    _ = ask(fd, arena.allocator(), .{ .type = "cancel_session" }) catch {};
                    return false;
                }
                answered = true;
                reply = try ask(fd, arena.allocator(), .{ .type = "post_auth_message_response", .response = password });
            },
        },
    };

    const started = try ask(fd, arena.allocator(), .{ .type = "start_session", .cmd = &session, .env = &about });
    if (started.type == .success) return true;
    log.warn("{s}", .{started.description});
    return error.NoSession;
}

fn ask(fd: c_int, arena: std.mem.Allocator, request: anytype) !Reply {
    var json: std.Io.Writer = .fixed(message[4..]);
    try std.json.Stringify.value(request, .{}, &json);
    std.mem.writeInt(u32, message[0..4], @intCast(json.end), .native);

    const all = message[0 .. 4 + json.end];
    var sent: usize = 0;
    while (sent < all.len) {
        const n = c.write(fd, all.ptr + sent, all.len - sent);
        if (n <= 0) return error.Write;
        sent += @intCast(n);
    }

    var len: [4]u8 = undefined;
    try readAll(fd, &len);
    const size = std.mem.readInt(u32, &len, .native);
    if (size > answer.len) return error.LongAnswer;
    try readAll(fd, answer[0..size]);
    // Copies the texts: `answer` is used again.
    return std.json.parseFromSliceLeaky(Reply, arena, answer[0..size], .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
}

fn readAll(fd: c_int, buf: []u8) !void {
    var got: usize = 0;
    while (got < buf.len) {
        const n = c.read(fd, buf[got..].ptr, buf.len - got);
        if (n <= 0) return error.Read;
        got += @intCast(n);
    }
}

// ---- tests ----

/// What was asked, when greetd gives these answers.
fn rehearse(password: []const u8, replies: []const []const u8, asked: []u8) !struct { anyerror!bool, []const u8 } {
    told = -1;
    std.testing.log_level = .err;
    var ends: [2]c_int = undefined;
    if (std.c.socketpair(c.AF_UNIX, c.SOCK_STREAM, 0, &ends) != 0) return error.Socket;
    defer _ = c.close(ends[1]);

    for (replies) |r| {
        const len: u32 = @intCast(r.len);
        _ = c.write(ends[1], std.mem.asBytes(&len), 4);
        _ = c.write(ends[1], r.ptr, r.len);
    }
    _ = std.c.shutdown(ends[1], 1); // no more answers: asking again fails

    const result = converse(ends[0], "jd", password);
    _ = c.close(ends[0]);

    var len: usize = 0;
    while (len < asked.len) {
        const n = c.read(ends[1], asked[len..].ptr, asked.len - len);
        if (n <= 0) break;
        len += @intCast(n);
    }
    return .{ result, asked[0..len] };
}

const OK = "{\"type\":\"success\"}";
const QUESTION = "{\"type\":\"auth_message\",\"auth_message_type\":\"secret\",\"auth_message\":\"Password: \"}";
const WRONG = "{\"type\":\"error\",\"error_type\":\"auth_error\",\"description\":\"pam_authenticate: AUTH_ERR\"}";
const NEW = "{\"type\":\"auth_message\",\"auth_message_type\":\"secret\",\"auth_message\":\"New password: \"}";

test "a right password starts niri, and every letter arrives" {
    var buf: [4096]u8 = undefined;
    const right, const asked = try rehearse("a\"\\\x1fሰ", &.{ OK, QUESTION, OK, OK }, &buf);
    try std.testing.expect(try right);
    try std.testing.expect(std.mem.indexOf(u8, asked, "\"response\":\"a\\\"\\\\\\u001fሰ\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, asked, "\"niri-session\"],\"env\":[\"XDG_SESSION_TYPE=wayland\"") != null);
}

test "a wrong one starts nothing, and is cancelled so that the next can be tried" {
    var buf: [4096]u8 = undefined;
    const right, const asked = try rehearse("no", &.{ OK, QUESTION, WRONG, OK }, &buf);
    try std.testing.expect(!try right);
    try std.testing.expect(std.mem.indexOf(u8, asked, "start_session") == null);
    try std.testing.expectEqual(2, std.mem.count(u8, asked, "cancel_session"));
}

test "the password answers one question only" {
    var buf: [4096]u8 = undefined;
    const right, const asked = try rehearse("old", &.{ OK, QUESTION, NEW, OK }, &buf);
    try std.testing.expect(!try right);
    try std.testing.expectEqual(1, std.mem.count(u8, asked, "\"old\""));
    try std.testing.expect(std.mem.indexOf(u8, asked, "start_session") == null);
}

test "the longest password fits, and a broken or missing answer is never a yes" {
    var buf: [8192]u8 = undefined;
    const longest: [512]u8 = @splat(0x1f);
    try std.testing.expect(try (try rehearse(&longest, &.{ OK, QUESTION, OK, OK }, &buf))[0]);

    for ([_][]const []const u8{
        &.{},
        &.{ OK, "" },
        &.{ OK, "{\"type\":\"succ" },
        &.{ OK, "{\"type\":\"maybe\"}" },
        &.{ OK, QUESTION, OK }, // the session never started
        &.{ OK, QUESTION, OK, WRONG },
    }) |replies| {
        const right, _ = try rehearse("x", replies, &buf);
        try std.testing.expect(!(right catch false));
    }
}
