// custom.zig: the Custom partition step: cfdisk plus the EFI and root
// partition pickers. The logic and body are in ../custom.zig.
const std = @import("std");
const model = @import("../model.zig");
const update = @import("../update.zig");
const custom = @import("../custom.zig");
const list = @import("list.zig");
const Model = model.Model;
const Cmd = update.Cmd;

pub const icon = "\u{f1c0}";
/// The partition picker; the choices are in m.custom.
pub const State = list.State;
pub const load = custom.loadCustom;
pub const body = custom.customBody;
pub const hints = custom.customHints;

/// Only on a custom install, instead of the guided layout.
pub fn active(m: *const Model) bool {
    return std.mem.eql(u8, m.picks.get(model.pickKey(.disk)), "custom");
}

/// A partition picker is open.
pub fn typing(m: *const Model) bool {
    return m.custom.stage != .menu;
}

pub fn key(m: *Model, k: []const u8) Cmd {
    return switch (custom.customKey(m, k)) {
        .none => .none,
        .cfdisk => |disk| .{ .cfdisk = disk },
    };
}
