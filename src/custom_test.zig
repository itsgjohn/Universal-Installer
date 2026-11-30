// Ports of custom_test.go.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const disks = @import("disks.zig");
const lists = @import("lists.zig");
const model = @import("model.zig");
const custom = @import("custom.zig");
const snapshot = @import("snapshot.zig");
const update = @import("update.zig");
const views = @import("views.zig");
const h = @import("testing.zig");
const install = @import("install.zig");
const layout = @import("layout.zig");
const Model = h.Model;

const p1 = "/dev/nvme0n1p1";
const p2 = "/dev/nvme0n1p2";
const p3 = "/dev/nvme0n1p3";

/// A custom install on the snapshot disk: p1 a FAT ESP, p2 ext4, p3 blank.
pub fn customModel(efi: []const u8, root: []const u8) Model {
    var m = h.strategy("custom");
    m.disk_dev = "/dev/nvme0n1";
    m.net_online = true;
    m.custom = .{ .disk = "/dev/nvme0n1", .parts = snapshot.snapshotParts(), .efi = efi, .root = root };
    return m;
}

fn mutParts(m: *Model) []h.Part {
    const parts = app.arena.dupe(h.Part, m.custom.parts) catch app.oom();
    m.custom.parts = parts;
    return parts;
}

fn isESP(p: h.Part) bool {
    return std.mem.eql(u8, p.ptype, disks.esp_type_guid);
}

test "parsed partitions keep their device detail" {
    const e = h.Env.init();
    defer e.deinit();
    const parts = snapshot.snapshotParts();
    try t.expectEqual(3, parts.len);
    try t.expectEqualStrings(p1, parts[0].path);
    try t.expectEqualStrings("vfat", parts[0].raw_fs);
    try t.expect(isESP(parts[0]));
    try t.expectEqual(536870912, parts[0].bytes);
    try t.expectEqualStrings(p3, parts[2].path);
    try t.expectEqualStrings("", parts[2].raw_fs);
    try t.expect(!isESP(parts[2]));
}

test "custom block reason" {
    const e = h.Env.init();
    defer e.deinit();
    var blank_esp = customModel(p1, p3);
    mutParts(&blank_esp)[0].raw_fs = "";
    var formatted = blank_esp;
    formatted.custom.format_efi = true;
    var small = customModel(p1, p3);
    mutParts(&small)[2].bytes = 1 << 30;
    var esp_root = customModel(p1, p2);
    mutParts(&esp_root)[1].ptype = disks.esp_type_guid;
    var mbr = customModel(p1, p3);
    mutParts(&mbr)[0].ptype = disks.esp_type_mbr;
    var other_disk = customModel(p1, p3);
    other_disk.disk_dev = "/dev/sda";
    var empty = customModel("", "");
    empty.custom.parts = &.{};

    const cases = [_]struct { m: Model, want: []const u8 }{
        .{ .m = customModel(p1, p3), .want = "" },
        .{ .m = mbr, .want = "" },
        .{ .m = empty, .want = "no partitions" },
        .{ .m = customModel("", p3), .want = "Choose the EFI" },
        .{ .m = customModel(p1, ""), .want = "Choose the root" },
        .{ .m = customModel(p1, p1), .want = "same partition" },
        .{ .m = customModel(p2, p3), .want = "not an EFI System" },
        .{ .m = blank_esp, .want = "no FAT filesystem" },
        .{ .m = formatted, .want = "" },
        .{ .m = small, .want = "at least" },
        .{ .m = esp_root, .want = "cannot be the root" },
        .{ .m = other_disk, .want = "this disk" },
    };
    for (cases) |c| {
        const got = custom.customBlockReason(&c.m);
        if (c.want.len == 0) try t.expectEqualStrings("", got) else try h.expectContains(got, c.want);
    }
}

test "a non-vfat or non-ESP EFI partition is rejected" {
    const e = h.Env.init();
    defer e.deinit();
    var m = customModel(p1, p3);
    mutParts(&m)[0].raw_fs = "ext4";
    try h.expectContains(custom.customBlockReason(&m), "no FAT filesystem");
    m = customModel(p1, p3);
    mutParts(&m)[0].ptype = "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7";
    try h.expectContains(custom.customBlockReason(&m), "not an EFI System");
}

test "custom env" {
    const e = h.Env.init();
    defer e.deinit();
    var m = customModel(p1, p3);
    var env = install.installEnv(&m);
    for ([_][]const u8{ "VOID_STRATEGY=custom", "VOID_EFI_PART=" ++ p1, "VOID_EFI_FORMAT=0", "VOID_ROOT_PART=" ++ p3 }) |want| {
        try t.expect(h.envHas(env, want));
    }
    for (env) |line| {
        for ([_][]const u8{ "VOID_ESP_GIB=", "VOID_SWAP_GIB=", "VOID_WIPE_CONFIRMED=", "VOID_REGION_" }) |banned| {
            try t.expect(!std.mem.startsWith(u8, line, banned));
        }
    }
    m.custom.format_efi = true;
    m.screens.review.wipe_stage = 2;
    env = install.installEnv(&m);
    try t.expect(h.envHas(env, "VOID_EFI_FORMAT=1"));
    try t.expect(h.envHas(env, "VOID_WIPE_CONFIRMED=1"));
}

test "sized strategies carry no custom env" {
    const e = h.Env.init();
    defer e.deinit();
    var m = customModel(p1, p3);
    m.picks.put("disk", "whole");
    for (install.installEnv(&m)) |line| {
        try t.expect(!std.mem.startsWith(u8, line, "VOID_ROOT_PART="));
        try t.expect(!std.mem.startsWith(u8, line, "VOID_EFI_"));
    }
}

test "the custom step replaces the layout step" {
    const e = h.Env.init();
    defer e.deinit();
    var m = h.strategy("custom");
    m.flow = model.steps();
    const partitions = model.stepIndex(m.flow, .partitions).?;
    const own = model.stepIndex(m.flow, .custom).?;
    try t.expect(!m.stepActive(partitions) and m.stepActive(own));
    m.picks.put("disk", "whole");
    try t.expect(m.stepActive(partitions) and !m.stepActive(own));
}

test "three strategies on a populated disk" {
    const e = h.Env.init();
    defer e.deinit();
    const items = model.diskStrategiesFor(.{ .parts = snapshot.snapshotParts(), .gpt = true, .probe_verdict = "ok" });
    try t.expectEqual(3, items.len);
    try t.expectEqualStrings("alongside", items[0].key);
    try t.expectEqualStrings("whole", items[1].key);
    try t.expectEqualStrings("custom", items[2].key);
}

test "the cfdisk action targets the picked disk" {
    const e = h.Env.init();
    defer e.deinit();
    var m = customModel("", "");
    const cmd = custom.customKey(&m, "enter");
    try t.expectEqualStrings("/dev/nvme0n1", cmd.cfdisk);
    const argv = custom.cfdiskArgv("/x.img");
    try t.expectEqualStrings("cfdisk /x.img", try std.mem.join(app.arena, " ", argv));
}

test "offline repository handoff" {
    const e = h.Env.init();
    defer e.deinit();
    app.paths.offline_repo = e.dir;
    var m = customModel(p1, p3);
    try t.expect(h.envHas(install.installEnv(&m), "VOID_ONLINE=1")); // empty directory
    for ([_][]const u8{ "x86_64-repodata", "base-1_1.x86_64.xbps" }) |name| {
        try std.Io.Dir.cwd().writeFile(t.io, .{ .sub_path = app.join(&.{ e.dir, "/", name }), .data = "" });
    }
    const env = install.installEnv(&m);
    try t.expect(h.envHas(env, "VOID_ONLINE=0"));
    try t.expect(h.envHas(env, app.join(&.{ "VOID_OFFLINE_REPO=", e.dir })));
}

test "defaults reach the env" {
    const e = h.Env.init();
    defer e.deinit();
    const env = install.installEnv(&h.strategy("whole"));
    for ([_][]const u8{ "VOID_HOSTNAME=void", "VOID_KEYMAP=us", "VOID_LOCALE=en_US.UTF-8", "VOID_TIMEZONE=UTC" }) |want| {
        try t.expect(h.envHas(env, want));
    }
}

test "locale -a entries use the SUPPORTED spelling" {
    const e = h.Env.init();
    defer e.deinit();
    const got = lists.utf8Locales("C\nde_DE.utf8\nsr_RS.utf8@latin\nPOSIX");
    try t.expectEqual(2, got.len);
    try t.expectEqualStrings("de_DE.UTF-8", got[0]);
    try t.expectEqualStrings("sr_RS.UTF-8@latin", got[1]);
}

/// What the stubbed disk scan returns.
var scanned: []h.Part = &.{};

fn stubScan(_: []const u8) []const h.Part {
    return app.arena.dupe(h.Part, scanned) catch app.oom();
}

fn press(m: *Model, ks: []const []const u8) void {
    for (ks) |k| _ = update.onKey(m, k);
}

// Walk the screen with keys: pick both partitions and tab on.
test "custom pickers and tab" {
    const e = h.Env.init();
    defer e.deinit();
    scanned = app.arena.dupe(h.Part, snapshot.snapshotParts()) catch app.oom();
    custom.scan_disk = stubScan;
    var m: Model = .{ .state = .wizard, .flow = model.steps(), .disk_dev = "/dev/nvme0n1", .w = 112, .h = 42 };
    m.picks.put("disk", "custom");
    h.atStep(&m, "custom");
    m.loadStep();
    press(&m, &.{"tab"});
    try t.expectEqualStrings("custom", m.cur().key); // nothing chosen yet
    press(&m, &.{ "down", "enter", "enter" }); // EFI row, picker, p1
    try t.expectEqualStrings(p1, m.custom.efi);
    try t.expect(!m.custom.format_efi);
    press(&m, &.{ "down", "down", "enter", "3" }); // root row, picker, p3
    try t.expectEqualStrings(p3, m.custom.root);
    press(&m, &.{ "enter", "esc" }); // reopen, cancel: selection and step stay
    try t.expectEqualStrings(p3, m.custom.root);
    try t.expectEqualStrings("custom", m.cur().key);
    press(&m, &.{"tab"});
    try t.expectEqualStrings("hostname", m.cur().key);
}

// After cfdisk, a selection survives only if that partition is unchanged.
test "a rescan drops changed selections" {
    const e = h.Env.init();
    defer e.deinit();
    scanned = app.arena.dupe(h.Part, snapshot.snapshotParts()) catch app.oom();
    custom.scan_disk = stubScan;
    var m = customModel(p1, p3);
    m.custom.format_efi = true;
    scanned[2].bytes = @divTrunc(scanned[2].bytes, 2); // p3 was recreated
    _ = update.update(&m, .{ .cfdisk_done = null });
    try t.expectEqualStrings(p1, m.custom.efi);
    try t.expect(m.custom.format_efi);
    try t.expectEqualStrings("", m.custom.root);
    scanned = scanned[1..]; // p1 deleted
    _ = update.update(&m, .{ .cfdisk_done = "executable file not found" });
    try t.expectEqualStrings("", m.custom.efi);
    try t.expect(!m.custom.format_efi);
    try t.expect(m.custom.err.len > 0);
}

fn customReview(root: []const u8) Model {
    var m = customModel(p1, root);
    m.state = .wizard;
    m.flow = model.steps();
    m.screens.review.yes = true;
    m.w = 112;
    m.h = 42;
    h.atStep(&m, "review");
    return m;
}

test "custom review demands ERASE" {
    const e = h.Env.init();
    defer e.deinit();
    var m = customReview(p3);
    try t.expectEqual(update.Cmd.none, update.onKey(&m, "enter"));
    try t.expectEqual(1, m.screens.review.wipe_stage);
    try t.expectEqual(model.State.wizard, m.state);
    const body = h.reviewScreen(&m);
    for ([_][]const u8{ "custom partitions", p3, "kept, not formatted", "type ERASE" }) |want| {
        try h.expectContains(body, want);
    }
}

test "custom review refuses an invalid selection" {
    const e = h.Env.init();
    defer e.deinit();
    var m = customReview(p1);
    try t.expectEqual(update.Cmd.none, update.onKey(&m, "enter"));
    try t.expectEqual(0, m.screens.review.wipe_stage);
    try t.expectEqual(model.State.wizard, m.state);
}

test "custom screens fit small grids" {
    const e = h.Env.init();
    defer e.deinit();
    for (h.grid_sizes) |sz| {
        for ([_]custom.Stage{ .menu, .pick_efi, .pick_root }) |stage| {
            var m = customReview(p3);
            m.w = sz[0];
            m.h = sz[1];
            m.enter_pos = 1;
            h.atStep(&m, "custom");
            if (stage != .menu) custom.openCustomPicker(&m, stage);
            const box = views.frameBox(views.fittedFrame(&m));
            if (box.w > sz[0] or box.h > sz[1]) {
                std.debug.print("stage {t} at {d}x{d} rendered {d}x{d}\n", .{ stage, sz[0], sz[1], box.w, box.h });
                return error.TestUnexpectedResult;
            }
        }
        var m = customReview(p3);
        m.w = sz[0];
        m.h = sz[1];
        m.enter_pos = 1;
        const got = h.stripSgr(views.fittedFrame(&m));
        for ([_][]const u8{ p3, "Yes", "No" }) |want| try h.expectContains(got, want);
    }
}

test "BIOS blocks and Secure Boot only notes" {
    const e = h.Env.init();
    defer e.deinit();
    var m = customReview(p3);
    m.hw_secure_boot = true;
    try t.expectEqualStrings("", layout.reviewBlockReason(&m));
    try h.expectContains(h.reviewScreen(&m), "Secure Boot is enabled");
    m.hw_bios = true;
    try h.expectContains(layout.reviewBlockReason(&m), "UEFI-only");
    h.atStep(&m, "hardware");
    _ = update.onKey(&m, "enter");
    try t.expectEqualStrings("hardware", m.cur().key);
}
