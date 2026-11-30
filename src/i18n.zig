// i18n.zig: an English-only stand-in for a translation catalog. User-visible
// strings go through t or tf, so real translations can be added here later.
const ui = @import("ui.zig");

pub fn lang() []const u8 {
    return "en";
}

/// Returns the English source string unchanged.
pub fn t(s: []const u8) []const u8 {
    return s;
}

/// Formats an English format string into the frame arena (see ui.zig).
pub fn tf(comptime format: []const u8, args: anytype) []const u8 {
    return ui.fmt(format, args);
}
