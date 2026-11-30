// update.zig: what each event does to the model (Go's Update and onKey). The
// event loop in main.zig feeds it; tests call it directly.
//
// The result is a Cmd telling the loop what else to do: quit, hand the terminal
// to cfdisk, start the backend, or kill it. Ticks need no command: the loop asks
// tickMs for the next interval after every event.
const std = @import("std");
const app = @import("app.zig");
const i18n = @import("i18n.zig");
const disks = @import("disks.zig");
const net = @import("net.zig");
const xkb = @import("xkb.zig");
const banner = @import("banner.zig");
const install = @import("install.zig");
const model = @import("model.zig");
const picker = @import("picker.zig");
const ui = @import("ui.zig");
const accounts = @import("accounts.zig");
const custom = @import("custom.zig");
const fonts = @import("fonts.zig");
const layout = @import("layout.zig");
const views = @import("views.zig");
const Model = model.Model;

const eql = std.mem.eql;

pub const Msg = union(enum) {
    resize: struct { w: i64, h: i64 },
    frame, // an animation tick
    key: []const u8,
    wheel_up,
    wheel_down,
    cfdisk_done: ?[]const u8, // the error, null when cfdisk exited cleanly
    install_step: usize, // index into install.stages
    install_line: []const u8,
    install_done: bool, // true when the backend succeeded
};

pub const Cmd = union(enum) {
    none,
    quit,
    cfdisk: []const u8, // hand the terminal to cfdisk on this disk
    start_install, // launch the backend (the model is already in .install)
    abort_install, // kill the backend, then quit
};

/// Milliseconds until the next animation tick: fast while something moves.
pub fn tickMs(m: *const Model) i64 {
    const fast = switch (m.state) {
        .intro, .transition, .install => true,
        .wizard => m.enter_pos < 0.99 or m.cur().kind == .partition,
        else => false,
    };
    return if (fast) 33 else 80;
}

fn total() f64 {
    return @floatFromInt(install.stages.len);
}

pub fn update(m: *Model, msg: Msg) Cmd {
    switch (msg) {
        .resize => |r| {
            m.w = r.w;
            m.h = r.h;
            if (m.cur().kind == .select or m.cur().kind == .fonts) m.pick.height = views.listRows(m);
        },
        .frame => frame(m),
        .cfdisk_done => |err| {
            custom.rescanCustom(m);
            if (err) |e| m.custom.err = app.print("cfdisk failed: {s}", .{e});
            // The disk's summary and the wipe gate read the new table too.
            m.existing = m.custom.parts;
        },
        .install_step => |i| {
            m.install_at = @intCast(i);
            // Preflight only checks; the disk is touched from the partition stage on.
            if (i >= install.stepIndex("partition").?) m.partitioned = true;
        },
        .install_line => |l| app.append([]const u8, &m.install_log, l),
        .install_done => |ok| {
            if (!ok) {
                const last: i64 = install.stages.len - 1;
                install.failInstall(m, i18n.t(install.step_labels[@intCast(ui.clamp(m.install_at, 0, last))]));
            } else {
                m.install_at = install.stages.len;
                m.progress = 1;
                m.state = .done;
            }
        },
        .key => |k| return onKey(m, k),
        // The scroll wheel moves the active selection.
        .wheel_up => return onKey(m, "up"),
        .wheel_down => return onKey(m, "down"),
    }
    return .none;
}

fn frame(m: *Model) void {
    m.frame += 1;
    m.phase = @mod(m.phase + 1, banner.small_w);
    switch (m.state) {
        .intro => {
            const s = m.intro_spr.update(m.intro_pos, m.intro_vel, 1.0);
            m.intro_pos = s.pos;
            m.intro_vel = s.vel;
            if (m.intro_pos > 0.995) {
                m.intro_hold += 1;
                if (m.intro_hold > 165) toTransition(m); // hold the brand ~5s longer
            }
        },
        .transition => {
            const s = m.trans_spr.update(m.trans_pos, m.trans_vel, 1.0);
            m.trans_pos = s.pos;
            m.trans_vel = s.vel;
            if (m.trans_pos > 0.99) m.state = .welcome;
        },
        .wizard => {
            const s = m.enter_spr.update(m.enter_pos, m.enter_vel, 1.0);
            m.enter_pos = s.pos;
            m.enter_vel = s.vel;
            if (m.cur().kind == .partition) {
                const rows = layout.layoutRows(m);
                var target = m.s_anim;
                const r = rows[@intCast(m.lsel)];
                if (r.kind == .size) {
                    const spec = layout.rowSpec(m, r.key);
                    if (spec.max > 0) target = @as(f64, @floatFromInt(spec.value)) / @as(f64, @floatFromInt(spec.max));
                }
                const a = m.s_spr.update(m.s_anim, m.s_vel, target);
                m.s_anim = a.pos;
                m.s_vel = a.vel;
            }
        },
        .install => {
            const s = m.prog_spr.update(m.progress, m.prog_vel, @as(f64, @floatFromInt(m.install_at)) / total());
            m.progress = s.pos;
            m.prog_vel = s.vel;
        },
        else => {},
    }
}

fn toTransition(m: *Model) void {
    m.state = .transition;
    m.trans_pos = 0;
    m.trans_vel = 0;
    m.enter_pos = 1;
}

/// Puts the model in the install state; the loop then starts the backend.
fn beginInstall(m: *Model) Cmd {
    m.state = .install;
    m.install_at = 0;
    m.install_log = .empty;
    m.progress = 0;
    m.prog_vel = 0;
    return .start_install;
}

fn isAny(k: []const u8, names: []const []const u8) bool {
    for (names) |n| if (eql(u8, k, n)) return true;
    return false;
}

pub fn onKey(m: *Model, k: []const u8) Cmd {
    if (eql(u8, k, "ctrl+c")) {
        if (m.state == .install) {
            // A single ctrl+c would kill the backend mid-write and leave a
            // half-written disk. A second press within the window confirms; the
            // footer shows the warning.
            const now = app.nowMs();
            if (m.abort_armed and now - m.abort_at_ms <= model.abort_window_ms) return .abort_install;
            m.abort_armed = true;
            m.abort_at_ms = now;
            return .none;
        }
        return .quit;
    }
    if (m.help) { // help overlay open
        if (isAny(k, &.{ "?", "esc", "q", "enter" })) m.help = false;
        return .none;
    }
    switch (m.state) {
        .intro => {
            toTransition(m);
            return .none;
        },
        .install => return .none,
        .done => {
            if (isAny(k, &.{ "up", "k" })) {
                m.done_sel = ui.clamp(m.done_sel - 1, 0, 2);
            } else if (isAny(k, &.{ "down", "j" })) {
                m.done_sel = ui.clamp(m.done_sel + 1, 0, 2);
            } else if (eql(u8, k, "1")) {
                m.done_sel = 0;
            } else if (eql(u8, k, "2")) {
                m.done_sel = 1;
            } else if (eql(u8, k, "3")) {
                m.done_sel = 2;
            } else if (eql(u8, k, "enter")) {
                m.exit_action = ([_][]const u8{ "reboot", "poweroff", "shell" })[@intCast(m.done_sel)];
                return .quit;
            } else if (eql(u8, k, "q")) {
                return .quit;
            }
            return .none;
        },
        .failed => {
            if (eql(u8, k, "r")) {
                m.abort_armed = false;
                m.retried = true;
                return beginInstall(m);
            }
            if (eql(u8, k, "q")) return .quit;
            return .none;
        },
        .welcome => {
            if (eql(u8, k, "enter")) {
                m.state = .wizard;
                m.enter_pos = 0;
                m.enter_vel = 0;
            } else if (eql(u8, k, "q")) {
                return .quit;
            }
            return .none;
        },
        .transition => {
            m.state = .welcome;
            m.trans_pos = 1;
            return .none;
        },
        .none, .wizard => {},
    }

    const s = m.cur();
    const typing = s.kind == .input or ((s.kind == .select or s.kind == .fonts) and m.pick.searching) or
        (s.kind == .custom_part and m.custom.stage != .menu) or
        (s.kind == .confirm and eql(u8, s.key, "encryption") and m.enc_stage > 0) or
        (s.kind == .confirm and eql(u8, s.key, "review") and m.wipe_stage > 0) or
        (s.kind == .net and m.net_stage == 1) or accounts.accountsTyping(m);
    if (!typing) {
        if (eql(u8, k, "?")) {
            m.help = true;
            return .none;
        }
        if (eql(u8, k, "q")) return .quit;
        if (eql(u8, k, "esc")) {
            m.back();
            return .none;
        }
    }

    switch (s.kind) {
        .administrator => accounts.adminAccountKey(m, k),
        .root_account => accounts.rootAccountKey(m, k),
        .other_people => accounts.otherPeopleKey(m, k),
        .custom_part => return switch (custom.customKey(m, k)) {
            .none => .none,
            .cfdisk => |disk| .{ .cfdisk = disk },
        },
        .select => if (m.pick.update(k)) |sel| {
            // Commit from the picker's own list, never s.items: loadStep swaps
            // per-disk items into the picker only, and committing the step's
            // static list once stored "whole" for a displayed "alongside".
            const item = m.pick.items[sel];
            m.picks.putSel(s.key, if (m.pick.multi) |mu| mu.sel else .{ .main = item.key });
            if (eql(u8, s.key, "diskpick")) {
                m.disk_dev = item.key;
                m.disk_total = disks.sysDiskSize(m.disk_dev);
                m.disk_bytes = disks.sysDiskBytes(m.disk_dev);
            }
            if (eql(u8, s.key, "keyboard")) return finishKeyboard(m);
            m.advance();
        },
        .net => netKey(m, k),
        .fonts => fonts.fontsKey(m, k),
        .input => {
            if (eql(u8, k, "esc")) {
                // Input steps count as typing, so the global esc is skipped.
                m.input_err = "";
                m.input = "";
                m.back();
            } else if (eql(u8, k, "enter")) {
                const v = if (m.input.len == 0) s.deflt else m.input;
                const valid = model.validInput(s.key, v);
                if (!valid.ok) {
                    m.input_err = valid.message; // block advance on invalid input
                    return .none;
                }
                m.input_err = "";
                m.picks.put(s.key, v);
                m.advance();
            } else {
                m.input_err = "";
                m.editInput(k, &m.input);
            }
        },
        .confirm => return confirmKey(m, s, k),
        .partition => layout.partKey(m, k),
        .info => if (eql(u8, k, "enter") and !views.biosBlocked(m)) m.advance(),
    }
    return .none;
}

/// Applies the main layout and moves on. The graphical session instead
/// relaunches cage under it; the extras ride along in the relaunch file.
fn finishKeyboard(m: *Model) Cmd {
    const main = m.picks.get("keyboard");
    if (xkb.keymapRelaunch(main, m.picks.extras("keyboard"), m.xkbOptions())) return .quit;
    xkb.applyKeymap(main);
    m.advance();
    return .none;
}

fn netKey(m: *Model, k: []const u8) void {
    // An offline image is as ready as a connected one: netBody shows the "no
    // network needed, enter to continue" card for it.
    if (m.net_online or net.hasOfflineRepo()) {
        if (eql(u8, k, "enter")) {
            m.picks.put("network", if (net.hasOfflineRepo()) "offline" else "online");
            m.advance();
        }
    } else if (m.net_stage == 1) { // Wi-Fi passphrase entry
        if (eql(u8, k, "esc")) {
            m.net_stage = 0;
            m.input = "";
            m.net_err = "";
        } else if (eql(u8, k, "enter")) {
            // Require a real connection and a live probe; a wrong passphrase
            // must not march on to an install with no network.
            if (net.wifiConnect(m.net_ssid, m.input) and net.netOnline()) {
                m.net_online = true;
                m.picks.put("network", "wifi");
                m.input = "";
                m.net_err = "";
                m.advance();
            } else {
                m.input = "";
                m.net_err = i18n.t("could not connect (wrong passphrase?)");
            }
        } else {
            m.net_err = "";
            m.editInput(k, &m.input);
        }
    } else if (eql(u8, k, "r") and !m.pick.searching) {
        m.net_online = net.netOnline();
        if (!m.net_online) {
            m.pick = model.Picker.init(model.ssids(), true);
            m.pick.height = 5;
        }
    } else if (m.pick.update(k)) |sel| {
        // Resolve from the picker's own items: a rescan can reorder the list.
        if (sel < m.pick.items.len) m.net_ssid = m.pick.items[sel].key;
        m.net_stage = 1;
        m.input = "";
        m.net_err = "";
    }
}

fn confirmKey(m: *Model, s: model.Step, k: []const u8) Cmd {
    if (eql(u8, s.key, "encryption") and m.enc_stage > 0) { // passphrase entry
        if (eql(u8, k, "esc")) {
            m.enc_stage = 0;
            m.input = "";
            m.enc_err = "";
            return .none;
        }
        m.editInput(k, &m.input);
        if (eql(u8, k, "enter")) {
            if (m.enc_stage == 1) {
                if (m.input.len == 0) {
                    m.enc_err = i18n.t("passphrase cannot be empty");
                } else {
                    m.pass1 = m.input;
                    m.input = "";
                    m.enc_stage = 2;
                    m.enc_err = "";
                }
            } else if (!eql(u8, m.input, m.pass1)) { // confirm
                m.pass1 = "";
                m.input = "";
                m.enc_stage = 1;
                m.enc_err = i18n.t("did not match, try again");
            } else {
                m.luks_pass = m.pass1;
                m.picks.put("encryption", "LUKS");
                m.pass1 = "";
                m.input = "";
                m.enc_stage = 0;
                m.advance();
            }
        }
        return .none;
    }

    // Review's typed "ERASE" gate: Enter with the word launches the install
    // (installEnv then carries the token); esc cancels the prompt.
    if (eql(u8, s.key, "review") and m.wipe_stage == 1) {
        if (eql(u8, k, "esc")) {
            m.wipe_stage = 0;
            m.erase_input = "";
        } else if (eql(u8, k, "backspace")) {
            if (m.erase_input.len > 0) m.erase_input = m.erase_input[0 .. m.erase_input.len - 1];
        } else if (eql(u8, k, "enter")) {
            if (std.ascii.eqlIgnoreCase(m.erase_input, "ERASE") and layout.reviewBlockReason(m).len == 0) {
                m.wipe_stage = 2;
                return beginInstall(m);
            }
        } else if (picker.isChar(k)) {
            m.erase_input = app.join(&.{ m.erase_input, k });
        }
        return .none;
    }

    const review = eql(u8, s.key, "review");
    if (review and isAny(k, &.{ "up", "k", "down", "j" })) {
        moveReview(m, if (isAny(k, &.{ "up", "k" })) -1 else 1);
    } else if (isAny(k, &.{ "left", "right", "h", "l", "tab" })) {
        m.yes = !m.yes;
    } else if (eql(u8, k, "y")) {
        m.yes = true;
    } else if (eql(u8, k, "n")) {
        m.yes = false;
    } else if (eql(u8, k, "enter")) {
        if (eql(u8, s.key, "encryption")) {
            if (m.yes) {
                m.enc_stage = 1; // collect a passphrase
                m.input = "";
                m.enc_err = "";
            } else {
                m.picks.put("encryption", "none");
                m.advance();
            }
        } else if (review and !m.yes) {
            // No selected: Enter edits the row under the cursor.
            if (views.reviewSelected(m)) |key| m.jumpTo(key);
        } else if (m.yes) {
            // Never start without a committed strategy (the backend would fail
            // closed on an empty one anyway).
            const strat = m.picks.get("disk");
            if (!eql(u8, strat, "whole") and !eql(u8, strat, "alongside") and !eql(u8, strat, "custom")) return .none;
            // Hard blocks (BIOS boot, no package source, invalid custom
            // selection): reviewBody shows the reason.
            if (eql(u8, s.key, "review") and layout.reviewBlockReason(m).len > 0) return .none;
            // A destructive step needs the typed "ERASE" first.
            if (layout.needsEraseAck(m)) {
                m.wipe_stage = 1;
                m.erase_input = "";
                return .none;
            }
            return beginInstall(m);
        }
    }
    return .none;
}

/// Moves Review's cursor and returns the buttons to No, so Enter edits the row
/// moved to.
fn moveReview(m: *Model, d: i64) void {
    const keys = views.reviewTargets(m);
    if (keys.len == 0) return;
    const cur = views.reviewSelected(m).?;
    var i: i64 = 0;
    for (keys, 0..) |key, n| if (eql(u8, key, cur)) {
        i = @intCast(n);
    };
    m.review_sel = keys[@intCast(ui.clamp(i + d, 0, @as(i64, @intCast(keys.len)) - 1))];
    m.yes = false;
}
