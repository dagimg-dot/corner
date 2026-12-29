//! niri over its IPC socket: the workspaces from its event stream,
//! kept as a small table the bars read, and actions sent on a fresh socket.
const std = @import("std");
const c = @import("platform").c;
const loop = @import("platform").loop;
const job = @import("platform").job;

const log = std.log.scoped(.niri);

pub const Workspace = struct {
    id: u64,
    idx: u32,
    output: [32]u8 = undefined,
    output_len: u8 = 0,
    active: bool,
    focused: bool,
    occupied: bool,

    pub fn outputName(w: *const Workspace) []const u8 {
        return w.output[0..w.output_len];
    }
};

const Niri = struct {
    fd: c_int = -1,
    buf: std.ArrayList(u8) = .empty,
    gpa: std.mem.Allocator,
    workspaces: std.ArrayList(Workspace) = .empty,

    fn connect(gpa: std.mem.Allocator) !Niri {
        var self: Niri = .{ .gpa = gpa };
        self.fd = try open(c.SOCK_NONBLOCK);
        const req = "\"EventStream\"\n";
        if (c.write(self.fd, req.ptr, req.len) != req.len) return error.SendFailed;
        return self;
    }

    fn open(flags: c_int) !c_int {
        const path = std.mem.span(c.getenv("NIRI_SOCKET") orelse return error.NoNiriSocket);
        if (path.len >= 108) return error.PathTooLong;
        const fd = c.socket(c.AF_UNIX, c.SOCK_STREAM | c.SOCK_CLOEXEC | flags, 0);
        if (fd < 0) return error.Socket;
        errdefer _ = c.close(fd);
        var addr: c.sockaddr_un = .{};
        @memcpy(addr.path[0..path.len], path);
        if (c.connect(fd, &addr, @intCast(2 + path.len + 1)) != 0) return error.Connect;
        return fd;
    }

    /// Reads what the socket has and applies each complete line; true when
    /// the table changed. error.Closed when niri went away.
    fn pump(self: *Niri) !bool {
        var tmp: [8192]u8 = undefined;
        var any = false;
        while (true) {
            const n = c.read(self.fd, &tmp, tmp.len);
            if (n == 0) return error.Closed;
            if (n < 0) {
                if (c.errno() == c.EAGAIN) break;
                return error.Read;
            }
            try self.buf.appendSlice(self.gpa, tmp[0..@intCast(n)]);
        }
        var from: usize = 0;
        while (std.mem.indexOfScalarPos(u8, self.buf.items, from, '\n')) |nl| {
            if (self.apply(self.buf.items[from..nl])) any = true;
            from = nl + 1;
        }
        // Compact once per read, not per line.
        const rest = self.buf.items.len - from;
        std.mem.copyForwards(u8, self.buf.items[0..rest], self.buf.items[from..]);
        self.buf.shrinkRetainingCapacity(rest);
        return any;
    }

    fn apply(self: *Niri, line: []const u8) bool {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), line, .{}) catch return false;
        if (v != .object) return false;
        const o = v.object;
        if (o.get("WorkspacesChanged")) |e| return self.onWorkspaces(e);
        if (o.get("WorkspaceActivated")) |e| return self.onActivated(e);
        if (o.get("WorkspaceActiveWindowChanged")) |e| {
            const id = int(e, "workspace_id") orelse return false;
            const occupied = int(e, "active_window_id") != null;
            for (self.workspaces.items) |*w| if (w.id == id and w.occupied != occupied) {
                w.occupied = occupied;
                return true;
            };
        }
        return false;
    }

    fn onWorkspaces(self: *Niri, e: std.json.Value) bool {
        const arr = e.object.get("workspaces") orelse return false;
        if (arr != .array) return false;
        self.workspaces.clearRetainingCapacity();
        for (arr.array.items) |wv| {
            if (wv != .object) continue;
            var w: Workspace = .{
                .id = int(wv, "id") orelse continue,
                .idx = @intCast(int(wv, "idx") orelse 0),
                .active = boolean(wv, "is_active"),
                .focused = boolean(wv, "is_focused"),
                .occupied = if (wv.object.get("active_window_id")) |a| a != .null else false,
            };
            if (wv.object.get("output")) |out| if (out == .string) {
                const n = @min(out.string.len, w.output.len);
                @memcpy(w.output[0..n], out.string[0..n]);
                w.output_len = @intCast(n);
            };
            self.workspaces.append(self.gpa, w) catch return false;
        }
        std.mem.sort(Workspace, self.workspaces.items, {}, struct {
            fn lt(_: void, a: Workspace, b: Workspace) bool {
                return a.idx < b.idx;
            }
        }.lt);
        return true;
    }

    fn onActivated(self: *Niri, e: std.json.Value) bool {
        const id = int(e, "id") orelse return false;
        const focused = boolean(e, "focused");
        var out: []const u8 = "";
        for (self.workspaces.items) |*w| if (w.id == id) {
            out = w.outputName();
        };
        for (self.workspaces.items) |*w| {
            if (std.mem.eql(u8, w.outputName(), out)) w.active = w.id == id;
            if (focused) w.focused = w.id == id;
        }
        return true;
    }
};

var stream: ?Niri = null;
/// Called when a workspace is different.
pub var changed: *const fn () void = loop.nothing;

pub fn start() !void {
    stream = Niri.connect(std.heap.c_allocator) catch |err| return log.warn("no niri ({t}); workspaces stay empty", .{err});
    try loop.watch(stream.?.fd, ready);
}

fn ready(fd: c_int) void {
    if (stream.?.pump()) |ch| {
        if (ch) changed();
    } else |err| {
        log.warn("niri stream ended ({t})", .{err});
        loop.unwatch(fd);
        _ = c.close(fd);
        stream = null;
        changed();
    }
}

pub fn workspaces() []const Workspace {
    return if (stream) |s| s.workspaces.items else &.{};
}

/// The name of the output with the focused workspace.
pub fn focusedOutput() []const u8 {
    for (workspaces()) |*w| if (w.focused) return w.outputName();
    return "";
}

pub fn focusWorkspace(id: u64) void {
    action("{{\"FocusWorkspace\":{{\"reference\":{{\"Id\":{d}}}}}}}", .{id});
}

/// Sends one action on its own connection and closes it.
fn action(comptime fmt: []const u8, args: anytype) void {
    const fd = Niri.open(0) catch |err| return log.warn("niri action: {t}", .{err});
    defer _ = c.close(fd);
    var buf: [128]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "{{\"Action\":" ++ fmt ++ "}}\n", args) catch return;
    _ = c.write(fd, msg.ptr, msg.len);
    var reply: [256]u8 = undefined;
    _ = c.read(fd, &reply, reply.len);
}

// ---- bringing an app's window to the front ----

/// The names of the app being looked for, one per line.
var wanted_buf: [300]u8 = undefined;
var wanted: []const u8 = "";

/// Focuses the window last used of an app that goes by one of these names.
pub fn focusApp(names: []const []const u8) void {
    var n: usize = 0;
    for (names) |name| {
        const clean = if (std.mem.endsWith(u8, name, ".desktop")) name[0 .. name.len - ".desktop".len] else name;
        if (clean.len == 0 or n + clean.len + 1 > wanted_buf.len) continue;
        _ = std.ascii.lowerString(wanted_buf[n..], clean);
        wanted_buf[n + clean.len] = '\n';
        n += clean.len + 1;
    }
    wanted = wanted_buf[0..n];
    if (n > 0) _ = job.run(&.{ "niri", "msg", "--json", "windows" }, "", gotWindows, 0);
}

fn gotWindows(_: usize, ok: bool, out: []const u8) void {
    if (!ok) return;
    if (bestWindow(out, wanted)) |id| action("{{\"FocusWindow\":{{\"id\":{d}}}}}", .{id});
}

fn bestWindow(json: []const u8, names: []const u8) ?u64 {
    var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena.deinit();
    const Window = struct { id: u64, app_id: ?[]const u8 = null, focus_timestamp: ?struct { secs: u64 = 0, nanos: u64 = 0 } = null };
    const windows = std.json.parseFromSliceLeaky([]const Window, arena.allocator(), json, .{ .ignore_unknown_fields = true }) catch return null;

    var best: ?u64 = null;
    var best_time: [2]u64 = .{ 0, 0 };
    for (windows) |w| {
        var buf: [128]u8 = undefined;
        const app = w.app_id orelse continue;
        if (app.len == 0 or app.len > buf.len) continue;
        const id = std.ascii.lowerString(&buf, app);
        const time: [2]u64 = if (w.focus_timestamp) |s| .{ s.secs, s.nanos } else .{ 0, 0 };

        var it = std.mem.tokenizeScalar(u8, names, '\n');
        while (it.next()) |name| {
            if (std.mem.indexOf(u8, id, name) == null and std.mem.indexOf(u8, name, id) == null) continue;
            if (best == null or std.mem.order(u64, &time, &best_time) == .gt) {
                best = w.id;
                best_time = time;
            }
        }
    }
    return best;
}

fn int(v: std.json.Value, key: []const u8) ?u64 {
    if (v != .object) return null;
    const x = v.object.get(key) orelse return null;
    return if (x == .integer and x.integer >= 0) @intCast(x.integer) else null;
}

fn boolean(v: std.json.Value, key: []const u8) bool {
    const x = v.object.get(key) orelse return false;
    return x == .bool and x.bool;
}

test "workspace events build the table and activation moves focus" {
    var n: Niri = .{ .gpa = std.testing.allocator };
    defer n.workspaces.deinit(n.gpa);
    defer n.buf.deinit(n.gpa);
    try std.testing.expect(n.apply(
        \\{"WorkspacesChanged":{"workspaces":[{"id":2,"idx":2,"name":null,"output":"eDP-1","is_urgent":false,"is_active":false,"is_focused":false,"active_window_id":null},{"id":1,"idx":1,"name":null,"output":"eDP-1","is_urgent":false,"is_active":true,"is_focused":true,"active_window_id":7}]}}
    ));
    try std.testing.expectEqual(@as(u64, 1), n.workspaces.items[0].id);
    try std.testing.expect(n.workspaces.items[0].occupied);
    try std.testing.expect(n.apply("{\"WorkspaceActivated\":{\"id\":2,\"focused\":true}}"));
    try std.testing.expect(!n.workspaces.items[0].active);
    try std.testing.expect(n.workspaces.items[1].active and n.workspaces.items[1].focused);
}

test "the window of an app is the one used last" {
    const json =
        \\[{"id":1,"app_id":"org.telegram.desktop","focus_timestamp":{"secs":5,"nanos":0}},
        \\ {"id":2,"app_id":"brave-browser","focus_timestamp":{"secs":9,"nanos":0},"title":"x"},
        \\ {"id":3,"app_id":"org.telegram.desktop","focus_timestamp":{"secs":7,"nanos":0}},{"id":4,"app_id":null,"focus_timestamp":null}]
    ;
    try std.testing.expectEqual(3, bestWindow(json, "org.telegram.desktop\ntelegram desktop\n"));
    try std.testing.expectEqual(2, bestWindow(json, "brave\n"));
    try std.testing.expectEqual(null, bestWindow(json, "spotify\n"));
}
