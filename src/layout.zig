// layout.zig: the guided disk layout: how much space goes where, what can be
// resized, and why a layout or an install is blocked.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const i18n = @import("i18n.zig");
const disks = @import("disks.zig");
const net = @import("net.zig");
const model = @import("model.zig");
const custom = @import("custom.zig");
const views = @import("views.zig");
const Model = model.Model;
const Part = disks.Part;
const ResizePart = disks.ResizePart;

const eql = std.mem.eql;
const min_root = model.min_root_gib;
const boot_gib = model.alongside_boot_gib;

/// Arrow steps for scrubbing a resize: fine and coarse.
pub const carve_step_mib = 1024;
pub const carve_big_step_mib = 10 * 1024;

/// One adjustable row of the layout page.
pub const Row = struct {
    kind: Kind,
    key: []const u8,
    index: usize = 0, // into kept, reclaim or resize_parts
    label: []const u8 = "",
    sub: []const u8 = "",
    tag: Tag = .none,

    pub const Kind = enum { size, region, carve, keep, reclaim };
    pub const Tag = enum { none, required, recommended, optional };
};

fn strategy(m: *const Model) []const u8 {
    return m.picks.get(model.pickKey(.disk));
}

fn alongside(m: *const Model) bool {
    return eql(u8, strategy(m), "alongside");
}

pub fn keptG(m: *const Model) i64 {
    var n: i64 = 0;
    for (m.kept) |k| n += k.size;
    return n;
}

/// Whether the target disk holds any partition. Review then demands the typed
/// "ERASE" before a whole-disk install.
pub fn diskPopulated(m: *const Model) bool {
    return m.existing.len > 0;
}

/// Usable free space (GiB) for an alongside install: the take when resizing,
/// otherwise the free region plus the leftovers the backend frees first.
pub fn freeAlongside(m: *const Model) i64 {
    if (carving(m)) return carveTakeG(m);
    return m.free_g + m.reclaim_g;
}

/// The least that can be taken: the install's own minimum.
pub fn carveFloorMiB(_: *const Model) i64 {
    return @as(i64, boot_gib + min_root) * 1024;
}

/// The most that can be taken from p: its headroom above its smallest size.
pub fn carveCeilMiB(_: *const Model, p: ResizePart) i64 {
    return p.size_mib - p.min_mib;
}

/// The pre-selected take: half the headroom, capped at 64 GiB, never below the
/// floor.
pub fn carveDefaultMiB(m: *const Model, p: ResizePart) i64 {
    const half = @min(@divTrunc(carveCeilMiB(m, p), 2), 64 * 1024);
    return ui.clamp(half, carveFloorMiB(m), carveCeilMiB(m, p));
}

pub fn carveablePart(m: *const Model, p: ResizePart) bool {
    return p.shrinkable and carveCeilMiB(m, p) >= carveFloorMiB(m);
}

/// Whether the layout page shows the resize picker.
pub fn carveUI(m: *const Model) bool {
    return alongside(m) and m.resize_parts.len > 0;
}

/// Whether a partition is selected to be shrunk.
pub fn carving(m: *const Model) bool {
    return carveUI(m) and m.carve_part >= 0 and m.carve_part < @as(i64, @intCast(m.resize_parts.len));
}

pub fn carveTakeG(m: *const Model) i64 {
    return @divTrunc(m.carve_take_mib, 1024);
}

pub fn hasCarveable(m: *const Model) bool {
    for (m.resize_parts) |p| if (carveablePart(m, p)) return true;
    return false;
}

/// Pre-selects the largest shrinkable partition.
pub fn selectDefaultCarve(m: *Model) void {
    var best: ?usize = null;
    for (m.resize_parts, 0..) |p, i| {
        if (carveablePart(m, p) and (best == null or p.size_mib > m.resize_parts[best.?].size_mib)) best = i;
    }
    if (best) |i| {
        m.carve_part = @intCast(i);
        m.carve_take_mib = carveDefaultMiB(m, m.resize_parts[i]);
    }
}

/// Selects resize_parts[i] and moves its take by delta, within bounds. A zero
/// delta just selects.
pub fn carveScrub(m: *Model, i: i64, delta_mib: i64) void {
    if (i < 0 or i >= @as(i64, @intCast(m.resize_parts.len))) return;
    const p = m.resize_parts[@intCast(i)];
    if (m.carve_part != i) {
        m.carve_part = i;
        m.carve_take_mib = carveDefaultMiB(m, p);
    }
    m.carve_take_mib = ui.clamp(m.carve_take_mib + delta_mib, carveFloorMiB(m), carveCeilMiB(m, p));
    clampSwapToLayout(m); // the root pool moved
}

/// Whether Review must demand the typed "ERASE": a whole-disk wipe of a
/// populated disk, an alongside install that frees leftovers, or a custom one.
pub fn needsEraseAck(m: *const Model) bool {
    if (eql(u8, strategy(m), "whole")) return diskPopulated(m);
    if (alongside(m)) return m.reclaim.len > 0;
    return eql(u8, strategy(m), "custom");
}

pub fn espMode(m: *const Model) []const u8 {
    if (!alongside(m)) return "auto";
    // No existing ESP: the installer creates its own in the free space.
    if (eql(u8, m.probe_verdict, "create-esp")) return "dedicated";
    if (m.esp_free_kib < 0) return "auto";
    if (m.esp_free_kib >= 8192) return "shared";
    return "dedicated";
}

/// The new root's size before the swapfile, which is carved from it.
pub fn availRoot(m: *const Model) i64 {
    const a = if (alongside(m))
        freeAlongside(m) - boot_gib
    else
        m.disk_g - keptG(m) - m.esp_g;
    return @max(a, 0);
}

/// The swapfile cap: at most 64 GiB, always leaving the root floor.
pub fn swapCeil(m: *const Model) i64 {
    return ui.clamp(availRoot(m) - min_root, 0, 64);
}

pub fn clampSwapToLayout(m: *Model) void {
    m.swap_g = ui.clamp(m.swap_g, 0, swapCeil(m));
}

pub fn layoutRows(m: *const Model) []const Row {
    var rows: std.ArrayList(Row) = .empty;
    const add = struct {
        fn f(list: *std.ArrayList(Row), r: Row) void {
            list.append(ui.fa, r) catch app.oom();
        }
    }.f;
    if (carveUI(m)) {
        // A radio group: use the free gap, or shrink a partition. Partitions
        // that cannot be shrunk show as dimmed reasons in the body.
        if (m.free_g >= min_root + boot_gib) {
            add(&rows, .{ .kind = .region, .key = "region", .label = i18n.t("Use free space"), .sub = i18n.tf("{d} GiB is already free", .{@as(u64, @intCast(m.free_g))}) });
        }
        var n: usize = 0;
        for (m.resize_parts) |p| {
            if (carveablePart(m, p)) n += 1;
        }
        for (m.resize_parts, 0..) |p, i| {
            if (!carveablePart(m, p)) continue;
            var label = i18n.t("Space for " ++ ui.product_name);
            if (n > 1) {
                const short = if (std.mem.startsWith(u8, p.dev, "/dev/")) p.dev[5..] else p.dev;
                label = ui.cat(&.{ label, " · ", short });
            }
            add(&rows, .{ .kind = .carve, .key = ui.fmt("carve{d}", .{i}), .index = i, .label = label });
        }
    } else {
        for (m.kept, 0..) |k, i| {
            add(&rows, .{ .kind = .keep, .key = ui.fmt("keep{d}", .{i}), .index = i, .label = k.dev });
        }
    }
    // Leftovers show as freed, never kept.
    for (m.reclaim, 0..) |r, i| {
        add(&rows, .{ .kind = .reclaim, .key = ui.fmt("reclaim{d}", .{i}), .index = i, .label = r.dev, .sub = i18n.t("failed install, will be freed") });
    }
    // The alongside boot partition is fixed at 2 GiB.
    if (!alongside(m)) {
        add(&rows, .{ .kind = .size, .key = "esp", .label = i18n.t("ESP size"), .sub = "/boot/efi · fat32", .tag = .required });
    }
    add(&rows, .{ .kind = .size, .key = "swap", .label = i18n.t("Swap (swapfile)"), .sub = i18n.t("0 = none · carved from root"), .tag = .optional });
    return rows.items;
}

/// A size row's value, bounds and arrow steps.
pub const Spec = struct { value: i64, min: i64, max: i64, step: i64, big: i64 };

pub fn rowSpec(m: *const Model, key: []const u8) Spec {
    if (eql(u8, key, "esp")) return .{ .value = m.esp_g, .min = 1, .max = 4, .step = 1, .big = 1 };
    if (eql(u8, key, "swap")) return .{ .value = m.swap_g, .min = 0, .max = swapCeil(m), .step = 2, .big = 8 };
    return .{ .value = 0, .min = 0, .max = 1, .step = 1, .big = 1 };
}

pub fn setRow(m: *Model, key: []const u8, value: i64) void {
    const spec = rowSpec(m, key);
    const v = ui.clamp(value, spec.min, spec.max);
    if (eql(u8, key, "esp")) {
        m.esp_g = v;
        clampSwapToLayout(m); // the ESP eats space
    } else if (eql(u8, key, "swap")) {
        m.swap_g = v;
    }
}

pub fn partKey(m: *Model, k: []const u8) void {
    const rows = layoutRows(m);
    const r = rows[@intCast(m.lsel)];
    const last: i64 = @intCast(rows.len - 1);
    const is = struct {
        fn f(key: []const u8, a: []const u8, b: []const u8) bool {
            return eql(u8, key, a) or eql(u8, key, b);
        }
    }.f;
    var delta: i64 = 0; // -2 big left, -1 left, 1 right, 2 big right
    if (is(k, "up", "k")) {
        m.lsel = ui.clamp(m.lsel - 1, 0, last);
    } else if (is(k, "down", "j")) {
        m.lsel = ui.clamp(m.lsel + 1, 0, last);
    } else if (is(k, "left", "h")) {
        delta = -1;
    } else if (is(k, "right", "l")) {
        delta = 1;
    } else if (is(k, "shift+left", "H")) {
        delta = -2;
    } else if (is(k, "shift+right", "L")) {
        delta = 2;
    } else if (is(k, "enter", "space")) {
        if (r.kind == .carve) {
            carveScrub(m, @intCast(r.index), 0);
        } else if (r.kind == .region) {
            m.carve_part = -1; // fall back to the free gap
            clampSwapToLayout(m);
        }
    } else if (eql(u8, k, "a")) {
        m.resetLayoutChoices();
    } else if (eql(u8, k, "tab")) {
        if (!partReady(m)) return;
        m.picks.put(model.pickKey(.partitions), layoutSummary(m));
        m.advance();
    }
    if (delta == 0) return;
    const sign = std.math.sign(delta);
    const big = delta != sign;
    if (r.kind == .size) {
        const spec = rowSpec(m, r.key);
        setRow(m, r.key, spec.value + sign * (if (big) spec.big else spec.step));
    } else if (r.kind == .carve) {
        carveScrub(m, @intCast(r.index), sign * @as(i64, if (big) carve_big_step_mib else carve_step_mib));
    }
}

/// Why the layout cannot be installed yet, "" when it can.
pub fn partBlockReason(m: *const Model) []const u8 {
    if (m.disk_g < model.min_disk_gib) {
        return i18n.tf("Disk is {d}G; " ++ ui.product_name ++ " needs at least {d}G. Press esc to pick another.", .{ m.disk_g, model.min_disk_gib });
    }
    if (eql(u8, strategy(m), "whole")) return "";
    if (!alongside(m)) return i18n.t("Choose a disk strategy first (press esc).");
    // The backend's alongside path is GPT-only.
    if (!m.gpt) return i18n.t("alongside needs a GPT disk; press esc and choose 'Erase whole disk'.");
    // The probe knows the exact blocker; show it verbatim.
    if (eql(u8, m.probe_verdict, "no-esp") or eql(u8, m.probe_verdict, "error")) return m.probe_message;
    const free = freeAlongside(m);
    const need = min_root + boot_gib;
    if (free >= need) return "";
    if (carveUI(m)) {
        if (hasCarveable(m)) {
            return i18n.t("Not enough free space; select a partition below and use ←/→ to set how much space the install gets.");
        }
        return i18n.t("No free space, and no partition here can be shrunk safely (see reasons below). Press esc to pick another disk or 'Erase whole disk'.");
    }
    return i18n.tf("Only {d}G free; alongside needs {d}G (a {d}G root plus a {d}G boot partition). Shrink an existing partition first, or press esc and choose 'Erase whole disk'.", .{ free, need, min_root, boot_gib });
}

pub fn partReady(m: *const Model) bool {
    return partBlockReason(m).len == 0;
}

/// Why the install cannot start from Review. Connectivity blocks only without an
/// offline package set.
pub fn reviewBlockReason(m: *const Model) []const u8 {
    if (views.biosBlocked(m)) return i18n.t("Booted in BIOS / legacy mode; the install is UEFI-only.");
    if (eql(u8, strategy(m), "custom")) {
        const r = custom.customBlockReason(m);
        if (r.len > 0) return r;
    }
    if (!m.net_online and !net.hasOfflineRepo()) {
        return i18n.t("No internet connection, and this image has no offline package set. Go back to the Network step to connect.");
    }
    return "";
}

pub fn layoutSummary(m: *const Model) []const u8 {
    if (m.kept.len == 0) return i18n.t("wiped · btrfs");
    return i18n.t("alongside · btrfs");
}

const Parts = struct {
    list: std.ArrayList(Part) = .empty,

    fn add(p: *Parts, parts: []const Part) void {
        p.list.appendSlice(ui.fa, parts) catch app.oom();
    }
};

fn rootPart(size: i64) Part {
    return .{ .dev = "root", .size = size, .fs = "btrfs", .mount = "/", .flags = "-", .status = "new" };
}

fn swapPart(size: i64) Part {
    return .{ .dev = "swap", .size = size, .fs = "swap", .mount = "[SWAP]", .flags = "swap", .status = "new" };
}

/// The planned disk: kept partitions, boot/ESP, root, swap.
pub fn layoutSegs(m: *const Model) []const Part {
    var segs: Parts = .{};
    segs.add(m.kept);
    var boot: Part = .{ .dev = "ESP", .size = m.esp_g, .fs = "vfat", .mount = "/boot/efi", .flags = "esp", .status = "new" };
    if (alongside(m)) {
        boot.size = boot_gib;
        if (eql(u8, espMode(m), "dedicated")) {
            boot.dev = ui.product_name ++ " ESP";
        } else {
            boot.dev = "boot";
            boot.flags = "xbootldr";
        }
    }
    segs.add(&.{ boot, rootPart(@max(availRoot(m) - m.swap_g, 0)) });
    if (m.swap_g > 0) segs.add(&.{swapPart(m.swap_g)});
    return segs.list.items;
}

/// What the install drops into a gap of gap_g GiB.
pub fn newSegs(m: *const Model, gap_g: i64) []const Part {
    const flags = if (eql(u8, espMode(m), "dedicated")) "esp" else "xbootldr";
    var segs: Parts = .{};
    segs.add(&.{
        .{ .dev = "boot", .size = boot_gib, .fs = "vfat", .mount = "/boot/efi", .flags = flags, .status = "new" },
        rootPart(@max(gap_g - boot_gib - m.swap_g, 0)),
    });
    if (m.swap_g > 0) segs.add(&.{swapPart(m.swap_g)});
    return segs.list.items;
}

/// The disk's current contents: one segment per partition, shaded by usage, then
/// the leftovers and the free region.
pub fn existingSegs(m: *const Model) []const Part {
    var segs: Parts = .{};
    for (m.resize_parts) |p| {
        const fat = eql(u8, p.fs, "vfat") or eql(u8, p.fs, "fat32");
        segs.add(&.{.{
            .dev = p.name(),
            .size = disks.gibRound(p.size_mib),
            .fs = p.fs,
            .used = disks.gibRound(p.used_mib),
            .flags = if (fat) "esp" else "-",
            .status = "keep",
        }});
    }
    for (m.reclaim) |r| segs.add(&.{.{ .dev = r.dev, .size = r.size, .status = "reclaim" }});
    if (m.free_g > 0) segs.add(&.{.{ .dev = "free", .size = m.free_g, .status = "free" }});
    return segs.list.items;
}

/// The content bar on a resize disk: the existing layout, turning into the
/// preview as the take changes.
pub fn mapSegs(m: *const Model) []const Part {
    const base = existingSegs(m);
    if (!carving(m)) return base;
    const take = carveTakeG(m);
    var out: Parts = .{};
    for (base, 0..) |s, i| {
        if (@as(i64, @intCast(i)) == m.carve_part) {
            var shrunk = s;
            shrunk.size = @max(s.size - take, 0);
            out.add(&.{shrunk});
            out.add(newSegs(m, take));
        } else {
            out.add(&.{s});
        }
    }
    return out.list.items;
}

/// The disk-bar segment of the selected row, for the marker.
pub fn selSeg(m: *const Model) i64 {
    const rows = layoutRows(m);
    if (m.lsel >= @as(i64, @intCast(rows.len))) return -1;
    const r = rows[@intCast(m.lsel)];
    const segs = layoutSegs(m);
    if (r.kind == .keep) return @intCast(r.index); // kept come first
    for (segs, 0..) |s, i| {
        const esp = eql(u8, r.key, "esp") and std.mem.indexOf(u8, s.flags, "esp") != null and eql(u8, s.status, "new");
        const swap = eql(u8, r.key, "swap") and eql(u8, s.fs, "swap");
        if (esp or swap) return @intCast(i);
    }
    return -1;
}
