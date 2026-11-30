// common.zig: small pieces several screens share: description lines and the
// Yes/No buttons' keys.
const std = @import("std");
const app = @import("../app.zig");
const ui = @import("../ui.zig");
const i18n = @import("../i18n.zig");
const views = @import("../views.zig");
const model = @import("../model.zig");
const Model = model.Model;

const eql = std.mem.eql;

pub fn isAny(k: []const u8, names: []const []const u8) bool {
    for (names) |n| if (eql(u8, k, n)) return true;
    return false;
}

/// Each line dimmed and cut to inner, one per row.
pub fn descLines(lines: []const []const u8, inner: i64) []const u8 {
    var c: ui.Buf = .{};
    for (lines) |d| c.add(&.{ ui.fg(ui.c_sub, ui.truncW(d, inner)), "\n" });
    return c.str();
}

/// Moves the Yes/No buttons, whose choice is yes; false when k is not one of
/// their keys.
pub fn yesNoKey(yes: *bool, k: []const u8) bool {
    if (isAny(k, &.{ "left", "right", "h", "l", "tab" })) {
        yes.* = !yes.*;
    } else if (eql(u8, k, "y")) {
        yes.* = true;
    } else if (eql(u8, k, "n")) {
        yes.* = false;
    } else return false;
    return true;
}

/// The footer of the three account steps.
pub fn accountHints(_: *const Model) []const []const u8 {
    return ui.fa.dupe([]const u8, &.{
        views.keyHint("↑↓/tab", i18n.t("move")),
        views.keyHint("enter", i18n.t("continue")),
        views.keyHint("esc", i18n.t("back")),
    }) catch app.oom();
}
