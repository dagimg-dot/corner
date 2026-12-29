//! Bluetooth details: paired devices, and new ones after a search.
const std = @import("std");
const Pen = @import("draw").surface.Pen;
const rows = @import("ui").rows;
const bluetooth = @import("services").bluetooth;

pub const page: @import("quick.zig").Page = .{ .opened = opened, .refresh = bluetooth.refresh, .height = height, .paint = paint };

fn opened() void {
    bluetooth.failed = "";
    bluetooth.refresh();
}

fn height() f32 {
    return @as(f32, @floatFromInt(bluetooth.devices.len + 1)) * rows.ROW;
}

fn paint(p: Pen, w: f32) void {
    var y: f32 = 0;
    for (bluetooth.devices, 0..) |d, i| {
        var buf: [32]u8 = undefined;
        const failed = std.mem.eql(u8, bluetooth.failed, d.address);
        const busy = std.mem.eql(u8, bluetooth.busy, d.address);
        const connected = if (d.battery.len > 0) std.fmt.bufPrint(&buf, "Connected, {s}%", .{d.battery}) catch "Connected" else "Connected";
        y = rows.row(p, y, w, .{
            .icon = switch (d.kind) {
                .headphones => .headphones,
                .phone => .phone,
                .keyboard => .keyboard,
                .mouse => .mouse,
                .computer => .laptop,
                .other => .bluetooth,
            },
            .on = d.connected,
            .text = d.name,
            .detail = if (busy) (if (d.connected) "Disconnecting…" else "Connecting…") else if (failed) "Not reachable" else if (d.connected) connected else if (d.paired) "" else "New",
            .failed = failed and !busy,
            .click = clicked,
            .arg = i,
        });
    }
    _ = rows.row(p, y, w, .{
        .icon = .plus,
        .text = if (!bluetooth.on) "Bluetooth is off" else if (bluetooth.searching) "Looking for devices…" else "Add a device",
        .click = if (bluetooth.on and !bluetooth.searching) search else null,
    });
}

fn clicked(i: usize) void {
    if (i < bluetooth.devices.len) bluetooth.toggle(bluetooth.devices[i]);
}

fn search(_: usize) void {
    bluetooth.search();
}
