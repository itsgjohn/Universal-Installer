// Ports of alongside_test.go: the alongside probe, strategy gating, the resize
// keys and the Review copy for an install next to another system.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const disks = @import("disks.zig");
const layout = @import("layout.zig");
const model = @import("model.zig");
const partition_test = @import("partition_test.zig");
const resize_test = @import("resize_test.zig");
const h = @import("testing.zig");
const install = @import("install.zig");
const views = @import("views.zig");
const Model = h.Model;
const Part = h.Part;

// The additive probe lines parse into their own fields; a leftover carries its
// own size and label so the reclaim list is self-contained.
test "the alongside probe parses the new lines" {
    const e = h.Env.init();
    defer e.deinit();
    e.stubBackend(
        \\sectorsize 512
        \\esp_kind void
        \\existing_boot /EFI/BOOT/BOOTX64.EFI
        \\esp /dev/loop0p1
        \\esp_count 2
        \\esp_free_kib 6144
        \\leftover /dev/loop0p3 void 8192
        \\leftover /dev/loop0p4 voidboot 1024
        \\verdict ok
    );
    const r = disks.probeAlongside("/dev/loop0");
    try t.expectEqualStrings("void", r.esp_kind);
    try t.expectEqualStrings("/EFI/BOOT/BOOTX64.EFI", r.existing_boot);
    try t.expectEqual(2, r.leftovers.len);
    const l = r.leftovers[0];
    try t.expectEqual(8, l.size);
    try t.expectEqualStrings("void", l.fs);
    try t.expect(l.reclaim);
    try t.expectEqualStrings("reclaim", l.status);
    try t.expectEqual(1, r.leftovers[1].size);
    try t.expectEqualStrings("ok", r.verdict);
    try t.expectEqual(2, r.esp_count);
    try t.expectEqual(6144, r.esp_free_kib);
}

test "alongside ESP mode falls back to dedicated" {
    const e = h.Env.init();
    defer e.deinit();
    var m = partition_test.alongsideModel(100, 16);
    m.esp_free_kib = 6144;
    try t.expect(h.envHas(install.installEnv(&m), "VOID_ESP_MODE=dedicated"));
    m.esp_free_kib = 8192;
    try t.expect(h.envHas(install.installEnv(&m), "VOID_ESP_MODE=shared"));
}

// An older backend that never emits the new lines leaves those fields empty and
// still parses what it does send.
test "the alongside probe tolerates an old backend" {
    const e = h.Env.init();
    defer e.deinit();
    e.stubBackend("sectorsize 512\nesp /dev/loop0p1\nregion 2048 90000000 43900\nverdict ok");
    const r = disks.probeAlongside("/dev/loop0");
    try t.expectEqualStrings("", r.esp_kind);
    try t.expectEqualStrings("", r.existing_boot);
    try t.expectEqual(0, r.leftovers.len);
    try t.expectEqualStrings("ok", r.verdict);
    try t.expectEqual(2048, r.region_start);
}

// The strategy step names the option per disk kind and dims it, with the cause
// inline, when a hard blocker makes alongside impossible.
test "disk strategies gating" {
    const e = h.Env.init();
    defer e.deinit();
    const parts: []const Part = &.{ .{ .dev = "EFI System", .size = 1 }, .{ .dev = "void", .size = 931 } };

    const dl: disks.DiskLayout = .{ .parts = parts, .gpt = true, .esp_kind = "void", .probe_verdict = "ok" };
    const items = model.diskStrategiesFor(dl);
    try t.expectEqualStrings("alongside", items[0].key);
    try t.expectEqualStrings("Install alongside (keep existing OS)", items[0].label);
    try t.expectEqualStrings("shrink a partition · use free space", items[0].hint);
    try t.expectEqual(0, model.diskStrategyChoices(dl).disabled.len);

    const win = model.diskStrategiesFor(.{ .parts = parts, .windows = true, .gpt = true, .esp_kind = "windows", .probe_verdict = "ok" });
    try t.expectEqualStrings("Install alongside Windows", win[0].label);

    const noesp: disks.DiskLayout = .{ .parts = parts, .gpt = true, .probe_verdict = "no-esp" };
    const it = model.diskStrategiesFor(noesp)[0];
    try h.expectContains(it.hint, "unavailable");
    try h.expectContains(it.hint, "no EFI system partition");
    try t.expectEqual(1, model.diskStrategyChoices(noesp).disabled.len);

    const mbr = model.diskStrategiesFor(.{ .parts = parts, .probe_verdict = "ok" })[0];
    try h.expectContains(mbr.hint, "needs a GPT disk");
}

// A disabled strategy shows in the list but refuses to commit; the enabled
// sibling still commits.
test "a disabled strategy refuses to commit" {
    const e = h.Env.init();
    defer e.deinit();
    const items = model.diskStrategiesFor(.{ .parts = &.{.{ .dev = "x", .size = 1 }}, .gpt = true, .probe_verdict = "no-esp" });
    var p = model.Picker.init(items, true);
    p.disabled = &.{"alongside"};
    try t.expectEqual(null, p.update("enter"));
    try t.expectEqual(null, p.update("1"));
    _ = p.update("down"); // move to whole
    const sel = p.update("enter") orelse return error.TestUnexpectedResult;
    try t.expectEqualStrings("whole", items[sel].key);
}

// The resize row honours both step sizes: ←/→ nudges 1 GiB, shift+←/→ jumps
// 10 GiB, and the jump is reversible.
test "resize shift-key dispatch" {
    const e = h.Env.init();
    defer e.deinit();
    var m = resize_test.carveModel(0); // the NTFS target is pre-selected; row 0 is the resize row
    const base = m.carve_take_mib;
    layout.partKey(&m, "shift+right");
    try t.expectEqual(base + layout.carve_big_step_mib, m.carve_take_mib);
    layout.partKey(&m, "shift+left");
    try t.expectEqual(base, m.carve_take_mib);
    layout.partKey(&m, "right");
    try t.expectEqual(base + layout.carve_step_mib, m.carve_take_mib);
}

// The ±big hint appears exactly when the handler will fire.
test "the resize footer hint tracks the state" {
    const e = h.Env.init();
    defer e.deinit();
    const flow: []const model.Step = &.{.{ .key = "partitions", .title = "", .id = .partitions }};
    var active = resize_test.carveModel(0);
    active.flow = flow;
    active.idx = 0;
    active.w = 112;
    const f = views.footer(&active);
    try h.expectContains(f, "space to take");
    try h.expectContains(f, "±big");
    var idle = resize_test.carveModel(200); // a roomy gap: nothing pre-selected
    idle.flow = flow;
    idle.idx = 0;
    idle.w = 112;
    idle.lsel = 1; // the resize row
    try t.expect(!h.contains(views.footer(&idle), "±big"));
}

pub fn reviewModel() Model {
    var m = h.withPicks(&.{
        .{ "disk", "alongside" },         .{ "keyboard", "us" },     .{ "locale", "en_US.UTF-8" },
        .{ "timezone", "Europe/Madrid" }, .{ "profile", "amd" },     .{ "browser", "firefox" },
        .{ "login-shell", "fish" },       .{ "hostname", "void" },   .{ "username", "me" },
        .{ "password", "x" },             .{ "encryption", "none" },
    });
    m.disk_dev = "/dev/loop0";
    m.gpt = true;
    m.free_g = 200;
    m.esp_g = 1;
    m.esp_free_kib = 8192;
    m.swap_g = 8;
    m.kept = &.{ .{ .dev = "EFI System", .size = 1 }, .{ .dev = "void", .size = 931 } };
    m.net_online = true;
    return m;
}

// A void/linux shared-ESP alongside review: the shared-ESP boot line, the
// existing_boot=none caveat, and never the whole-disk ERASING line.
test "review copy for a void ESP" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewModel();
    m.esp_kind = "void";
    m.existing_boot = "none";
    const body = h.reviewScreen(&m);
    try h.expectContains(body, "alongside (keep existing OS)");
    try t.expect(!h.contains(body, "ERASING"));
    try h.expectContains(body, "shared existing ESP");
    try t.expect(!h.contains(body, "+ Void (exist"));
    // The card cuts this note at 72 columns, before "menu only".
    try h.expectContains(body, "existing system stays available through the firmware");
    try t.expect(!h.contains(body, "reclaim"));
}

// A linux ESP with a real chainload path shows the entry and drops the caveat.
test "review copy for a linux ESP with a boot entry" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewModel();
    m.esp_kind = "linux";
    m.existing_boot = "/EFI/systemd/systemd-bootx64.efi";
    const body = h.reviewScreen(&m);
    // The card cuts the line at 72 columns, inside "(existing)".
    try h.expectContains(body, "backed up first) + Linux (exist");
    try t.expect(!h.contains(body, "through the firmware"));
}

test "review copy for a dedicated ESP" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewModel();
    m.esp_kind = "windows";
    m.existing_boot = "/EFI/Microsoft/Boot/bootmgfw.efi";
    m.esp_free_kib = 6144;
    const body = h.reviewScreen(&m);
    try h.expectContains(body, "dedicated Void ESP");
    try h.expectContains(body, "existing Windows ESP is untouched");
    try t.expect(!h.contains(body, "backed up first"));
}

// The reclaim ack appears only with verified leftovers, in honest wording.
test "review reclaim wording" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewModel();
    m.esp_kind = "windows";
    m.existing_boot = "/EFI/Microsoft/Boot/bootmgfw.efi";
    m.reclaim = &.{.{ .dev = "previous Void", .size = 8 }};
    m.reclaim_g = 8;
    const body = h.reviewScreen(&m);
    try t.expect(!h.contains(body, "ERASING"));
    try h.expectContains(body, "reclaiming 1 leftover partition(s) (8G) from a failed prior install");
    try t.expect(!h.contains(body, "your other OS is untouched"));
}

// No whole-disk ERASING is reachable with strategy=alongside, even on a
// populated disk with leftovers; whole disk still shows it.
test "review shows no ERASING for alongside" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewModel();
    m.existing = &.{ .{ .dev = "p1" }, .{ .dev = "p2" } };
    m.reclaim = &.{.{ .dev = "previous Void", .size = 8 }};
    m.reclaim_g = 8;
    try t.expect(!h.contains(h.reviewScreen(&m), "ERASING"));
    m.picks.put("disk", "whole");
    try h.expectContains(h.reviewScreen(&m), "ERASING");
}

// A disk with more than one ESP shows the multi-ESP note naming the shared kind.
test "review copy for several ESPs" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewModel();
    m.esp_kind = "windows";
    m.existing_boot = "/EFI/Microsoft/Boot/bootmgfw.efi";
    m.esp_count = 2;
    const body = h.reviewScreen(&m);
    try h.expectContains(body, "2 EFI partitions found");
    try h.expectContains(body, "shares the windows ESP");
    m.esp_count = 1;
    try t.expect(!h.contains(h.reviewScreen(&m), "EFI partitions found"));
}
