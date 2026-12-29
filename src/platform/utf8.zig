//! Cutting text without cutting letters.
const std = @import("std");

/// The largest length up to `n` that doesn't cut a character of `s` in half.
pub fn whole(s: []const u8, n: usize) usize {
    if (n >= s.len) return s.len;
    var end = n;
    while (end > 0 and s[end] & 0xC0 == 0x80) end -= 1;
    return end;
}

test whole {
    try std.testing.expectEqual(1, whole("aሰላም", 3));
    try std.testing.expectEqual(4, whole("aሰላም", 4));
    try std.testing.expectEqual(2, whole("ab", 9));
}
