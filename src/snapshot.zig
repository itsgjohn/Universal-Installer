// snapshot.zig renders a fixed set of frames (`void-installer snapshot`), so
// every screen can be checked without a terminal, a disk or the live ISO.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const disks = @import("disks.zig");
const custom = @import("custom.zig");
const accounts = @import("accounts.zig");
const model = @import("model.zig");
const fonts = @import("fonts.zig");
const layout = @import("layout.zig");
const views = @import("views.zig");
const list = @import("screens/list.zig");
const Model = model.Model;
const Part = disks.Part;

const disk = "/dev/nvme0n1";
const width = 112;

/// A fixture disk: an ESP, an existing Linux root and a blank partition made for
/// the new system.
pub fn snapshotParts() []const Part {
    const linux = "0fc63daf-8483-4772-8e79-3d69d8477de4";
    return disks.parseDiskParts("NAME=\"/dev/nvme0n1p1\" TYPE=\"part\" SIZE=\"536870912\" FSTYPE=\"vfat\" PARTTYPE=\"" ++ disks.esp_type_guid ++ "\" PARTLABEL=\"\"\n" ++
        "NAME=\"/dev/nvme0n1p2\" TYPE=\"part\" SIZE=\"107374182400\" FSTYPE=\"ext4\" PARTTYPE=\"" ++ linux ++ "\" PARTLABEL=\"linux\"\n" ++
        "NAME=\"/dev/nvme0n1p3\" TYPE=\"part\" SIZE=\"214748364800\" FSTYPE=\"\" PARTTYPE=\"" ++ linux ++ "\" PARTLABEL=\"\"").parts;
}

/// A model on a fixed machine, so frames do not depend on this one.
pub fn mk(strategy: []const u8) Model {
    var m = Model.init();
    m.w = width;
    m.h = 42;
    m.enter_pos = 1;
    m.state = .wizard;
    m.picks = .{};
    m.picks.put(model.pickKey(.keyboard), model.default_keymap);
    m.picks.put(model.pickKey(.locale), model.default_locale);
    m.picks.put(model.pickKey(.timezone), model.default_timezone);
    m.picks.put(model.pickKey(.disk), strategy);
    m.picks.put(model.pickKey(.hostname), model.default_hostname);
    m.picks.put("username", "carlos");
    m.picks.put(model.pickKey(.encryption), "none");
    m.disk_dev = disk;
    m.disk_total = 476;
    m.disk_bytes = 512110190592;
    m.disk_hint = "";
    m.hw_ok = true;
    m.hw_bios = false;
    m.hw_secure_boot = false;
    m.net_online = true;
    m.hw_cpu = "AMD Ryzen 7 7840U";
    m.hw_gpu = "Radeon 780M";
    m.hw_mem = "32 GiB";
    m.hw_fw = "UEFI · bare metal";
    m.hw_disk = disk ++ " · 476.9G · Samsung SSD (SSD)";
    return m;
}

/// Moves to a step without re-running its machine probes.
fn at(m: *Model, id: model.StepId) void {
    m.idx = model.stepIndex(m.flow, id).?;
}

fn load(m: *Model, id: model.StepId) void {
    at(m, id);
    m.loadStep();
    m.enter_pos = 1;
}

fn show(out: *std.Io.Writer, title: []const u8, m: *const Model) !void {
    const frame = switch (m.state) {
        .welcome => views.welcomeFrame(m),
        .intro => views.viewIntro(m),
        .done, .failed, .install => views.frameWithFooter(m, views.viewCentered(m), ""),
        else => views.frameWizard(m),
    };
    try out.print("### {s} ###\n{s}\n{s}\n", .{ title, frame, ui.rep("─", width) });
}

fn customModel() Model {
    var c = mk("custom");
    at(&c, .custom);
    c.custom = .{ .disk = disk, .parts = snapshotParts() };
    return c;
}

fn readyModel() Model {
    var m = customModel();
    m.custom.efi = disk ++ "p1";
    m.custom.root = disk ++ "p3";
    m.custom.cursor = custom.row_root;
    return m;
}

/// Alongside, taking space from an existing partition.
fn carveModel() Model {
    var c = mk("alongside");
    at(&c, .partitions);
    c.disk_dev = disk;
    c.disk_total = 931;
    c.disk_g = 931;
    c.disk_bytes = 953869 * 1024 * 1024;
    c.gpt = true;
    c.esp_kind = "linux";
    c.existing_boot = "none";
    c.probe_verdict = "ok";
    c.esp_free_kib = 8192;
    c.kept = app.arena.dupe(Part, &.{
        .{ .dev = "EFI System", .size = 1, .fs = "fat32", .flags = "esp", .status = "keep" },
        .{ .dev = "linux", .size = 931, .fs = "btrfs", .status = "keep" },
    }) catch app.oom();
    c.resize_parts = app.arena.dupe(disks.ResizePart, &.{
        .{ .dev = disk ++ "p1", .index = 1, .fs = "vfat", .label = "BOOT", .size_mib = 1024, .used_mib = 60, .min_mib = -1, .reason = "boot partition (ESP): kept as is" },
        .{ .dev = disk ++ "p2", .index = 2, .fs = "btrfs", .label = "linux", .size_mib = 952832, .used_mib = 2048, .min_mib = 2048, .shrinkable = true },
    }) catch app.oom();
    c.esp_g = 1;
    c.swap_g = 16;
    c.carve_part = 1;
    c.carve_take_mib = 120 * 1024;
    layout.clampSwapToLayout(&c);
    return c;
}

/// Writes every frame to out. Frames accumulate in the frame arena.
pub fn run(out: *std.Io.Writer) !void {
    var m = mk("whole");
    m.state = .intro;
    m.intro_pos = 1;
    try show(out, "intro", &m);
    m.state = .welcome;
    try show(out, "welcome", &m);

    for ([_]model.StepId{ .keyboard, .locale, .timezone }) |id| {
        m = mk("whole");
        load(&m, id);
        try show(out, @tagName(id), &m);
    }

    // Multi-select: a main pick plus ticked extras, floated to the top.
    m = mk("whole");
    m.picks.putSel(model.pickKey(.keyboard), .{ .main = "de", .extras = &.{ "us", "fr" } });
    load(&m, .keyboard);
    m.screens.keyboard.pick.cursor = 3;
    try show(out, "keyboard: extra layouts ticked", &m);
    load(&m, .switch_key);
    try show(out, "keyboard: switch key", &m);

    m = mk("whole");
    m.picks.putSel(model.pickKey(.locale), .{ .main = "de_DE.UTF-8", .extras = &.{ "en_US.UTF-8", "fr_FR.UTF-8" } });
    load(&m, .locale);
    // This machine lists no locales; use a fixed few.
    list.For(.locale).loadItems(&m, &.{
        .{ .key = "en_GB.UTF-8", .label = "en_GB.UTF-8" }, .{ .key = "en_US.UTF-8", .label = "en_US.UTF-8" },
        .{ .key = "de_DE.UTF-8", .label = "de_DE.UTF-8" }, .{ .key = "es_ES.UTF-8", .label = "es_ES.UTF-8" },
        .{ .key = "fr_FR.UTF-8", .label = "fr_FR.UTF-8" }, .{ .key = "it_IT.UTF-8", .label = "it_IT.UTF-8" },
    }, &.{});
    try show(out, "locale: extra languages ticked", &m);

    // Fonts: the catalog's starting defaults, then a Japanese extra locale
    // (its CJK fonts start ticked), a new mono default and a refused key.
    m = mk("whole");
    load(&m, .fonts);
    try show(out, "fonts", &m);
    m = mk("whole");
    m.picks.putSel(model.pickKey(.locale), .{ .main = m.picks.get(model.pickKey(.locale)), .extras = &.{"ja_JP.UTF-8"} });
    load(&m, .fonts);
    m.screens.fonts.pick.moveTo("Fira Code");
    fonts.fontsKey(&m, "m");
    m.screens.fonts.pick.moveTo("Noto Sans CJK JP");
    fonts.fontsKey(&m, "r");
    try show(out, "fonts: Japanese kept, mono default changed", &m);

    m = mk("whole");
    at(&m, .network);
    try show(out, "network: connected", &m);
    m.net_online = false;
    m.screens.network.pick = model.Picker.init(model.ssids(), true);
    m.screens.network.pick.height = 5;
    try show(out, "network: offline (Wi-Fi)", &m);

    m = mk("whole");
    at(&m, .hardware);
    try show(out, "hardware: detected", &m);
    m.hw_secure_boot = true;
    try show(out, "hardware: Secure Boot note", &m);
    m.hw_bios = true;
    m.hw_fw = "BIOS · bare metal";
    try show(out, "hardware: BIOS blocked", &m);
    m = mk("whole");
    at(&m, .hardware);
    m.hw_ok = false;
    try show(out, "hardware: not detected (graceful fallback)", &m);

    m = mk("whole");
    at(&m, .diskpick);
    m.screens.diskpick.pick = model.Picker.init(&.{
        .{ .key = disk, .label = disk, .hint = "linux + 2 more · 476.9 GiB (512 GB) · Samsung SSD · NVME SSD" },
        .{ .key = "/dev/sda", .label = "/dev/sda", .hint = "empty · 931.5 GiB (1000 GB) · WDC · SATA HDD" },
    }, true);
    try show(out, "target disk", &m);

    const populated: disks.DiskLayout = .{ .parts = snapshotParts(), .gpt = true, .probe_verdict = "ok" };
    var broken = populated;
    broken.probe_verdict = "error";
    const strategies = [_]struct { title: []const u8, dl: disks.DiskLayout }{
        .{ .title = "where to install: three options", .dl = populated },
        .{ .title = "where to install: alongside unavailable", .dl = broken },
        .{ .title = "where to install: blank disk", .dl = .{ .gpt = true } },
    };
    for (strategies) |s| {
        m = mk("");
        at(&m, .disk);
        const choices = model.diskStrategyChoices(s.dl);
        list.For(.disk).loadItems(&m, choices.items, choices.disabled);
        try show(out, s.title, &m);
    }

    m = mk("whole");
    at(&m, .partitions);
    m.disk_g = m.disk_total;
    m.esp_g = 1;
    m.swap_g = 16;
    m.existing = snapshotParts();
    try show(out, "disk layout: whole disk", &m);

    // ── custom partition ──
    m = customModel();
    try show(out, "custom partition: nothing chosen", &m);
    m = customModel();
    custom.openCustomPicker(&m, .pick_efi);
    try show(out, "custom partition: EFI picker", &m);
    m = customModel();
    custom.openCustomPicker(&m, .pick_root);
    try show(out, "custom partition: root picker", &m);
    m = customModel();
    m.custom.efi = disk ++ "p2";
    m.custom.root = disk ++ "p3";
    m.custom.cursor = custom.row_efi;
    try show(out, "custom partition: non-ESP rejected", &m);
    m = readyModel();
    try show(out, "custom partition: ready", &m);
    m.custom.format_efi = true;
    m.custom.cursor = custom.row_format;
    try show(out, "custom partition: format EFI on", &m);

    m = readyModel();
    at(&m, .review);
    try show(out, "review: custom", &m);
    m.screens.review = .{ .yes = true, .wipe_stage = 1, .erase_input = "ERA" };
    try show(out, "review: custom, typing ERASE", &m);

    m = mk("whole");
    at(&m, .review);
    m.disk_g = m.disk_total;
    m.esp_g = 1;
    m.swap_g = 16;
    m.existing = snapshotParts();
    m.hw_secure_boot = true;
    try show(out, "review: whole disk, Secure Boot note", &m);

    m = mk("whole");
    at(&m, .review);
    m.disk_g = m.disk_total;
    m.esp_g = 1;
    m.swap_g = 16;
    m.picks.putSel(model.pickKey(.keyboard), .{ .main = "de", .extras = &.{"us"} });
    m.picks.put(model.pickKey(.switch_key), "grp:alt_shift_toggle");
    m.picks.putSel(model.pickKey(.locale), .{ .main = "de_DE.UTF-8", .extras = &.{ "en_US.UTF-8", "ja_JP.UTF-8" } });
    try show(out, "review: extra layouts, languages and fonts", &m);

    m = carveModel();
    try show(out, "alongside: layout carving 120 GiB", &m);
    m = carveModel();
    at(&m, .review);
    try show(out, "alongside: review (shared ESP, no erase)", &m);

    m = mk("whole");
    load(&m, .hostname);
    try show(out, "hostname", &m);

    m = mk("whole");
    load(&m, .administrator);
    m.accounts.admin_name = "carlos";
    m.accounts.admin_full_name = "Carlos Rivera";
    m.accounts.admin_field = 2;
    m.accounts.admin_password = "Hunter2!";
    try show(out, "administrator account", &m);

    m = mk("whole");
    load(&m, .root_account);
    try show(out, "root account (locked, recommended)", &m);

    m = mk("whole");
    m.accounts.people = &.{
        .{ .name = "alex", .role = accounts.role_admin },
        .{ .name = "jo", .role = accounts.role_standard },
    };
    load(&m, .other_people);
    try show(out, "other people", &m);

    m = mk("whole");
    load(&m, .encryption);
    try show(out, "disk encryption", &m);
    m.screens.encryption.stage = 1;
    m.screens.encryption.input = "secret";
    try show(out, "disk encryption: passphrase", &m);

    m = mk("whole");
    m.state = .install;
    m.install_at = 4;
    m.progress = 0.45;
    for (0..5) |i| m.install_log.appendSlice(app.arena, views.stepLog(&m, i)) catch app.oom();
    try show(out, "install", &m);

    m = mk("whole");
    m.state = .done;
    try show(out, "done: reboot / poweroff / shell", &m);

    m = mk("whole");
    m.state = .failed;
    m.fail_step = @import("install.zig").step_labels[4];
    m.log_path = "/var/log/void-install.log";
    try show(out, "failed", &m);
}
