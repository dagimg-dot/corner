//! Corner: a desktop shell for niri, drawn by hand. Picks what to run.
const std = @import("std");
const shell = @import("shell");
const lock = @import("lock");

const usage =
    \\corner                          runs the shell
    \\corner open PANEL               opens or closes a panel
    \\corner music WHAT               play-pause, next, previous or stop
    \\corner wallpaper FILE [OUTPUT]  changes the wallpaper, everywhere or on one screen
    \\corner lock                     locks the screen
    \\corner sleep                    locks the screen, then puts the computer to sleep
    \\
;

const Command = enum { open, music, wallpaper, lock, sleep };

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.next();
    const word = args.next() orelse return shell.run();

    switch (std.meta.stringToEnum(Command, word) orelse fail()) {
        .open => shell.remote.askToOpen(args.next() orelse "") catch std.process.exit(1),
        .music => shell.remote.askForMusic(args.next() orelse "") catch std.process.exit(1),
        .wallpaper => shell.remote.askForWallpaper(args.next() orelse fail(), args.next() orelse "") catch std.process.exit(1),
        .lock => try lock.main(args.next()),
        .sleep => try lock.main("sleep"),
    }
}

fn fail() noreturn {
    std.debug.print(usage, .{});
    std.process.exit(1);
}
