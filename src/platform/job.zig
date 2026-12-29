//! Runs other programs without waiting for them: each one's output is read as
//! it comes, and handed over when the program ends.
const std = @import("std");
const c = @import("c.zig");
const loop = @import("loop.zig");

const gpa = std.heap.c_allocator;

pub const Done = *const fn (arg: usize, ok: bool, out: []const u8) void;

const Job = struct {
    pid: c_int,
    fd: c_int,
    out: std.ArrayList(u8) = .empty,
    done: ?Done,
    arg: usize,
    /// What it writes gives a secret away: see `runSecret`.
    secret: bool = false,
};

var jobs: std.ArrayList(Job) = .empty;

/// Starts `argv`. `input` goes to its stdin. `done` always gets called, with
/// `ok` false when the program couldn't start or failed. Returns its pid.
pub fn run(argv: []const []const u8, input: []const u8, done: ?Done, arg: usize) ?c_int {
    return start(argv, input, done, arg) catch |err| {
        std.log.err("can't start {s}: {t}", .{ argv[0], err });
        if (done) |f| f(arg, false, "");
        return null;
    };
}

/// The most a secret's output may be; more is cut off.
const SECRET_ROOM = 32 * 1024;

/// As `run`, for output that gives a secret away. It stays in one place, which
/// is wiped once `done` has seen it.
pub fn runSecret(argv: []const []const u8, input: []const u8, done: ?Done, arg: usize) ?c_int {
    const pid = run(argv, input, done, arg) orelse return null;
    const job = &jobs.items[jobs.items.len - 1];
    // All of it at once: a list that grows leaves copies behind. Without the room nothing is kept.
    job.secret = true;
    job.out.ensureTotalCapacityPrecise(gpa, SECRET_ROOM) catch {};
    return pid;
}

/// Sends values to a program one at a time, for a slider: while one is on its
/// way only the newest waits.
pub const Latest = struct {
    start: *const fn (arg: usize, value: u8, done: Done, back: usize) void,
    busy: bool = false,
    next: ?struct { usize, u8 } = null,

    pub fn send(self: *Latest, arg: usize, value: u8) void {
        if (self.busy) {
            self.next = .{ arg, value };
            return;
        }
        self.busy = true;
        self.start(arg, value, sent, @intFromPtr(self));
    }

    fn sent(back: usize, _: bool, _: []const u8) void {
        const self: *Latest = @ptrFromInt(back);
        self.busy = false;
        const n = self.next orelse return;
        self.next = null;
        self.send(n[0], n[1]);
    }
};

/// Starts a program whose answer doesn't matter.
pub fn launch(argv: []const []const u8) void {
    _ = run(argv, "", null, 0);
}

fn start(argv: []const []const u8, input: []const u8, done: ?Done, arg: usize) !c_int {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const z = try arena.allocator().allocSentinel(?[*:0]const u8, argv.len, null);
    for (z, argv) |*to, from| to.* = (try arena.allocator().dupeSentinel(u8, from, 0)).ptr;

    try jobs.ensureUnusedCapacity(gpa, 1);
    var in: [2]c_int = undefined;
    var out: [2]c_int = undefined;
    if (c.pipe2(&in, c.O_CLOEXEC) != 0) return error.Pipe;
    defer _ = c.close(in[0]);
    defer _ = c.close(in[1]);
    if (c.pipe2(&out, c.O_CLOEXEC) != 0) return error.Pipe;
    defer _ = c.close(out[1]);
    errdefer _ = c.close(out[0]);

    var actions: c.SpawnActions = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return error.Spawn;
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    _ = c.posix_spawn_file_actions_adddup2(&actions, in[0], 0);
    _ = c.posix_spawn_file_actions_adddup2(&actions, out[1], 1);

    // A parent may have left this ignored, and then no program's result can be
    // read: the lock would refuse the right password.
    _ = c.signal(c.SIGCHLD, c.SIG_DFL);

    var pid: c_int = 0;
    if (c.posix_spawnp(&pid, z[0].?, &actions, null, z.ptr, c.environ) != 0) return error.Spawn;

    // Short enough for the pipe to hold: a password.
    if (input.len > 0) _ = c.write(in[1], input.ptr, input.len);
    _ = c.fcntl(out[0], c.F_SETFL, c.O_NONBLOCK);
    try loop.watch(out[0], read);
    jobs.appendAssumeCapacity(.{ .pid = pid, .fd = out[0], .done = done, .arg = arg });
    return pid;
}

/// Takes what the program behind `fd` wrote.
fn read(fd: c_int) void {
    const i = for (jobs.items, 0..) |j, i| {
        if (j.fd == fd) break i;
    } else return;

    var buf: [16 * 1024]u8 = undefined;
    const secret = jobs.items[i].secret;
    defer if (secret) std.crypto.secureZero(u8, &buf);
    while (true) {
        const n = c.read(fd, &buf, buf.len);
        if (n < 0) return; // nothing more for now
        if (n == 0) break;
        const got = buf[0..@intCast(n)];
        if (secret) {
            const out = &jobs.items[i].out;
            out.appendSliceAssumeCapacity(got[0..@min(got.len, out.capacity - out.items.len)]);
        } else jobs.items[i].out.appendSlice(gpa, got) catch {};
    }

    loop.unwatch(fd);
    var job = jobs.swapRemove(i);
    defer job.out.deinit(gpa);
    defer if (job.secret) std.crypto.secureZero(u8, job.out.allocatedSlice());
    _ = c.close(job.fd);
    var status: c_int = -1;
    _ = c.waitpid(job.pid, &status, 0);
    if (job.done) |f| f(job.arg, status == 0, job.out.items);
}

test "a program gets its input and its output comes back" {
    const seen = struct {
        var ok = false;
        var len: usize = 0;
        fn done(arg: usize, fine: bool, out: []const u8) void {
            ok = fine and arg == 7 and std.mem.eql(u8, out, "a secret\n");
            len = out.len;
        }
    };
    _ = c.signal(c.SIGCHLD, c.SIG_IGN); // as a parent may have left it
    _ = run(&.{ "head", "-n", "1" }, "a secret\n", seen.done, 7);
    while (jobs.items.len > 0) try loop.turn();
    try std.testing.expect(seen.ok);
}

test "a secret's output never moves, and never outgrows its room" {
    const seen = struct {
        var len: usize = 0;
        fn done(_: usize, ok: bool, out: []const u8) void {
            if (ok) len = out.len;
        }
    };
    _ = runSecret(&.{ "echo", "a secret" }, "", seen.done, 0);
    while (jobs.items.len > 0) try loop.turn();
    try std.testing.expectEqual(9, seen.len);

    seen.len = 0;
    _ = runSecret(&.{ "head", "-c", "100000", "/dev/zero" }, "", seen.done, 0);
    while (jobs.items.len > 0) try loop.turn();
    try std.testing.expect(seen.len <= SECRET_ROOM);
}

test "more programs at once than the loop can wait for" {
    const seen = struct {
        var n: usize = 0;
        fn done(_: usize, ok: bool, _: []const u8) void {
            if (ok) n += 1;
        }
    };
    for (0..80) |_| _ = run(&.{ "sleep", "0.2" }, "", seen.done, 0);
    while (jobs.items.len > 0) try loop.turn();
    try std.testing.expectEqual(80, seen.n);
}
