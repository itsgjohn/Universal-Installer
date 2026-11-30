// network.zig: the Network step: connected, offline image, or pick a Wi-Fi
// network and type its password. The body is part_view.netBody.
const std = @import("std");
const app = @import("../app.zig");
const ui = @import("../ui.zig");
const i18n = @import("../i18n.zig");
const model = @import("../model.zig");
const update = @import("../update.zig");
const views = @import("../views.zig");
const net = @import("../net.zig");
const part_view = @import("../part_view.zig");
const Model = model.Model;
const Cmd = update.Cmd;

const eql = std.mem.eql;
const keyHint = views.keyHint;

pub const icon = "\u{f1eb}";
pub const body = part_view.netBody;

pub const State = struct {
    pick: model.Picker = .{}, // the Wi-Fi networks
    stage: u8 = 0, // 0 pick a network · 1 type its password
    ssid: []const u8 = "", // the network picked
    input: []const u8 = "",
    err: []const u8 = "",
};

pub fn load(m: *Model) void {
    m.net_online = net.netOnline();
    m.screens.network.stage = 0;
    m.screens.network.input = "";
    // A bundled image needs no network, and scanning only waits on the radio.
    if (!m.net_online and !net.hasOfflineRepo()) scan(m);
}

fn scan(m: *Model) void {
    m.screens.network.pick = model.Picker.init(model.ssids(), true);
    m.screens.network.pick.height = 5;
}

/// Typing the Wi-Fi password.
pub fn typing(m: *const Model) bool {
    return m.screens.network.stage == 1;
}

pub fn key(m: *Model, k: []const u8) Cmd {
    const st = &m.screens.network;
    // An offline image is as ready as a connected one: netBody shows the "no
    // network needed, enter to continue" card for it.
    if (m.net_online or net.hasOfflineRepo()) {
        if (eql(u8, k, "enter")) {
            m.picks.put(model.pickKey(.network), if (net.hasOfflineRepo()) "offline" else "online");
            m.advance();
        }
    } else if (st.stage == 1) { // Wi-Fi passphrase entry
        if (eql(u8, k, "esc")) {
            st.stage = 0;
            st.input = "";
            st.err = "";
        } else if (eql(u8, k, "enter")) {
            // Require a real connection and a live probe; a wrong passphrase
            // must not march on to an install with no network.
            if (net.wifiConnect(st.ssid, st.input) and net.netOnline()) {
                m.net_online = true;
                m.picks.put(model.pickKey(.network), "wifi");
                st.input = "";
                st.err = "";
                m.advance();
            } else {
                st.input = "";
                st.err = i18n.t("could not connect (wrong passphrase?)");
            }
        } else {
            st.err = "";
            m.editInput(k, &st.input);
        }
    } else if (eql(u8, k, "r") and !st.pick.searching) {
        m.net_online = net.netOnline();
        if (!m.net_online) scan(m);
    } else if (st.pick.update(k)) |sel| {
        // Resolve from the picker's own items: a rescan can reorder the list.
        if (sel < st.pick.items.len) st.ssid = st.pick.items[sel].key;
        st.stage = 1;
        st.input = "";
        st.err = "";
    }
    return .none;
}

pub fn hints(m: *const Model) []const []const u8 {
    const back = keyHint("esc", i18n.t("back"));
    const connect = keyHint("enter", i18n.t("connect"));
    var parts: ui.Lines = .{};
    if (m.net_online or net.hasOfflineRepo()) {
        parts.add(&.{ keyHint("enter", i18n.t("continue")), back, keyHint("q", i18n.t("quit")) });
    } else if (m.screens.network.stage == 1) {
        parts.add(&.{ keyHint("type", i18n.t("password")), connect, back });
    } else {
        parts.add(&.{ keyHint("↑↓", i18n.t("move")), connect, keyHint("r", i18n.t("rescan")), back });
    }
    return parts.items();
}
