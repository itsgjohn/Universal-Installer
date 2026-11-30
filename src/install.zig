// install.zig: the handoff to the install backend: its environment, its output,
// and the failure log. Starting and streaming the backend is the event loop's
// job.
const std = @import("std");
const app = @import("app.zig");
const i18n = @import("i18n.zig");
const lists = @import("lists.zig");
const net = @import("net.zig");
const accounts = @import("accounts.zig");
const model = @import("model.zig");
const custom = @import("custom.zig");
const fonts = @import("fonts.zig");
const layout = @import("layout.zig");
const review = @import("screens/review.zig");
const Model = model.Model;

const eql = std.mem.eql;
const def = accounts.def;
pub const Env = accounts.Env;

/// The VOID_* environment the backend reads (see README.md), best effort. The
/// install itself uses installEnvChecked.
pub fn installEnv(m: *const Model) []const []const u8 {
    return installEnvChecked(m).env;
}

pub fn installEnvChecked(m: *const Model) Env {
    // Comma lists, main layout first, one variant slot per layout.
    const xkb = m.xkbLayouts(app.arena);
    const layouts = app.arena.alloc([]const u8, xkb.len) catch app.oom();
    const variants = app.arena.alloc([]const u8, xkb.len) catch app.oom();
    for (xkb, layouts, variants) |x, *l, *v| {
        l.* = x.layout;
        v.* = x.variant;
    }
    const timezone = switch (lists.normalizeTimezone(def(m.picks.get(model.pickKey(.timezone)), model.default_timezone))) {
        .ok => |v| v,
        .err => |e| return .{ .err = app.print("time zone: {s}", .{e}) },
    };
    const strategy = m.picks.get(model.pickKey(.disk));
    var env: std.ArrayList([]const u8) = .empty;
    const put = struct {
        fn f(list: *std.ArrayList([]const u8), key: []const u8, value: []const u8) void {
            app.append([]const u8, list, app.join(&.{ key, "=", value }));
        }
    }.f;

    put(&env, "VOID_DISK", m.disk_dev);
    // No default for the strategy: an empty value must reach the backend so it
    // fails closed. Defaulting to "whole" would be a silent wipe path.
    put(&env, "VOID_STRATEGY", strategy);
    put(&env, "VOID_HOSTNAME", def(m.picks.get(model.pickKey(.hostname)), model.default_hostname));
    put(&env, "VOID_USERNAME", def(m.picks.get("username"), model.default_hostname));
    put(&env, "VOID_PASSWORD_HASH", m.pw_hash);
    put(&env, "VOID_KEYMAP", def(m.picks.get(model.pickKey(.keyboard)), model.default_keymap));
    put(&env, "VOID_XKB_LAYOUT", std.mem.join(app.arena, ",", layouts) catch app.oom());
    put(&env, "VOID_XKB_VARIANT", std.mem.join(app.arena, ",", variants) catch app.oom());
    put(&env, "VOID_XKB_OPTIONS", m.xkbOptions());
    put(&env, "VOID_LOCALE", def(m.picks.get(model.pickKey(.locale)), model.default_locale));
    put(&env, "VOID_EXTRA_LOCALES", std.mem.join(app.arena, " ", m.picks.extras(model.pickKey(.locale))) catch app.oom());
    env.appendSlice(app.arena, fonts.fontsEnv(m)) catch app.oom();
    put(&env, "VOID_LANG", i18n.lang());
    put(&env, "VOID_TIMEZONE", timezone);
    // An offline live medium carries its own package repository.
    if (net.offlineRepo()) |path| {
        put(&env, "VOID_ONLINE", "0");
        put(&env, "VOID_OFFLINE_REPO", path);
    } else {
        put(&env, "VOID_ONLINE", "1");
    }
    if (eql(u8, m.picks.get(model.pickKey(.encryption)), "LUKS")) {
        put(&env, "VOID_ENCRYPT", "1");
        put(&env, "VOID_LUKS_PASSPHRASE", m.luks_pass);
    }
    // A custom install names its partitions; the others hand over sizes.
    if (eql(u8, strategy, "custom")) {
        env.appendSlice(app.arena, custom.customEnv(m)) catch app.oom();
    } else {
        put(&env, "VOID_ESP_GIB", app.print("{d}", .{m.esp_g}));
        put(&env, "VOID_SWAP_GIB", app.print("{d}", .{m.swap_g}));
        put(&env, "VOID_ESP_MODE", layout.espMode(m));
    }
    // Alongside gets either a free region or a resize request, never both. After
    // a resize the backend re-probes the gap itself.
    if (eql(u8, strategy, "alongside")) {
        if (layout.carving(m)) {
            put(&env, "VOID_RESIZE_PART", m.resize_parts[@intCast(m.carve_part)].dev);
            put(&env, "VOID_RESIZE_TAKE_MIB", app.print("{d}", .{m.carve_take_mib}));
        } else if (m.region_end > 0) {
            put(&env, "VOID_REGION_START", app.print("{d}", .{m.region_start}));
            put(&env, "VOID_REGION_END", app.print("{d}", .{m.region_end}));
        }
    }
    // The typed "ERASE" authorizes one destructive step, by
    // strategy: never emit both tokens. A disk that was blank at Review needed no
    // ack, but a failed attempt that reached partitioning left its own debris
    // there, so the retry may wipe it. A preflight failure earns no token.
    if (!review.eraseTyped(m) and m.retried and m.partitioned and eql(u8, strategy, "whole") and m.existing.len == 0) {
        put(&env, "VOID_WIPE_CONFIRMED", "1");
    }
    if (review.eraseTyped(m)) {
        if (eql(u8, strategy, "whole") or eql(u8, strategy, "custom")) {
            put(&env, "VOID_WIPE_CONFIRMED", "1");
        } else if (eql(u8, strategy, "alongside")) {
            // Also on a retry: the failed attempt's half-made partitions are
            // unknown to the earlier probe, and the ack already covers this disk.
            if (m.reclaim.len > 0 or m.retried) put(&env, "VOID_RECLAIM_LEFTOVERS", "1");
        }
    }
    const account = accounts.accountsEnv(m);
    if (account.err) |e| return .{ .env = env.items, .err = e };
    env.appendSlice(app.arena, account.env) catch app.oom();
    return .{ .env = env.items };
}

/// The backend's @@STEP ids, in hook order. step_labels names the same stages.
pub const stages = [_][]const u8{
    "preflight", "partition", "filesystems", "mount",  "deploy-image",
    "configure", "accounts",  "bootloader",  "finish",
};

pub const step_labels = [stages.len][]const u8{
    "Checking the system",                 "Partitioning the disk",
    "Creating filesystems and subvolumes", "Mounting the target",
    "Deploying the system image",          "Configuring the system",
    "Creating accounts",                   "Installing the bootloader",
    "Finishing up",
};

/// The install row of a backend @@STEP id.
pub fn stepIndex(id: []const u8) ?usize {
    for (stages, 0..) |s, i| if (eql(u8, s, id)) return i;
    return null;
}

/// The length of an ANSI CSI escape at the start of s, or 0.
fn csiLen(s: []const u8) usize {
    if (s.len < 2 or s[0] != 0x1b or s[1] != '[') return 0;
    var i: usize = 2;
    while (i < s.len and (std.ascii.isDigit(s[i]) or s[i] == ';' or s[i] == '?')) i += 1;
    while (i < s.len and s[i] >= ' ' and s[i] <= '/') i += 1;
    if (i < s.len and s[i] >= '@' and s[i] <= '~') return i + 1;
    return 0;
}

/// Flattens a child's terminal output into a plain string: only the last segment
/// a carriage-return progress bar left, no ANSI escapes, no control bytes.
pub fn sanitizeLine(line: []const u8) []const u8 {
    const s = if (std.mem.lastIndexOfScalar(u8, line, '\r')) |i| line[i + 1 ..] else line;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const n = csiLen(s[i..]);
        if (n > 0) {
            i += n;
            continue;
        }
        const c = s[i];
        if (c == '\t' or (c >= 0x20 and c != 0x7f)) app.append(u8, &out, c);
        i += 1;
    }
    return out.items;
}

fn writeLog(path: []const u8, data: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(app.io, .{
        .sub_path = path,
        .data = data,
        .flags = .{ .permissions = .fromMode(0o600) },
    });
}

/// Writes the captured output to a log file and shows the failure screen naming
/// it.
pub fn failInstall(m: *Model, step: []const u8) void {
    m.state = .failed;
    m.fail_step = step;
    m.log_path = app.paths.install_log;
    var b: std.ArrayList(u8) = .empty;
    for (m.install_log.items) |l| {
        b.appendSlice(app.arena, l) catch app.oom();
        app.append(u8, &b, '\n');
    }
    writeLog(m.log_path, b.items) catch {
        var tmp = app.getenv("TMPDIR");
        if (tmp.len == 0) tmp = "/tmp";
        const dir = app.join(&.{ tmp, "/void-install" });
        std.Io.Dir.cwd().createDirPath(app.io, dir) catch {};
        m.log_path = app.join(&.{ dir, "/install.log" });
        writeLog(m.log_path, b.items) catch {};
    };
}
