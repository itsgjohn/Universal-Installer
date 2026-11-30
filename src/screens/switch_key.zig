// switch_key.zig: the Switch key step, asked only with two or more layouts.
const std = @import("std");
const app = @import("../app.zig");
const ui = @import("../ui.zig");
const i18n = @import("../i18n.zig");
const model = @import("../model.zig");
const list = @import("list.zig");
const L = list.For(.switch_key);
const Model = model.Model;

pub const icon = "\u{f11c}";
pub const State = list.State;
pub const key = L.key;
pub const typing = L.typing;
pub const resize = L.resize;
pub const hints = L.hints;

pub fn load(m: *Model) void {
    L.load(m);
    L.pick(m).moveTo(m.picks.get(model.pickKey(.switch_key)));
}

pub fn active(m: *const Model) bool {
    return m.xkbOptions().len > 0;
}

/// The value is an XKB option name: not worth the room on the rail.
pub fn railValue(_: *const Model) []const u8 {
    return "";
}

pub fn body(m: *const Model, inner: i64) []const u8 {
    const lines = std.mem.concat(ui.fa, []const u8, &.{ &.{i18n.tf("Layouts: {s}", .{xkbNames(m)})}, m.cur().desc }) catch app.oom();
    return L.bodyWith(m, inner, lines, "");
}

/// The keyboard's XKB layouts as "de, us (dvorak)".
fn xkbNames(m: *const Model) []const u8 {
    const xs = m.xkbLayouts(ui.fa);
    const names = ui.fa.alloc([]const u8, xs.len) catch app.oom();
    for (xs, names) |x, *n| n.* = if (x.variant.len > 0) ui.fmt("{s} ({s})", .{ x.layout, x.variant }) else x.layout;
    return ui.joinSep(names, ", ");
}
