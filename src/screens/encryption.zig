// encryption.zig: the Disk encryption step: Yes/No, then the LUKS passphrase
// typed twice.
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

pub const icon = "\u{f132}";
pub const keep_bottom = true;

pub const State = struct {
    yes: bool = false,
    stage: u8 = 0, // 0 ask · 1 passphrase · 2 confirm
    input: []const u8 = "",
    pass1: []const u8 = "", // first passphrase entry
    err: []const u8 = "",
};

/// Every visit starts at the question.
pub fn load(m: *Model) void {
    m.screens.encryption = .{};
}

/// Typing the passphrase.
pub fn typing(m: *const Model) bool {
    return m.screens.encryption.stage > 0;
}

pub fn key(m: *Model, k: []const u8) Cmd {
    const st = &m.screens.encryption;
    if (st.stage > 0) {
        passphraseKey(m, k);
    } else if (common.yesNoKey(&st.yes, k)) {
        // moved the buttons
    } else if (eql(u8, k, "enter")) {
        if (st.yes) {
            st.stage = 1; // collect a passphrase
            st.input = "";
            st.err = "";
        } else {
            m.picks.put(model.pickKey(.encryption), "none");
            m.advance();
        }
    }
    return .none;
}

/// stage 1 asks for the passphrase, 2 for it again.
fn passphraseKey(m: *Model, k: []const u8) void {
    const st = &m.screens.encryption;
    if (eql(u8, k, "esc")) {
        st.* = .{ .yes = st.yes };
        return;
    }
    m.editInput(k, &st.input);
    if (!eql(u8, k, "enter")) return;
    if (st.stage == 1) {
        if (st.input.len == 0) {
            st.err = i18n.t("passphrase cannot be empty");
        } else {
            st.pass1 = st.input;
            st.input = "";
            st.stage = 2;
            st.err = "";
        }
    } else if (!eql(u8, st.input, st.pass1)) { // confirm
        st.pass1 = "";
        st.input = "";
        st.stage = 1;
        st.err = i18n.t("did not match, try again");
    } else {
        m.luks_pass = st.pass1;
        m.picks.put(model.pickKey(.encryption), "LUKS");
        st.pass1 = "";
        st.input = "";
        st.stage = 0;
        m.advance();
    }
}

pub fn body(m: *const Model, inner: i64) []const u8 {
    const st = m.screens.encryption;
    var c: ui.Buf = .{};
    c.add(&.{ common.descLines(m.cur().desc, inner), "\n" });
    if (st.stage > 0) {
        const label = if (st.stage == 2) i18n.t("Confirm passphrase:") else i18n.t("Set a LUKS passphrase:");
        c.add(&.{ ui.fg(ui.c_text, label), "\n", views.inputBox(st.input, "", true), "\n" });
        if (st.err.len > 0) c.add(&.{ ui.fg(ui.c_red, ui.cat(&.{ "⚠ ", st.err })), "\n" });
        c.add(&.{ui.fg(ui.c_dim, i18n.t("enter to continue · esc cancel"))});
    } else {
        c.add(&.{views.confirmButtons(m, st.yes)});
    }
    return c.str();
}

pub fn hints(m: *const Model) []const []const u8 {
    var parts: ui.Lines = .{};
    if (m.screens.encryption.stage > 0) {
        parts.add(&.{ keyHint("type", i18n.t("passphrase")), keyHint("enter", i18n.t("next")), keyHint("esc", i18n.t("cancel")) });
    } else {
        parts.add(&.{ keyHint("←/→", i18n.t("choose")), keyHint("enter", i18n.t("confirm")), keyHint("esc", i18n.t("back")), keyHint("q", i18n.t("quit")) });
    }
    return parts.items();
}
