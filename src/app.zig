// app.zig: the process-wide context. Everything that reaches outside the
// program (commands, files, environment) goes through here, so tests can
// replace it.
//
// Two allocators exist. `arena` lives as long as the program and holds the
// model's strings and lists (a session is short and these are tiny). The frame
// arena in ui.zig holds rendered text and is reset after every frame.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub var io: std.Io = undefined;
pub var arena: Allocator = undefined;
pub var environ: *std.process.Environ.Map = undefined;

/// Paths the installer reads or writes; tests point them elsewhere.
pub const Paths = struct {
    runtime_dir: []const u8 = "/run/void-installer",
    offline_repo: []const u8 = "/run/initramfs/live/void/repo",
    live_mount: []const u8 = "/run/initramfs/live",
    wifi_conf: []const u8 = "/etc/NetworkManager/conf.d/wifi-backend.conf",
    xkb_file: []const u8 = "/tmp/void-xkb",
    locales_supported: []const u8 = "/usr/share/i18n/SUPPORTED",
    // Void's glibc lists the same locales here, one commented line each.
    libc_locales: []const u8 = "/etc/default/libc-locales",
    keymaps: []const u8 = "/usr/share/kbd/keymaps",
    xkb_rules: []const u8 = "/usr/share/X11/xkb/rules/base.lst",
    zoneinfo: []const u8 = "/usr/share/zoneinfo",
    /// The font catalog; "" reads VOID_FONT_CATALOG, then the built-in copy
    /// (catalog.loadFontCatalog).
    font_catalog: []const u8 = "",
    install_log: []const u8 = "/var/log/void-install.log",
};
pub var paths: Paths = .{};

pub const Output = struct { ok: bool, stdout: []const u8 };

/// Runs a command to completion. Tests replace it with a fake.
pub var runner: *const fn (argv: []const []const u8) Output = execute;

fn execute(argv: []const []const u8) Output {
    const res = std.process.run(arena, io, .{
        .argv = argv,
        .environ_map = environ,
    }) catch return .{ .ok = false, .stdout = "" };
    const ok = switch (res.term) {
        .exited => |code| code == 0,
        else => false,
    };
    return .{ .ok = ok, .stdout = res.stdout };
}

/// A command's trimmed stdout, or null when the tool is missing or fails, so
/// callers fall back.
pub fn run(argv: []const []const u8) ?[]const u8 {
    const out = runner(argv);
    if (!out.ok) return null;
    return std.mem.trim(u8, out.stdout, " \t\r\n\x0b\x0c");
}

/// Runs a command for its exit status only.
pub fn succeeds(argv: []const []const u8) bool {
    return runner(argv).ok;
}

/// An environment variable, "" when unset.
pub fn getenv(name: []const u8) []const u8 {
    return environ.get(name) orelse "";
}

pub fn oom() noreturn {
    @panic("out of memory");
}

/// A permanent copy of s.
pub fn keep(s: []const u8) []const u8 {
    return arena.dupe(u8, s) catch oom();
}

/// A permanent formatted string.
pub fn print(comptime format: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(arena, format, args) catch oom();
}

/// A permanent concatenation.
pub fn join(parts: []const []const u8) []const u8 {
    return std.mem.concat(arena, u8, parts) catch oom();
}

pub fn exists(path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

/// A file's contents in the permanent arena, or null.
pub fn readFile(path: []const u8) ?[]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 22)) catch null;
}

/// A growable list in the permanent arena.
pub fn append(comptime T: type, list: *std.ArrayList(T), v: T) void {
    list.append(arena, v) catch oom();
}

/// A monotonic clock in milliseconds.
pub fn nowMs() i64 {
    return std.Io.Timestamp.now(io, .awake).toMilliseconds();
}
