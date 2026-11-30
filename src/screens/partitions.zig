// partitions.zig: the guided Disk layout step (whole disk or alongside). The
// logic is in ../layout.zig, the body in part_view.partBody.
const std = @import("std");
const ui = @import("../ui.zig");
const i18n = @import("../i18n.zig");
const model = @import("../model.zig");
const update = @import("../update.zig");
const views = @import("../views.zig");
const disks = @import("../disks.zig");
const layout = @import("../layout.zig");
const part_view = @import("../part_view.zig");
const Model = model.Model;
const Cmd = update.Cmd;

const eql = std.mem.eql;
const keyHint = views.keyHint;

pub const icon = "\u{f1c0}";
pub const body = part_view.partBody;

/// A custom install picks partitions instead.
pub fn active(m: *const Model) bool {
    return !eql(u8, m.picks.get(model.pickKey(.disk)), "custom");
}

pub fn load(m: *Model) void {
    m.disk_g = m.disk_total;
    m.resetLayoutChoices();
    m.lsel = 0;
    m.s_anim = 0;
    const dl = disks.sysDiskLayout(m.disk_dev);
    m.existing = dl.parts;
    m.gpt = dl.gpt;
    m.bitlocker = dl.bitlocker;
    m.resize_parts = &.{};
    m.carve_part = -1;
    m.carve_take_mib = 0;
    if (eql(u8, m.picks.get(model.pickKey(.disk)), "alongside")) {
        // Every real partition is kept; reclaim is the probe's verified
        // failed-install debris, whose space is freed.
        m.kept = dl.parts;
        m.free_g = dl.free_g;
        m.reclaim = dl.leftovers;
        m.reclaim_g = 0;
        for (dl.leftovers) |p| m.reclaim_g += p.size;
        m.region_start = dl.region_start;
        m.region_end = dl.region_end;
        m.probe_verdict = dl.probe_verdict;
        m.probe_message = dl.probe_message;
        m.esp_kind = dl.esp_kind;
        m.existing_boot = dl.existing_boot;
        m.esp_count = dl.esp_count;
        m.esp_free_kib = dl.esp_free_kib;
        // When nothing free covers the install, pre-select the largest
        // shrinkable partition so that path is obvious.
        m.resize_parts = disks.probeResize(m.disk_dev);
        if (m.free_g + m.reclaim_g < model.min_root_gib + model.alongside_boot_gib) layout.selectDefaultCarve(m);
    } else {
        m.kept = &.{};
        m.reclaim = &.{};
        m.reclaim_g = 0;
        m.free_g = 0;
        m.region_start = 0;
        m.region_end = 0;
        m.probe_verdict = "";
        m.probe_message = "";
        m.esp_kind = "";
        m.existing_boot = "";
        m.esp_free_kib = 0;
    }
    layout.clampSwapToLayout(m); // keep the default swap within the layout
}

pub fn key(m: *Model, k: []const u8) Cmd {
    layout.partKey(m, k);
    return .none;
}

pub fn hints(m: *const Model) []const []const u8 {
    const move = keyHint("↑↓", i18n.t("move"));
    const done = keyHint("tab", i18n.t("done"));
    const back = keyHint("esc", i18n.t("back"));
    var parts: ui.Lines = .{};
    const row = layout.layoutRows(m)[@intCast(m.lsel)];
    switch (row.kind) {
        .keep, .reclaim => parts.add(&.{ move, done, back }),
        .carve => {
            // The ±big hint only fires once this row is the resize target.
            parts.add(&.{keyHint("←/→", i18n.t("space to take"))});
            if (layout.carving(m) and @as(i64, @intCast(row.index)) == m.carve_part) parts.add(&.{keyHint("shift", i18n.t("±big"))});
            parts.add(&.{ move, done, back });
        },
        .region => parts.add(&.{ keyHint("enter", i18n.t("use")), move, done, back }),
        .size => parts.add(&.{ keyHint("←/→", i18n.t("adjust")), keyHint("shift", i18n.t("±big")), move, done, back }),
    }
    return parts.items();
}
