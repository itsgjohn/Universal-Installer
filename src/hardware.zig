// hardware.zig: the hardware probe, and the reboot or power-off that ends the
// session.
const std = @import("std");
const app = @import("app.zig");
const i18n = @import("i18n.zig");
const disks = @import("disks.zig");
const strings = @import("strings.zig");

const eql = std.mem.eql;
const startsWith = std.mem.startsWith;
const excludeDisk = disks.excludeDisk;
const liveDisk = disks.liveDisk;
const lsblkPairs = disks.lsblkPairs;
const fields = strings.fields;
const lines = strings.lines;
const parseInt = strings.parseInt;
const trim = strings.trim;

// ───────────────────────── hardware ─────────────────────────

pub const HwInfo = struct {
    cpu: []const u8 = "",
    gpu: []const u8 = "",
    mem: []const u8 = "",
    fw: []const u8 = "",
    disk: []const u8 = "",
    ok: bool = false,
    bios: bool = false,
    secure_boot: bool = false,
};

pub var hw_cache: ?HwInfo = null;

/// The hardware, probed once.
pub fn ensureHW() HwInfo {
    if (hw_cache == null) hw_cache = detectHardware();
    return hw_cache.?;
}

fn detectHardware() HwInfo {
    var h: HwInfo = .{ .ok = true };

    if (app.run(&.{"lscpu"})) |out| {
        var it = lines(out);
        while (it.next()) |l| {
            if (startsWith(u8, l, "Model name:")) {
                h.cpu = trim(l["Model name:".len..]);
                break;
            }
        }
    }

    const cpuinfo = app.readFile("/proc/cpuinfo") orelse "";
    const is_vm = hasCPUFlag(cpuinfo, "hypervisor");

    var gpu_lines: std.ArrayList([]const u8) = .empty;
    if (app.run(&.{ "sh", "-c", "lspci | grep -E 'VGA compatible controller|3D controller|Display controller'" })) |out| {
        var it = lines(out);
        while (it.next()) |l| if (trim(l).len > 0) app.append([]const u8, &gpu_lines, l);
    }
    h.gpu = summarizeGPU(gpu_lines.items);

    if (app.readFile("/proc/meminfo")) |data| {
        var it = lines(data);
        while (it.next()) |l| {
            if (!startsWith(u8, l, "MemTotal:")) continue;
            const f = fields(l);
            if (f.len >= 2) {
                if (parseInt(i64, f[1])) |kb| {
                    const gib: u64 = @intCast(@divTrunc(kb + 512 * 1024, 1024 * 1024));
                    h.mem = app.print("{d} GiB", .{gib});
                }
            }
            break;
        }
    }

    if (uefiBoot()) {
        h.fw = "UEFI";
    } else {
        h.fw = "BIOS"; // blocked in the TUI: the install is UEFI-only
        h.bios = true;
    }
    h.fw = app.join(&.{ h.fw, if (is_vm) i18n.t(" · virtual machine") else i18n.t(" · bare metal") });
    h.secure_boot = secureBootEnabled();

    const rows = lsblkPairs("NAME,SIZE,MODEL,ROTA,TYPE");
    if (rows.len > 0) {
        const live = liveDisk();
        for (rows) |r| {
            if (!eql(u8, r.get("TYPE"), "disk") or excludeDisk(r.get("NAME"), r.get("SIZE"), live)) continue;
            const kind = if (eql(u8, r.get("ROTA"), "1")) "HDD" else "SSD";
            h.disk = trim(app.print("{s} · {s} · {s} ({s})", .{ r.get("NAME"), r.get("SIZE"), r.get("MODEL"), kind }));
            break;
        }
    }

    // Unclassifiable: not a VM and no GPU line at all.
    if (!is_vm and gpu_lines.items.len == 0) h.ok = false;
    return h;
}

/// VOID_DEV_UEFI=1 is for development in containers, which hide
/// /sys/firmware/efi.
fn uefiBoot() bool {
    if (eql(u8, app.getenv("VOID_DEV_UEFI"), "1")) return true;
    return app.exists("/sys/firmware/efi");
}

fn hasCPUFlag(cpuinfo: []const u8, flag: []const u8) bool {
    var it = lines(cpuinfo);
    while (it.next()) |l| {
        if (!startsWith(u8, l, "flags")) continue;
        for (fields(l)) |f| if (eql(u8, f, flag)) return true;
        return false;
    }
    return false;
}

/// The SecureBoot efivar is <attributes:4><value:1>; 1 means enabled.
fn secureBootEnabled() bool {
    const data = app.readFile("/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c") orelse return false;
    return data.len > 0 and data[data.len - 1] == 1;
}

fn summarizeGPU(gpu_lines: []const []const u8) []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (gpu_lines) |l| {
        // Prefer the bracketed marketing name, e.g. "[GeForce RTX 4060]".
        if (std.mem.lastIndexOfScalar(u8, l, '[')) |a| {
            if (std.mem.indexOfScalar(u8, l[a..], ']')) |b| {
                app.append([]const u8, &names, trim(l[a + 1 .. a + b]));
                continue;
            }
        }
        if (std.mem.indexOf(u8, l, ": ")) |i| {
            var rest = l[i + 2 ..];
            if (std.mem.indexOf(u8, rest, ": ")) |j| rest = rest[j + 2 ..];
            app.append([]const u8, &names, trim(rest));
        }
    }
    if (names.items.len == 0) return i18n.t("unclassified");
    return std.mem.join(app.arena, " + ", names.items) catch app.oom();
}

// ───────────────────────── exit ─────────────────────────

/// Runs the done screen's choice. Plain reboot and poweroff work under runit;
/// anything else just returns, ending the session to a shell.
pub fn applyExit(action: []const u8) void {
    if (!eql(u8, action, "reboot") and !eql(u8, action, "poweroff")) return;
    if (!app.succeeds(&.{action})) std.debug.print("void-installer: {s} failed\n", .{action});
}
