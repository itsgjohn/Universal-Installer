// testing.zig: shared setup for the tests. Each test gets fresh arenas, its own
// copy of the environment, default paths and empty probe caches, plus a scratch
// directory under /tmp (never inside the source tree).
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const catalog = @import("catalog.zig");
const disks = @import("disks.zig");
const hardware = @import("hardware.zig");
const net = @import("net.zig");
const xkb = @import("xkb.zig");
const custom = @import("custom.zig");
const update = @import("update.zig");
const views = @import("views.zig");
const model = @import("model.zig");

pub const Model = model.Model;
pub const Part = disks.Part;
const t = std.testing;

pub const Env = struct {
    arena: *std.heap.ArenaAllocator,
    map: *std.process.Environ.Map,
    dir: []const u8,
    scan: *const fn ([]const u8) []const Part,
    runner: *const fn ([]const []const u8) app.Output,

    pub fn init() Env {
        const arena = t.allocator.create(std.heap.ArenaAllocator) catch app.oom();
        arena.* = .init(t.allocator);
        app.io = t.io;
        app.arena = arena.allocator();
        ui.fa = arena.allocator();
        const map = app.arena.create(std.process.Environ.Map) catch app.oom();
        map.* = t.environ.createMap(app.arena) catch @panic("environment");
        app.environ = map;
        app.paths = .{};
        // The picker lists must not depend on the machine running the tests.
        // zoneinfo stays real: the time zone checks need an actual database.
        app.paths.locales_supported = "/nonexistent";
        app.paths.libc_locales = "/nonexistent";
        app.paths.keymaps = "/nonexistent";
        app.paths.xkb_rules = "/nonexistent";
        // The built-in font catalog, whatever the shell exports.
        map.put("VOID_FONT_CATALOG", "") catch app.oom();
        hardware.hw_cache = null;
        net.net_iface = null;
        xkb.xkb_rules = null;
        xkb.xkb_layouts = null;
        xkb.xkb_variants = .empty;
        catalog.loadFontCatalog() catch unreachable; // the built-in copy
        ui.ascii = false;
        ui.nerd = true;
        ui.g = .{};
        var random: [8]u8 = undefined;
        t.io.random(&random);
        const dir = app.print("/tmp/void-test-{x}", .{std.mem.readInt(u64, &random, .little)});
        std.Io.Dir.cwd().createDirPath(t.io, dir) catch @panic("scratch directory");
        // A failed install's log must never land in /var/log from a test.
        app.paths.install_log = app.join(&.{ dir, "/install.log" });
        return .{ .arena = arena, .map = map, .dir = dir, .scan = custom.scan_disk, .runner = app.runner };
    }

    pub fn deinit(e: Env) void {
        custom.scan_disk = e.scan;
        app.runner = e.runner;
        std.Io.Dir.cwd().deleteTree(t.io, e.dir) catch {};
        e.arena.deinit();
        t.allocator.destroy(e.arena);
    }

    pub fn setenv(e: Env, key: []const u8, value: []const u8) void {
        e.map.put(key, value) catch app.oom();
    }

    /// Points VOID_BACKEND at a script that prints canned probe lines.
    pub fn stubBackend(e: Env, probe_out: []const u8) void {
        const path = app.join(&.{ e.dir, "/void-install-backend" });
        std.Io.Dir.cwd().writeFile(t.io, .{
            .sub_path = path,
            .data = app.join(&.{ "#!/bin/sh\ncat <<'PROBE_EOF'\n", probe_out, "\nPROBE_EOF\n" }),
            .flags = .{ .permissions = .fromMode(0o755) },
        }) catch @panic("write stub");
        e.setenv("VOID_BACKEND", path);
    }

    /// A freshly started installer on the fixed `machine`, at the intro screen on
    /// a 112x42 grid. Commands answer from `fakeMachine` and the disk probes from
    /// the stub backend, so call `stubBackend` again to change what they report.
    pub fn boot(e: Env) Model {
        machine = .{};
        real_runner = e.runner;
        app.runner = fakeMachine;
        e.setenv("VOID_KB_PRESET", "");
        e.setenv("VOID_SESSION", "");
        e.setenv("VOID_DEV_UEFI", "1"); // containers hide /sys/firmware/efi
        app.paths.live_mount = "/nonexistent";
        app.paths.offline_repo = "/nonexistent";
        app.paths.wifi_conf = app.join(&.{ e.dir, "/wifi-backend.conf" });
        app.paths.xkb_file = app.join(&.{ e.dir, "/void-xkb" });
        e.stubBackend("verdict ok");
        var m = Model.init();
        m.w = 112;
        m.h = 42;
        return m;
    }
};

/// What the fixed machine reports; tests change it after `Env.boot`.
pub const Machine = struct {
    online: bool = true,
    /// `lsblk -P` partition lines for the one disk, /dev/vda; blank by default.
    parts: []const u8 = "",
};
pub var machine: Machine = .{};

/// The only Wi-Fi passphrase the machine refuses.
pub const wrong_passphrase = "wrong";

var real_runner: *const fn ([]const []const u8) app.Output = undefined;

fn fakeMachine(argv: []const []const u8) app.Output {
    const eql = std.mem.eql;
    const cmd = argv[0];
    const last = argv[argv.len - 1];
    // The stub backend is a real script.
    if (std.mem.endsWith(u8, cmd, "/void-install-backend")) return real_runner(argv);
    const out: ?[]const u8 = if (eql(u8, cmd, "lsblk") and eql(u8, argv[1], "-dpno"))
        "NAME=\"/dev/vda\" SIZE=\"100G\" MODEL=\"Test Disk\" TRAN=\"virtio\" ROTA=\"0\" TYPE=\"disk\""
    else if (eql(u8, cmd, "lsblk") and eql(u8, argv[1], "-pnbo"))
        machine.parts
    else if (eql(u8, cmd, "blkid"))
        "gpt"
    else if (eql(u8, cmd, "blockdev"))
        "107374182400"
    else if (eql(u8, cmd, "locale"))
        "C.utf8\nde_DE.utf8\nen_US.utf8"
    else if (eql(u8, cmd, "sh") and std.mem.startsWith(u8, last, "ip -4 route"))
        if (machine.online) "eth0" else ""
    else if (eql(u8, cmd, "sh") and std.mem.startsWith(u8, last, "lspci | grep"))
        "00:02.0 VGA compatible controller: Test GPU"
    else if (eql(u8, cmd, "ip"))
        if (machine.online) "default via 10.0.0.1 dev eth0" else ""
    else if (eql(u8, cmd, "nmcli") and argv.len > 3 and eql(u8, argv[3], "connect")) connect: {
        if (eql(u8, last, wrong_passphrase)) break :connect null;
        machine.online = true;
        break :connect "";
    } else if (eql(u8, cmd, "nmcli"))
        "HomeNet:80:WPA2"
    else
        null;
    return .{ .ok = out != null, .stdout = out orelse "" };
}

/// Sends each key through `update.update`, lets the card finish sliding in, and
/// returns the screen as a user reads it. The command a key returns is dropped.
pub fn drive(m: *Model, keys: []const []const u8) []const u8 {
    for (keys) |k| {
        _ = update.update(m, .{ .key = k });
        var ticks: usize = 0;
        while (m.state == .wizard and m.enter_pos < 0.99 and ticks < 300) : (ticks += 1) {
            _ = update.update(m, .frame);
        }
    }
    return stripSgr(views.view(m));
}

/// Review as the user reads it, for a model set up by hand: parks m on Review
/// (giving it the full flow if it has none) on a grid tall enough that no row
/// is dropped, without loading the step, and returns the screen text.
pub fn reviewScreen(m: *Model) []const u8 {
    if (m.flow.len == 0) m.flow = model.steps();
    atStep(m, "review");
    m.state = .wizard;
    m.enter_pos = 1;
    m.w = 112;
    m.h = 67;
    return drive(m, &.{});
}

/// Types ASCII text one key at a time.
pub fn typeText(m: *Model, text: []const u8) []const u8 {
    for (text) |c| _ = drive(m, &.{if (c == ' ') "space" else app.keep(&.{c})});
    return drive(m, &.{});
}

pub const KV = struct { []const u8, []const u8 };

/// A zero model with the given picks.
pub fn withPicks(picks: []const KV) Model {
    var m: Model = .{};
    for (picks) |kv| m.picks.put(kv[0], kv[1]);
    return m;
}

pub fn strategy(name: []const u8) Model {
    return withPicks(&.{.{ "disk", name }});
}

pub fn envValue(env: []const []const u8, name: []const u8) ?[]const u8 {
    for (env) |e| {
        if (e.len > name.len and e[name.len] == '=' and std.mem.startsWith(u8, e, name)) return e[name.len + 1 ..];
    }
    return null;
}

/// Whether env carries an exact NAME=VALUE line.
pub fn envHas(env: []const []const u8, want: []const u8) bool {
    for (env) |e| if (std.mem.eql(u8, e, want)) return true;
    return false;
}

pub const contains = @import("strings.zig").contains;

pub fn expectContains(s: []const u8, needle: []const u8) !void {
    if (!contains(s, needle)) {
        std.debug.print("\"{s}\" not found in:\n{s}\n", .{ needle, s });
        return error.TestExpectedContains;
    }
}

/// The grids a live install lands on: the VT before KMS (80x24, 80x25), common
/// framebuffer/font pairs, and 1920x1080 at 8x16 (240x67).
pub const grid_sizes = [_][2]i64{ .{ 56, 16 }, .{ 60, 18 }, .{ 70, 20 }, .{ 80, 22 }, .{ 80, 24 }, .{ 80, 25 }, .{ 80, 30 }, .{ 100, 30 }, .{ 128, 48 }, .{ 240, 67 } };

/// s without SGR styling: the text a user reads.
pub fn stripSgr(s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var esc = false;
    for (s) |c| {
        if (c == 0x1b) {
            esc = true;
        } else if (esc) {
            if (c == 'm') esc = false;
        } else {
            app.append(u8, &out, c);
        }
    }
    return out.items;
}

/// The wizard parked on the step `key`.
pub fn atStep(m: *Model, key: []const u8) void {
    for (m.flow, 0..) |s, i| if (std.mem.eql(u8, s.key, key)) {
        m.idx = i;
        return;
    };
    @panic("no such step");
}
