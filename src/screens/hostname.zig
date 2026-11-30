// hostname.zig: the Hostname step, a text field.
const std = @import("std");
const app = @import("../app.zig");
const ui = @import("../ui.zig");
const i18n = @import("../i18n.zig");
const model = @import("../model.zig");
const update = @import("../update.zig");
const views = @import("../views.zig");
const common = @import("common.zig");
const Model = model.Model;
const Cmd = update.Cmd;

const eql = std.mem.eql;
const keyHint = views.keyHint;

pub const icon = "\u{f109}";

pub const State = struct {
    input: []const u8 = "",
    err: []const u8 = "", // why enter was refused
};

/// Returning to the step shows what was entered before.
pub fn load(m: *Model) void {
    m.screens.hostname = .{ .input = m.picks.get(m.cur().key) };
}

/// Every key goes into the field.
pub fn typing(_: *const Model) bool {
    return true;
}

pub fn key(m: *Model, k: []const u8) Cmd {
    const s = m.cur();
    const st = &m.screens.hostname;
    if (eql(u8, k, "esc")) {
        // The step counts as typing, so the global esc is skipped.
        st.* = .{};
        m.back();
    } else if (eql(u8, k, "enter")) {
        const v = if (st.input.len == 0) s.deflt else st.input;
        if (!model.isHostname(v)) { // block advance on invalid input
            st.err = i18n.t("letters, digits, dashes, no leading or trailing dash");
            return .none;
        }
        st.err = "";
        m.picks.put(s.key, v);
        m.advance();
    } else {
        st.err = "";
        m.editInput(k, &st.input);
    }
    return .none;
}

pub fn body(m: *const Model, inner: i64) []const u8 {
    const s = m.cur();
    const st = m.screens.hostname;
    var c: ui.Buf = .{};
    c.add(&.{ common.descLines(s.desc, inner), "\n", views.inputBox(st.input, s.placeholder, s.password), "\n" });
    if (st.err.len > 0) {
        c.add(&.{ ui.fg(ui.c_red, ui.cat(&.{ "⚠ ", st.err })), "\n" });
    } else {
        c.add(&.{ ui.fg(ui.c_dim, i18n.t("enter to accept")), "\n" });
    }
    return c.str();
}

pub fn hints(_: *const Model) []const []const u8 {
    return ui.fa.dupe([]const u8, &.{ keyHint("type", i18n.t("edit")), keyHint("enter", i18n.t("accept")), keyHint("esc", i18n.t("back")), keyHint("q", i18n.t("quit")) }) catch app.oom();
}
