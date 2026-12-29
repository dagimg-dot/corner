//! How the person wants the icons.
const config = @import("platform").config;
const text = @import("text.zig");

/// Takes what the settings say. Again after each change.
pub fn apply() void {
    if (text.fonts.icon_style != config.now.icons) {
        text.fonts.icon_style = config.now.icons;
        text.fonts.forget();
    }
}
