// Ports of partition_test.go.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const ui = @import("ui.zig");
const system = @import("system.zig");
const install = @import("install.zig");
const model = @import("model.zig");
const update = @import("update.zig");
const h = @import("testing.zig");
const Model = h.Model;
const Part = h.Part;

const min_root = model.min_root_gib;
const boot = model.alongside_boot_gib;

fn byMount(segs: []const Part, mount: []const u8) ?Part {
    for (segs) |s| if (std.mem.eql(u8, s.mount, mount)) return s;
    return null;
}

fn byFs(segs: []const Part, fs: []const u8) ?Part {
    for (segs) |s| if (std.mem.eql(u8, s.fs, fs)) return s;
    return null;
}

fn sized(disk_g: i64, esp_g: i64, swap_g: i64) Model {
    return .{ .disk_g = disk_g, .esp_g = esp_g, .swap_g = swap_g };
}

test "root carves out swap" {
    const e = h.Env.init();
    defer e.deinit();
    const m = sized(1000, 1, 16);
    try t.expectEqual(999, m.availRoot());
    try t.expectEqual(983, byMount(m.layoutSegs(), "/").?.size);
    try t.expectEqual(16, byFs(m.layoutSegs(), "swap").?.size);
    for (m.layoutSegs()) |s| try t.expect(!std.mem.eql(u8, s.status, "free"));
}

test "more swap means less root" {
    const e = h.Env.init();
    defer e.deinit();
    var m = sized(1000, 1, 16);
    const before = byMount(m.layoutSegs(), "/").?.size;
    m.swap_g = 32;
    const after = byMount(m.layoutSegs(), "/").?.size;
    try t.expect(after < before);
    try t.expectEqual(967, after);
}

test "no swap, no segment" {
    const e = h.Env.init();
    defer e.deinit();
    const m = sized(1000, 1, 0);
    try t.expectEqual(null, byFs(m.layoutSegs(), "swap"));
    try t.expectEqual(999, byMount(m.layoutSegs(), "/").?.size);
}

test "swap ceiling" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expectEqual(64, sized(1000, 1, 0).swapCeil());
    try t.expectEqual(39 - min_root, sized(40, 1, 0).swapCeil());
    try t.expectEqual(0, sized(8, 1, 0).swapCeil());
}

test "a bigger ESP clamps swap" {
    const e = h.Env.init();
    defer e.deinit();
    var m = sized(40, 1, 30);
    m.setRow("esp", 4);
    try t.expectEqual(16, m.swap_g);
}

/// A dual-boot layout on a 256 GiB disk with the given free region.
pub fn alongsideModel(free_g: i64, swap_g: i64) Model {
    var m = h.strategy("alongside");
    m.gpt = true;
    m.disk_g = 256;
    m.free_g = free_g;
    m.esp_g = 1;
    m.esp_free_kib = 8192;
    m.swap_g = swap_g;
    m.kept = &.{
        .{ .dev = "EFI (Windows)", .size = 1, .fs = "fat32", .mount = "-", .flags = "esp", .status = "keep" },
        .{ .dev = "Windows (NTFS)", .size = 120, .fs = "ntfs", .mount = "Windows", .flags = "-", .status = "keep" },
    };
    return m;
}

test "alongside root uses the free space" {
    const e = h.Env.init();
    defer e.deinit();
    const m = alongsideModel(100, 16);
    try t.expectEqual(98, m.availRoot());
    try t.expectEqual(82, byMount(m.layoutSegs(), "/").?.size);
    var new_boot = false;
    for (m.layoutSegs()) |s| {
        if (std.mem.eql(u8, s.status, "new") and (h.contains(s.flags, "esp") or h.contains(s.flags, "xbootldr"))) {
            new_boot = true;
            try t.expectEqual(boot, s.size);
        }
    }
    try t.expect(new_boot); // never reuse the Windows ESP
    try t.expectEqual(null, byMount(m.kept, "/boot"));
}

test "alongside readiness" {
    const e = h.Env.init();
    defer e.deinit();
    const need = min_root + boot;
    try t.expect(alongsideModel(need, 0).partReady());
    try t.expect(!alongsideModel(need - 1, 0).partReady());
    try t.expect(alongsideModel(200, 0).partReady());
}

test "alongside swap ceiling" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expectEqual(40 - boot - min_root, alongsideModel(40, 0).swapCeil());
}

test "alongside swap clamp matches the backend" {
    const e = h.Env.init();
    defer e.deinit();
    var tight = alongsideModel(25, 16);
    tight.clampSwapToLayout();
    try t.expectEqual(3, tight.swap_g);
    try t.expect(min_root + tight.swap_g <= tight.availRoot());
    try t.expect(tight.partReady());
    var roomy = alongsideModel(200, 16);
    roomy.clampSwapToLayout();
    try t.expectEqual(16, roomy.swap_g);
    for ([_]i64{ min_root + boot, min_root + boot + 1, 25, 40, 200 }) |free_g| {
        var m = alongsideModel(free_g, 16);
        m.clampSwapToLayout();
        try t.expect(min_root + m.swap_g <= m.availRoot());
    }
}

test "the alongside pick reaches the env" {
    const e = h.Env.init();
    defer e.deinit();
    const env = alongsideModel(100, 16).installEnv();
    try t.expect(h.envHas(env, "VOID_STRATEGY=alongside"));
    try t.expect(!h.envHas(env, "VOID_STRATEGY=whole"));
}

test "an empty strategy does not default to whole" {
    const e = h.Env.init();
    defer e.deinit();
    const m: Model = .{};
    // Present but empty, so the backend fails closed.
    try t.expectEqualStrings("", h.envValue(m.installEnv(), "VOID_STRATEGY").?);
}

test "the whole pick reaches the env" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expect(h.envHas(h.strategy("whole").installEnv(), "VOID_STRATEGY=whole"));
}

test "partReady needs a committed strategy" {
    const e = h.Env.init();
    defer e.deinit();
    var m: Model = .{ .disk_g = 256 };
    try t.expect(!m.partReady());
    m.picks.put("disk", "bogus");
    try t.expect(!m.partReady());
    m.picks.put("disk", "whole");
    try t.expect(m.partReady());
}

test "a blocked layout says why" {
    const e = h.Env.init();
    defer e.deinit();
    var m = alongsideModel(5, 0);
    try t.expect(m.partBlockReason().len > 0);
    m.free_g = 200;
    try t.expectEqualStrings("", m.partBlockReason());
    m = h.strategy("whole");
    m.disk_g = 256;
    try t.expectEqualStrings("", m.partBlockReason());
    try t.expect(m.partReady());
}

test "disk strategies match the disk" {
    const e = h.Env.init();
    defer e.deinit();
    const blank = model.diskStrategiesFor(.{});
    try t.expectEqual(2, blank.len);
    try t.expectEqualStrings("whole", blank[0].key);
    try t.expectEqualStrings("custom", blank[1].key);
    const words = system.lower(app.join(&.{ blank[0].label, blank[0].hint }));
    try t.expect(!h.contains(words, "windows") and !h.contains(words, "erase"));

    const populated = model.diskStrategiesFor(.{ .parts = &.{.{ .dev = "/dev/vda1" }} });
    try t.expectEqualStrings("alongside", populated[0].key);
    try t.expect(!h.contains(populated[0].label, "Windows"));

    const windows = model.diskStrategiesFor(.{ .parts = &.{.{ .dev = "/dev/vda1" }}, .windows = true });
    try t.expectEqualStrings("alongside", windows[0].key);
    try h.expectContains(windows[0].label, "Windows");
}

const one_part: []const Part = &.{.{ .dev = "/dev/vda1", .size = 1 }};

fn wiping(stage: u8) Model {
    var m = h.strategy("whole");
    m.existing = one_part;
    m.wipe_stage = stage;
    return m;
}

fn hasWipe(m: Model) bool {
    return h.envHas(m.installEnv(), "VOID_WIPE_CONFIRMED=1");
}

fn hasReclaim(m: Model) bool {
    return h.envHas(m.installEnv(), "VOID_RECLAIM_LEFTOVERS=1");
}

test "no wipe token before ERASE" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expect(!hasWipe(wiping(0)));
}

test "wipe token after ERASE" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expect(hasWipe(wiping(2)));
}

test "a blank disk gets no wipe token" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expect(!hasWipe(h.strategy("whole")));
}

test "a blank-disk retry arms the wipe" {
    const e = h.Env.init();
    defer e.deinit();
    var m = h.strategy("whole");
    m.retried = true;
    m.partitioned = true;
    try t.expect(hasWipe(m));
    m.partitioned = false;
    try t.expect(!hasWipe(m));
}

test "a first alongside run omits reclaim" {
    const e = h.Env.init();
    defer e.deinit();
    var m = h.strategy("alongside");
    m.wipe_stage = 2;
    try t.expect(!hasReclaim(m));
}

test "an alongside retry arms reclaim" {
    const e = h.Env.init();
    defer e.deinit();
    var m = h.strategy("alongside");
    m.wipe_stage = 2;
    m.retried = true;
    try t.expect(hasReclaim(m));
}

test "a whole-disk retry keeps only the wipe token" {
    const e = h.Env.init();
    defer e.deinit();
    var m = wiping(2);
    m.retried = true;
    try t.expect(hasWipe(m));
    try t.expect(!hasReclaim(m));
}

test "diskPopulated reflects the existing partitions" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expect(!(Model{}).diskPopulated());
    try t.expect((Model{ .existing = one_part }).diskPopulated());
}

test "the ERASE word is matched ignoring case only" {
    for ([_][]const u8{ "ERASE", "erase", "Erase" }) |ok| try t.expect(std.ascii.eqlIgnoreCase(ok, "ERASE"));
    for ([_][]const u8{ "", "ERAS", "ERASED", "DELETE" }) |bad| try t.expect(!std.ascii.eqlIgnoreCase(bad, "ERASE"));
}

fn hasEspRow(m: Model) bool {
    for (m.layoutRows()) |r| if (r.kind == .size and std.mem.eql(u8, r.key, "esp")) return true;
    return false;
}

test "alongside has no ESP row" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expect(!hasEspRow(alongsideModel(100, 16)));
    var whole = h.strategy("whole");
    whole.disk_g = 256;
    whole.esp_g = 1;
    try t.expect(hasEspRow(whole));
}

test "both strategies share the swap floor" {
    const e = h.Env.init();
    defer e.deinit();
    var w = h.strategy("whole");
    w.disk_g = 40;
    w.esp_g = boot;
    const along = alongsideModel(40, 0);
    try t.expectEqual(along.availRoot(), w.availRoot());
    try t.expectEqual(along.swapCeil(), w.swapCeil());
    try t.expectEqual(40 - boot - min_root, w.swapCeil());
}

test "without a bundled repository the env is online" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expect(h.envHas(h.strategy("whole").installEnv(), "VOID_ONLINE=1"));
}

test "the wipe token only at stage 2" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expect(!hasWipe(wiping(0)));
    try t.expect(!hasWipe(wiping(1)));
    try t.expect(hasWipe(wiping(2)));
}

test "excluded disks" {
    const live = "/dev/sda";
    const cases = [_]struct { dev: []const u8, size: []const u8, want: bool }{
        .{ .dev = "/dev/nvme0n1", .size = "512G", .want = false },
        .{ .dev = live, .size = "32G", .want = true },
        .{ .dev = "/dev/zram0", .size = "8G", .want = true },
        .{ .dev = "/dev/sr0", .size = "1024M", .want = true },
        .{ .dev = "/dev/loop0", .size = "2G", .want = true },
        .{ .dev = "/dev/nbd0", .size = "10G", .want = true },
        .{ .dev = "/dev/sdb", .size = "0B", .want = true },
        .{ .dev = "/dev/sdb", .size = "", .want = true },
        .{ .dev = "/dev/mmcblk0boot0", .size = "4M", .want = true },
        .{ .dev = "/dev/mmcblk0rpmb", .size = "4M", .want = true },
        .{ .dev = "/dev/mmcblk0", .size = "64G", .want = false },
    };
    for (cases) |c| try t.expectEqual(c.want, system.excludeDisk(c.dev, c.size, live));
    try t.expect(!system.excludeDisk("/dev/sda", "32G", ""));
}

test "the bottom disk of a layered medium" {
    const cases = [_]h.KV{
        .{ "/dev/sda1 part\n/dev/sda disk\n", "/dev/sda" },
        .{ "/dev/mapper/ventoy1 dm\n/dev/sda1 part\n/dev/sda disk\n", "/dev/sda" },
        .{ "/dev/loop0 loop\n", "" },
        .{ "", "" },
    };
    const e = h.Env.init();
    defer e.deinit();
    for (cases) |c| try t.expectEqualStrings(c[1], system.bottomDisk(c[0]));
}

test "editing input keeps spaces" {
    const e = h.Env.init();
    defer e.deinit();
    var m: Model = .{};
    var s: []const u8 = "";
    for ([_][]const u8{ "h", "space", "i" }) |k| m.editInput(k, &s);
    try t.expectEqualStrings("h i", s);
    m.editInput("space", &s);
    m.editInput("backspace", &s);
    try t.expectEqualStrings("h i", s);
    m.editInput("enter", &s);
    try t.expectEqualStrings("h i", s);
}

test "alongside needs GPT" {
    const e = h.Env.init();
    defer e.deinit();
    var m = h.strategy("alongside");
    m.disk_g = 256;
    m.free_g = 200;
    m.esp_g = 1;
    try h.expectContains(m.partBlockReason(), "GPT");
    try t.expect(!m.partReady());
    m.gpt = true;
    try t.expectEqualStrings("", m.partBlockReason());
}

const leftover: []const Part = &.{.{ .dev = "previous Void", .size = 30, .reclaim = true }};

test "the reclaim token only at stage 2 of alongside" {
    const e = h.Env.init();
    defer e.deinit();
    for ([_]u8{ 0, 1, 2 }) |stage| {
        var m = h.strategy("alongside");
        m.reclaim = leftover;
        m.reclaim_g = 30;
        m.wipe_stage = stage;
        try t.expectEqual(stage == 2, hasReclaim(m));
        try t.expect(!hasWipe(m));
    }
    var none = h.strategy("alongside");
    none.wipe_stage = 2;
    try t.expect(!hasReclaim(none));
    try t.expect(hasWipe(wiping(2)));
    try t.expect(!hasReclaim(wiping(2)));
}

test "reclaimed space counts as free" {
    const e = h.Env.init();
    defer e.deinit();
    var m = h.strategy("alongside");
    m.gpt = true;
    m.disk_g = 256;
    m.esp_g = 1;
    m.free_g = 4;
    m.reclaim = leftover;
    m.reclaim_g = 40;
    try t.expectEqual(44, m.freeAlongside());
    try t.expect(m.partReady());
    try t.expectEqual(42, m.availRoot());
    m.reclaim = &.{};
    m.reclaim_g = 0;
    try t.expect(!m.partReady());
}

test "when the ERASE ack is needed" {
    const e = h.Env.init();
    defer e.deinit();
    var whole = h.strategy("whole");
    try t.expect(!whole.needsEraseAck());
    whole.existing = one_part;
    try t.expect(whole.needsEraseAck());
    var along = h.strategy("alongside");
    try t.expect(!along.needsEraseAck());
    along.reclaim = leftover;
    try t.expect(along.needsEraseAck());
}

test "split nmcli terse lines" {
    const e = h.Env.init();
    defer e.deinit();
    const cases = [_]struct { line: []const u8, want: [3][]const u8 }{
        .{ .line = "HomeNet:72:WPA2", .want = .{ "HomeNet", "72", "WPA2" } },
        .{ .line = "Cafe\\: WiFi:60:WPA2", .want = .{ "Cafe: WiFi", "60", "WPA2" } },
        .{ .line = "Net\\\\Work:55:WPA2", .want = .{ "Net\\Work", "55", "WPA2" } },
        .{ .line = "Guest:40:", .want = .{ "Guest", "40", "" } },
        .{ .line = "Weird\\::10:WPA2", .want = .{ "Weird:", "10", "WPA2" } },
    };
    for (cases) |c| {
        const got = system.splitNMTerse(c.line);
        try t.expectEqual(3, got.len);
        for (c.want, got) |w, g| try t.expectEqualStrings(w, g);
    }
}

test "BitLocker warning on review" {
    const e = h.Env.init();
    defer e.deinit();
    var m = h.strategy("alongside");
    m.gpt = true;
    m.bitlocker = true;
    m.net_online = true;
    try h.expectContains(m.reviewBody(72), "BitLocker");
    try h.expectContains(m.reviewBody(72), "recovery key");
    m.bitlocker = false;
    try t.expect(!h.contains(m.reviewBody(72), "BitLocker"));
    var whole = h.strategy("whole");
    whole.bitlocker = true;
    whole.net_online = true;
    try t.expect(!h.contains(whole.reviewBody(72), "BitLocker"));
}

test "unescape lsblk values" {
    const e = h.Env.init();
    defer e.deinit();
    const cases = [_]h.KV{
        .{ "Windows\\x20Data", "Windows Data" }, .{ "plain", "plain" },             .{ "", "" },
        .{ "tab\\x09end", "tab\tend" },          .{ "trailing\\x", "trailing\\x" }, .{ "void", "void" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], system.unescapeLsblk(c[0]));
}

test "probe takes the largest region and the verdict" {
    const e = h.Env.init();
    defer e.deinit();
    e.stubBackend("sectorsize 512\nesp /dev/sda1\nregion 2048 1000000 400\nregion 4096 90000000 43900\nverdict ok");
    const r = system.probeAlongside("/dev/sda");
    try t.expectEqualStrings("ok", r.verdict);
    try t.expectEqual(4096, r.region_start);
    try t.expectEqual(90000000, r.region_end);
    try t.expectEqual(43900 / 1024, r.free_g);
}

test "the block reason shows the probe's cause" {
    const e = h.Env.init();
    defer e.deinit();
    e.stubBackend("sectorsize 512\nverdict no-esp\nmessage no Windows ESP found on /dev/sda");
    const r = system.probeAlongside("/dev/sda");
    try t.expectEqualStrings("no-esp", r.verdict);
    try h.expectContains(r.message, "no Windows ESP found");
    var m = h.strategy("alongside");
    m.gpt = true;
    m.disk_g = 256;
    m.free_g = 200;
    m.probe_verdict = r.verdict;
    m.probe_message = r.message;
    try t.expectEqualStrings(r.message, m.partBlockReason());
}

test "sanitize backend lines" {
    const e = h.Env.init();
    defer e.deinit();
    const cases = [_]h.KV{
        .{ "plain log line", "plain log line" },
        .{ "downloading 50%\rdownloading 100%", "downloading 100%" },
        .{ "\x1b[32m ok \x1b[0m", " ok " },
        .{ " foo (1/9)  30%\x1b[K\r foo (1/9) 100%\x1b[K", " foo (1/9) 100%" },
        .{ "\x1b[1;34mheading\x1b[0m done", "heading done" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], install.sanitizeLine(c[0]));
}

test "human sizes" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expectEqualStrings("465.7 GiB (500 GB)", ui.humanSize(500 * 1000 * 1000 * 1000));
    try t.expectEqualStrings("unknown size", ui.humanSize(0));
}

/// Parked on Review with whole + populated disk: where the ERASE gate fires.
fn reviewWipeModel() Model {
    var m = h.strategy("whole");
    m.flow = model.steps();
    m.existing = &.{ .{ .dev = "/dev/vda1" }, .{ .dev = "/dev/vda2" } };
    m.yes = true;
    m.net_online = true; // the gate is about ERASE, not connectivity
    h.atStep(&m, "review");
    return m;
}

// Enter on Yes for a populated whole-disk install opens the typed-ERASE prompt
// instead of starting the install.
test "the review wipe gate enters the confirm stage" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewWipeModel();
    try t.expectEqual(update.Cmd.none, update.onKey(&m, "enter"));
    try t.expectEqual(1, m.wipe_stage);
    try t.expectEqualStrings("", m.erase_input);
}

// While typing, every key extends the word; the Yes/No toggle and the
// jump-to-step digits stay quiet.
test "the review wipe gate accepts ERASE typing" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewWipeModel();
    m.wipe_stage = 1;
    for ([_][]const u8{ "E", "R", "A", "S", "E" }) |k| _ = update.onKey(&m, k);
    try t.expectEqualStrings("ERASE", m.erase_input);
    try t.expectEqual(1, m.wipe_stage);
    try t.expect(m.yes);
}

test "esc cancels the review wipe gate" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewWipeModel();
    m.wipe_stage = 1;
    m.erase_input = "ERA";
    _ = update.onKey(&m, "esc");
    try t.expectEqual(0, m.wipe_stage);
    try t.expectEqualStrings("", m.erase_input);
}

test "enter without ERASE does not launch" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewWipeModel();
    m.wipe_stage = 1;
    m.erase_input = "DELETE";
    try t.expectEqual(update.Cmd.none, update.onKey(&m, "enter"));
    try t.expectEqual(1, m.wipe_stage);
}

// Not in the Go suite: the exact word does launch, and the token reaches the
// environment.
test "enter with ERASE launches with the token" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewWipeModel();
    m.wipe_stage = 1;
    m.erase_input = "erase";
    try t.expectEqual(update.Cmd.start_install, update.onKey(&m, "enter"));
    try t.expectEqual(model.State.install, m.state);
    try t.expect(h.envHas(m.installEnv(), "VOID_WIPE_CONFIRMED=1"));
}

fn reviewReclaimModel() Model {
    var m = h.strategy("alongside");
    m.flow = model.steps();
    m.gpt = true;
    m.reclaim = &.{.{ .dev = "previous Void", .size = 30, .reclaim = true }};
    m.reclaim_g = 30;
    m.yes = true;
    m.net_online = true;
    h.atStep(&m, "review");
    return m;
}

// Alongside with leftover partitions needs the typed ERASE too, so the backend
// never frees a partition without an explicit ack.
test "the review reclaim gate enters the confirm stage" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewReclaimModel();
    try t.expectEqual(update.Cmd.none, update.onKey(&m, "enter"));
    try t.expectEqual(1, m.wipe_stage);
}

// Enter on the default No once quit and threw the session away; now it does
// nothing.
test "enter on No in review does nothing" {
    const e = h.Env.init();
    defer e.deinit();
    var m = reviewWipeModel();
    m.yes = false;
    const before = m.idx;
    try t.expectEqual(update.Cmd.none, update.onKey(&m, "enter"));
    try t.expect(m.state != .install);
    try t.expectEqual(0, m.wipe_stage);
    try t.expectEqual(before, m.idx);
}

// The chosen SSID comes from the picker's own items, never a fresh rescan
// indexed by the old cursor.
test "the SSID resolves from the picker items" {
    const e = h.Env.init();
    defer e.deinit();
    app.paths.offline_repo = app.join(&.{ e.dir, "/none" });
    var m: Model = .{ .flow = model.steps() };
    h.atStep(&m, "network");
    m.net_online = false;
    m.net_stage = 0;
    m.pick = model.Picker.init(&.{ .{ .key = "Alpha", .label = "Alpha" }, .{ .key = "Beta Net", .label = "Beta Net" } }, true);
    m.pick.cursor = 1;
    _ = update.onKey(&m, "enter");
    try t.expectEqualStrings("Beta Net", m.net_ssid);
    try t.expectEqual(1, m.net_stage);
}
