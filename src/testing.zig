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
const model = @import("model.zig");

pub const Model = model.Model;
pub const Part = disks.Part;
const t = std.testing;

pub const Env = struct {
    arena: *std.heap.ArenaAllocator,
    map: *std.process.Environ.Map,
    dir: []const u8,
    scan: *const fn ([]const u8) []const Part,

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
        return .{ .arena = arena, .map = map, .dir = dir, .scan = custom.scan_disk };
    }

    pub fn deinit(e: Env) void {
        custom.scan_disk = e.scan;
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
};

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
    m.idx = model.flowIndex(m.flow, key) orelse @panic("no such step");
}
