const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const disks = @import("disks.zig");
const layout = @import("layout.zig");
const model = @import("model.zig");
const h = @import("testing.zig");
const install = @import("install.zig");
const Model = h.Model;
const ResizePart = disks.ResizePart;

const min_root = model.min_root_gib;
const boot = model.alongside_boot_gib;

test "parse resize probe lines" {
    const e = h.Env.init();
    defer e.deinit();
    const parts = disks.parseResizeParts(
        \\sectorsize 512
        \\esp /dev/nvme0n1p1
        \\part /dev/nvme0n1p1 1 vfat ESP 1024 42 -1 no boot partition (ESP): kept as is
        \\part /dev/nvme0n1p3 3 btrfs void 951000 420000 490000 yes single-device btrfs
        \\part /dev/sda3 3 BitLocker Basic_data 512000 -1 -1 no BitLocker: decrypt in Windows first
        \\part /dev/sda4 4 ntfs - 200000 90000 100000 yes clean NTFS
        \\verdict ok
    );
    try t.expectEqual(4, parts.len);
    const btr = parts[1];
    try t.expectEqualStrings("/dev/nvme0n1p3", btr.dev);
    try t.expectEqual(3, btr.index);
    try t.expectEqualStrings("btrfs", btr.fs);
    try t.expectEqualStrings("void", btr.label);
    try t.expectEqual(951000, btr.size_mib);
    try t.expectEqual(420000, btr.used_mib);
    try t.expectEqual(490000, btr.min_mib);
    try t.expect(btr.shrinkable);
    try t.expectEqualStrings("single-device btrfs", btr.reason);
    const locked = parts[2];
    try t.expect(!locked.shrinkable);
    try t.expectEqualStrings("BitLocker: decrypt in Windows first", locked.reason);
    try t.expectEqual(-1, locked.used_mib);
    try t.expectEqual(-1, locked.min_mib);
    try t.expectEqualStrings("", parts[3].label); // "-" means no label
}

test "parse resize probe skips junk" {
    const e = h.Env.init();
    defer e.deinit();
    const parts = disks.parseResizeParts(
        \\region 2048 100000 400
        \\part /dev/sda1 1 ntfs Data notanumber 10 10 yes x
        \\part /dev/sda2
        \\part /dev/sda3 3 ext4 root 100 10 5 yes ok
        \\garbage line
    );
    try t.expectEqual(1, parts.len);
    try t.expectEqualStrings("/dev/sda3", parts[0].dev);
}

test "probe resize through a stub backend" {
    const e = h.Env.init();
    defer e.deinit();
    e.stubBackend("sectorsize 512\npart /dev/sda3 3 ntfs Windows 512000 130000 210000 yes clean NTFS\nverdict ok");
    const parts = disks.probeResize("/dev/sda");
    try t.expectEqual(1, parts.len);
    try t.expect(parts[0].shrinkable);
    try t.expectEqualStrings("/dev/sda3", parts[0].dev);
}

test "resize bounds" {
    const e = h.Env.init();
    defer e.deinit();
    const m: Model = .{};
    const floor: i64 = (boot + min_root) * 1024;
    try t.expectEqual(floor, layout.carveFloorMiB(&m));
    const big: ResizePart = .{ .size_mib = 900 * 1024, .min_mib = 200 * 1024, .shrinkable = true };
    try t.expectEqual(700 * 1024, layout.carveCeilMiB(&m, big));
    try t.expectEqual(64 * 1024, layout.carveDefaultMiB(&m, big));
    const mid: ResizePart = .{ .size_mib = 200 * 1024, .min_mib = 100 * 1024, .shrinkable = true };
    try t.expectEqual(50 * 1024, layout.carveDefaultMiB(&m, mid));
    const tight: ResizePart = .{ .size_mib = 70 * 1024, .min_mib = 40 * 1024, .shrinkable = true };
    try t.expectEqual(floor, layout.carveDefaultMiB(&m, tight));
}

test "resizable partitions" {
    const e = h.Env.init();
    defer e.deinit();
    const m: Model = .{};
    try t.expect(layout.carveablePart(&m, .{ .size_mib = 100 * 1024, .min_mib = 40 * 1024, .shrinkable = true }));
    try t.expect(!layout.carveablePart(&m, .{ .size_mib = 100 * 1024, .min_mib = 40 * 1024, .shrinkable = false }));
    try t.expect(!layout.carveablePart(&m, .{ .size_mib = 30 * 1024, .min_mib = 20 * 1024, .shrinkable = true }));
}

/// An alongside disk driven by a resize probe: Windows NTFS can shrink, the ESP
/// cannot.
pub fn carveModel(free_g: i64) Model {
    var m = h.strategy("alongside");
    m.gpt = true;
    m.disk_g = 1024;
    m.esp_g = 1;
    m.swap_g = 16;
    m.free_g = free_g;
    m.carve_part = -1;
    m.resize_parts = &.{
        .{ .dev = "/dev/sda1", .index = 1, .fs = "vfat", .label = "ESP", .size_mib = 1024, .used_mib = 42, .min_mib = -1, .reason = "boot partition (ESP): kept as is" },
        .{ .dev = "/dev/sda2", .index = 2, .fs = "ntfs", .size_mib = 900 * 1024, .used_mib = 180 * 1024, .min_mib = 200 * 1024, .shrinkable = true, .reason = "clean NTFS" },
    };
    if (m.free_g < min_root + boot) layout.selectDefaultCarve(&m);
    layout.clampSwapToLayout(&m);
    return m;
}

test "a full disk pre-selects the resize" {
    const e = h.Env.init();
    defer e.deinit();
    const m = carveModel(0);
    try t.expect(layout.carving(&m));
    try t.expectEqual(1, m.carve_part);
    try t.expectEqual(64 * 1024, m.carve_take_mib);
}

test "scrubbing clamps the take" {
    const e = h.Env.init();
    defer e.deinit();
    var m = carveModel(0);
    for (0..1000) |_| layout.carveScrub(&m, 1, -layout.carve_big_step_mib);
    try t.expectEqual(layout.carveFloorMiB(&m), m.carve_take_mib);
    for (0..100000) |_| layout.carveScrub(&m, 1, layout.carve_big_step_mib);
    try t.expectEqual(layout.carveCeilMiB(&m, m.resize_parts[1]), m.carve_take_mib);
}

test "scrubbing a row selects it" {
    const e = h.Env.init();
    defer e.deinit();
    var m = carveModel(200); // roomy gap: nothing pre-selected
    try t.expect(!layout.carving(&m));
    layout.carveScrub(&m, 1, 0);
    try t.expect(layout.carving(&m));
    try t.expectEqual(1, m.carve_part);
    try t.expectEqual(layout.carveDefaultMiB(&m, m.resize_parts[1]), m.carve_take_mib);
}

test "resize env vars" {
    const e = h.Env.init();
    defer e.deinit();
    var m = carveModel(0);
    m.carve_take_mib = 120 * 1024;
    const env = install.installEnv(&m);
    try t.expect(h.envHas(env, "VOID_RESIZE_PART=/dev/sda2"));
    try t.expect(h.envHas(env, "VOID_RESIZE_TAKE_MIB=122880"));
    try t.expectEqual(null, h.envValue(env, "VOID_REGION_START"));
}

test "a free-region install exports no resize vars" {
    const e = h.Env.init();
    defer e.deinit();
    var m = carveModel(200);
    m.region_start = 2048;
    m.region_end = 90000000;
    const env = install.installEnv(&m);
    try t.expect(h.envHas(env, "VOID_REGION_START=2048"));
    try t.expect(h.envHas(env, "VOID_REGION_END=90000000"));
    try t.expectEqual(null, h.envValue(env, "VOID_RESIZE_PART"));
}

test "disk summary" {
    const e = h.Env.init();
    defer e.deinit();
    const cases = [_]struct { dl: disks.DiskLayout, want: []const u8 }{
        .{ .dl = .{}, .want = "empty" },
        .{ .dl = .{ .windows = true, .free_g = 190, .parts = &.{ .{}, .{}, .{}, .{} } }, .want = "Windows + 3 more · 190 GiB free" },
        .{ .dl = .{ .parts = &.{.{ .dev = "void", .size = 900 }} }, .want = "void · full" },
        .{ .dl = .{ .free_g = 10, .parts = &.{.{ .dev = "DATA", .size = 500 }} }, .want = "DATA · 10 GiB free" },
    };
    for (cases) |c| try t.expectEqualStrings(c.want, disks.diskSummary(c.dl));
}

test "existing segments" {
    const e = h.Env.init();
    defer e.deinit();
    const segs = layout.existingSegs(&carveModel(50));
    try t.expectEqual(3, segs.len); // ESP, NTFS, free
    try t.expectEqual(900, segs[1].size);
    try t.expectEqual(180, segs[1].used);
    try t.expectEqualStrings("free", segs[2].status);
    try t.expectEqual(50, segs[2].size);
}

fn root(segs: []const h.Part) h.Part {
    for (segs) |s| if (std.mem.eql(u8, s.mount, "/")) return s;
    unreachable;
}

test "the map previews a resize" {
    const e = h.Env.init();
    defer e.deinit();
    var m = carveModel(0);
    m.carve_take_mib = 120 * 1024;
    m.swap_g = 16;
    const segs = layout.mapSegs(&m);
    const first = root(segs);
    try t.expectEqual(120 - boot - 16, first.size);
    const win = segs[@intCast(m.carve_part)];
    try t.expectEqualStrings("ntfs", win.fs);
    try t.expectEqual(900 - 120, win.size);
    m.carve_take_mib = 200 * 1024;
    const more = layout.mapSegs(&m);
    try t.expect(root(more).size > first.size);
    try t.expect(more[@intCast(m.carve_part)].size < win.size);
}

test "an idle map is the existing layout" {
    const e = h.Env.init();
    defer e.deinit();
    const m = carveModel(50);
    try t.expect(!layout.carving(&m));
    try t.expectEqual(layout.existingSegs(&m).len, layout.mapSegs(&m).len);
}

fn rowsOf(m: Model, kind: layout.Row.Kind) usize {
    var n: usize = 0;
    for (layout.layoutRows(&m)) |r| n += @intFromBool(r.kind == kind);
    return n;
}

test "layout rows with the resize picker" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expectEqual(1, rowsOf(carveModel(200), .region));
    try t.expectEqual(1, rowsOf(carveModel(200), .carve));
    try t.expectEqual(0, rowsOf(carveModel(0), .region));
}

test "the resize block reason is honest" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expectEqualStrings("", layout.partBlockReason(&carveModel(0)));
    var m = h.strategy("alongside");
    m.gpt = true;
    m.disk_g = 1024;
    m.carve_part = -1;
    m.resize_parts = &.{.{ .dev = "/dev/sda1", .fs = "vfat", .label = "ESP", .size_mib = 1024, .min_mib = -1 }};
    try h.expectContains(layout.partBlockReason(&m), "no partition");
}

test "leftovers and a resize target coexist" {
    const e = h.Env.init();
    defer e.deinit();
    var m = h.strategy("alongside");
    m.gpt = true;
    m.disk_g = 1024;
    m.carve_part = -1;
    m.reclaim = &.{.{ .dev = "previous Void", .size = 8, .status = "reclaim" }};
    m.reclaim_g = 8;
    m.resize_parts = &.{.{ .dev = "/dev/sda3", .fs = "ntfs", .size_mib = 900 * 1024, .min_mib = 200 * 1024, .shrinkable = true }};
    try t.expect(layout.carveUI(&m));
    var reclaimed: usize = 0;
    for (layout.existingSegs(&m)) |s| reclaimed += @intFromBool(std.mem.eql(u8, s.status, "reclaim"));
    try t.expectEqual(1, reclaimed);
    try t.expectEqual(1, rowsOf(m, .reclaim));
}
