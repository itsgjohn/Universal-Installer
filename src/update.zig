// update.zig: what each event does to the model (Go's Update and onKey). The
// event loop in main.zig feeds it; tests call it directly.
//
// The result is a Cmd telling the loop what else to do: quit, hand the terminal
// to cfdisk, start the backend, or kill it. Ticks need no command: the loop asks
// tickMs for the next interval after every event.
const std = @import("std");
const app = @import("app.zig");
const i18n = @import("i18n.zig");
const banner = @import("banner.zig");
const install = @import("install.zig");
const model = @import("model.zig");
const ui = @import("ui.zig");
const custom = @import("custom.zig");
const layout = @import("layout.zig");
const screen = @import("screen.zig");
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
        .wizard => m.enter_pos < 0.99 or m.cur().id == .partitions,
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
            screen.resize(m);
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
            if (m.cur().id == .partitions) {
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
pub fn beginInstall(m: *Model) Cmd {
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

    if (!screen.typing(m)) {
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
    return screen.key(m, k);
}
