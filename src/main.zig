//! Corner: a desktop shell for niri, drawn by hand. Picks what to run.
const std = @import("std");
const shell = @import("shell");
const lock = @import("lock");
const setup = @import("setup.zig");

const usage =
    \\corner                          runs the shell
    \\corner open PANEL               opens or closes a panel
    \\corner music WHAT               play-pause, next, previous or stop
    \\corner wallpaper FILE [OUTPUT]  changes the wallpaper, everywhere or on one screen
    \\corner lock                     locks the screen
    \\corner sleep                    locks the screen, then puts the computer to sleep
    \\corner login setup              makes this the login screen too, needs sudo and greetd
    \\corner login undo               brings the old login screen back, needs sudo
    \\
;

const Command = enum { open, music, wallpaper, lock, sleep, login };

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
        .login => {
            const what = args.next();
            if (std.meta.stringToEnum(setup.What, what orelse "")) |w| try setup.run(init.io, w);
            lock.greet(what) catch |err| if (err == error.NotStartedByGreetd) setup.explain(init.io) else return err;
        },
    }
}

fn fail() noreturn {
    std.debug.print(usage, .{});
    std.process.exit(1);
}
