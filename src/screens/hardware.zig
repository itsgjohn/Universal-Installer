// hardware.zig: the Hardware step: what was detected, and the firmware gate.
// The body is views.infoBody.
const std = @import("std");
const app = @import("../app.zig");
const ui = @import("../ui.zig");
const i18n = @import("../i18n.zig");
const model = @import("../model.zig");
const update = @import("../update.zig");
const views = @import("../views.zig");
const Model = model.Model;
const Cmd = update.Cmd;

const keyHint = views.keyHint;

pub const icon = "\u{f2db}";
pub const body = views.infoBody;

pub fn key(m: *Model, k: []const u8) Cmd {
    if (std.mem.eql(u8, k, "enter") and !views.biosBlocked(m)) m.advance();
    return .none;
}

pub fn hints(m: *const Model) []const []const u8 {
    const back = keyHint("esc", i18n.t("back"));
    const quit = keyHint("q", i18n.t("quit"));
    var parts: ui.Lines = .{};
    if (views.biosBlocked(m)) {
        parts.add(&.{ back, quit });
    } else {
        parts.add(&.{ keyHint("enter", i18n.t("continue")), back, keyHint("?", i18n.t("help")), quit });
    }
    return parts.items();
}
