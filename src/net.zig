// net.zig: the Wi-Fi list and connection, the online check, the live medium's
// package repository and the network interface.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const i18n = @import("i18n.zig");
const Item = @import("picker.zig").Item;
const strings = @import("strings.zig");

const eql = std.mem.eql;
const endsWith = std.mem.endsWith;
const contains = strings.contains;
const lines = strings.lines;
const parseI64 = strings.parseI64;
const trim = strings.trim;
const whitespace = strings.whitespace;

// ───────────────────────── Wi-Fi list ─────────────────────────

/// The cached nearby networks. --rescan no never blocks the UI on a scan.
pub fn sysSSIDs() []const Item {
    const out = app.run(&.{ "nmcli", "-t", "-f", "SSID,SIGNAL,SECURITY", "dev", "wifi", "list", "--rescan", "no" }) orelse return &.{};
    var items: std.ArrayList(Item) = .empty;
    var it = lines(out);
    next: while (it.next()) |line| {
        const f = splitNMTerse(line);
        if (f.len < 3 or f[0].len == 0) continue;
        for (items.items) |seen| if (eql(u8, seen.key, f[0])) continue :next;
        const sec = if (f[2].len == 0) "open" else f[2];
        app.append(Item, &items, .{ .key = f[0], .label = f[0], .hint = app.join(&.{ bars(f[1]), " · ", sec }) });
    }
    return items.items;
}

/// Splits an `nmcli -t` line on unescaped ':' and unescapes the values (a
/// literal ':' is "\:" and a literal '\' is "\\").
pub fn splitNMTerse(line: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var b: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        const c = line[i];
        if (c == '\\' and i + 1 < line.len) {
            app.append(u8, &b, line[i + 1]);
            i += 1;
        } else if (c == ':') {
            app.append([]const u8, &out, b.items);
            b = .empty;
        } else {
            app.append(u8, &b, c);
        }
    }
    app.append([]const u8, &out, b.items);
    return out.items;
}

/// A 0-100 signal value as a four-cell bar graph.
fn bars(signal: []const u8) []const u8 {
    const n = parseI64(trim(signal));
    const full: usize = @intCast(std.math.clamp(@divTrunc(n, 25), 0, 4));
    const blocks = "▆▆▆▆";
    return app.join(&.{ blocks[0 .. full * "▆".len], "____"[0 .. 4 - full] });
}

// ───────────────────────── network ─────────────────────────

/// Whether the file pins `wifi.backend = wpa_supplicant` at the start of a line.
fn pinsWpaSupplicant(conf: []const u8) bool {
    var start: usize = 0;
    while (true) {
        var rest = std.mem.trimStart(u8, conf[start..], whitespace);
        match: {
            for ([_][]const u8{ "wifi.backend", "=", "wpa_supplicant" }, 0..) |word, i| {
                if (i > 0) rest = std.mem.trimStart(u8, rest, whitespace);
                if (!std.ascii.startsWithIgnoreCase(rest, word)) break :match;
                rest = rest[word.len..];
            }
            return true;
        }
        start = (std.mem.indexOfScalarPos(u8, conf, start, '\n') orelse return false) + 1;
    }
}

/// NetworkManager's Wi-Fi backend in the live session. Anything that is not an
/// explicit wpa_supplicant pin reads as iwd. The installer carries the final
/// setting into the target so first boot uses the backend that associated here.
pub fn activeWifiBackend() []const u8 {
    if (app.readFile(app.paths.wifi_conf)) |conf| {
        if (pinsWpaSupplicant(conf)) return "wpa_supplicant";
    }
    return "iwd";
}

pub fn otherWifiBackend(current: []const u8) []const u8 {
    return if (eql(u8, current, "wpa_supplicant")) "iwd" else "wpa_supplicant";
}

/// Repoints NetworkManager at backend, restarts it, and waits (bounded) for the
/// Wi-Fi device to come back. iwd cannot associate with WPA3-SAE networks, so
/// the connect path falls back through here.
fn switchWifiBackend(backend: []const u8) bool {
    const body = app.join(&.{
        "# Set by the " ++ ui.product_name ++ " installer: the Wi-Fi backend that associated in the\n",
        "# live session, carried into the target so first boot stays online.\n",
        "[device]\nwifi.backend=",
        backend,
        "\n",
    });
    std.Io.Dir.cwd().writeFile(app.io, .{ .sub_path = app.paths.wifi_conf, .data = body }) catch return false;
    const to_wpa = eql(u8, backend, "wpa_supplicant");
    const leaving: []const u8 = if (to_wpa) "iwd" else "wpa_supplicant";
    // Under runit NetworkManager cannot start iwd by D-Bus activation, so the
    // supervised service is raised by hand; wpa_supplicant is bus-activated.
    _ = app.succeeds(&.{ "sv", "down", leaving });
    if (!to_wpa) _ = app.succeeds(&.{ "sv", "up", "iwd" });
    if (!app.succeeds(&.{ "sv", "restart", "NetworkManager" })) return false;
    for (0..20) |_| {
        if (app.run(&.{ "nmcli", "-t", "-f", "TYPE,STATE", "dev" })) |out| {
            if (contains(out, "wifi:")) break;
        }
        std.Io.sleep(app.io, .fromMilliseconds(250), .awake) catch break;
    }
    return true;
}

/// Joins a network with nmcli; if the live backend cannot associate, switches to
/// the other one and retries once.
pub fn wifiConnect(ssid: []const u8, pass: []const u8) bool {
    if (nmWifiConnect(ssid, pass)) return true;
    return switchWifiBackend(otherWifiBackend(activeWifiBackend())) and nmWifiConnect(ssid, pass);
}

fn nmWifiConnect(ssid: []const u8, pass: []const u8) bool {
    if (pass.len == 0) return app.succeeds(&.{ "nmcli", "dev", "wifi", "connect", ssid });
    return app.succeeds(&.{ "nmcli", "dev", "wifi", "connect", ssid, "password", pass });
}

/// Whether the live system already has internet, and nothing else.
pub fn netOnline() bool {
    net_iface = null; // the route may have changed
    if (app.run(&.{ "ip", "-4", "route" })) |out| {
        if (contains(out, "default")) return true;
    }
    // No default route: probe over HTTPS. Many firewalls drop ping even where
    // package mirrors are reachable.
    return app.succeeds(&.{ "curl", "-fsS", "--max-time", "4", "-o", "/dev/null", "https://repo-default.voidlinux.org/" });
}

/// The path of the live medium's package repository, when it has a usable one.
pub fn offlineRepo() ?[]const u8 {
    const path = app.paths.offline_repo;
    // Screens ask every frame, so the scratch string goes in the frame arena.
    const index = ui.cat(&.{ path, "/x86_64-repodata" });
    const st = std.Io.Dir.cwd().statFile(app.io, index, .{}) catch return null;
    if (st.kind == .directory) return null;
    var dir = std.Io.Dir.cwd().openDir(app.io, path, .{ .iterate = true }) catch return null;
    defer dir.close(app.io);
    var it = dir.iterate();
    while (it.next(app.io) catch return null) |entry| {
        if (endsWith(u8, entry.name, ".xbps")) return path;
    }
    return null;
}

pub fn hasOfflineRepo() bool {
    return offlineRepo() != null;
}

/// netInterface's answer, kept until the next connectivity probe: the screen
/// asks every frame, and running a command 30 times a second is wasteful.
pub var net_iface: ?[]const u8 = null;

/// The default route's interface name, for the connected screen.
pub fn netInterface() []const u8 {
    if (net_iface) |name| return name;
    var name = i18n.t("online");
    if (app.run(&.{ "sh", "-c", "ip -4 route show default | awk '{print $5; exit}'" })) |out| {
        if (out.len > 0) name = out;
    }
    net_iface = name;
    return name;
}
