//! Keeps the login screen looking like the lock screen: when the wallpaper or the
//! settings change, share.sh copies them to where it can read them.
const job = @import("platform").job;

/// The home of `corner login`: see src/setup.
const FOLDER = "/var/lib/corner-login";

var busy = false;
/// Something changed while it was copying.
var again = false;

/// Copies what's different. Costs nothing where the login screen isn't set up.
pub fn update() void {
    if (busy) {
        again = true;
        return;
    }
    busy = true;
    _ = job.run(&.{ "sh", "-c", @embedFile("share.sh"), "share", FOLDER }, "", done, 0);
}

fn done(_: usize, _: bool, _: []const u8) void {
    busy = false;
    if (!again) return;
    again = false;
    update();
}
