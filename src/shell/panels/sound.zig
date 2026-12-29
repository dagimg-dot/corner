//! Sound details: where it plays, which microphone listens and how loud each
//! app is.
const std = @import("std");
const Pen = @import("draw").surface.Pen;
const text = @import("draw").text;
const theme = @import("draw").theme;
const controls = @import("ui").controls;
const rows = @import("ui").rows;
const audio = @import("services").audio;

pub const page: @import("quick.zig").Page = .{ .opened = audio.refresh, .refresh = audio.refresh, .height = height, .paint = paint };

fn height() f32 {
    const s = audio.state;
    const headings: f32 = if (s.apps.len > 0) 3 else 2;
    return headings * rows.HEADING + @as(f32, @floatFromInt(s.outputs.len + s.inputs.len + s.apps.len)) * rows.ROW;
}

fn paint(p: Pen, w: f32) void {
    const t = theme.now();
    var y = rows.heading(p, 0, "Output");
    for (audio.state.outputs, 0..) |d, i| y = choice(p, y, w, d, .device_speaker, useOutput, i);
    y = rows.heading(p, y, "Microphone");
    for (audio.state.inputs, 0..) |d, i| y = choice(p, y, w, d, .microphone, useInput, i);

    if (audio.state.apps.len == 0) return;
    y = rows.heading(p, y, "Apps");
    for (audio.state.apps, 0..) |app, i| {
        const cy = y + rows.ROW / 2;
        var buf: [8]u8 = undefined;
        _ = p.writeFit(.text, 13.5, 10, cy, 84, app.name, t.on);
        controls.slider(p, 104, cy, w - 104 - 56, app.volume, slideApp, i);
        p.writeEnd(.text, 13, w - 10, cy, std.fmt.bufPrint(&buf, "{d}%", .{@as(u32, @intFromFloat(@round(app.volume * 100)))}) catch "", t.muted);
        y += rows.ROW;
    }
}

fn choice(p: Pen, y: f32, w: f32, d: audio.Device, icon: text.Icon, click: *const fn (usize) void, i: usize) f32 {
    return rows.row(p, y, w, .{
        .icon = if (std.mem.indexOf(u8, d.name, "Head") != null) .headphones else icon,
        .on = d.used,
        .text = d.name,
        .mark = if (d.used) .check else null,
        .click = if (d.used) null else click,
        .arg = i,
    });
}

fn useOutput(i: usize) void {
    if (i < audio.state.outputs.len) audio.useOutput(audio.state.outputs[i]);
}

fn useInput(i: usize) void {
    if (i < audio.state.inputs.len) audio.useInput(audio.state.inputs[i]);
}

fn slideApp(i: usize, to: f32, _: bool) void {
    if (i < audio.state.apps.len) audio.setApp(&audio.state.apps[i], to);
}
