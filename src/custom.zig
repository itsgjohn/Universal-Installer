// custom.zig: the "Custom partition" strategy: an action that hands the terminal
// to cfdisk, and two pickers that choose the EFI and root partitions from what
// is on the target disk.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const i18n = @import("i18n.zig");
const disks = @import("disks.zig");
const banner = @import("banner.zig");
const views = @import("views.zig");
const accounts = @import("accounts.zig");
const model = @import("model.zig");
const Model = model.Model;
const Part = disks.Part;

const eql = std.mem.eql;
const def = accounts.def;

/// Which part of the screen has the keyboard.
pub const Stage = enum { menu, pick_efi, pick_root };

// Rows of the menu.
pub const row_cfdisk = 0;
pub const row_efi = 1;
pub const row_format = 2;
pub const row_root = 3;
pub const row_count = 4;

pub const State = struct {
    disk: []const u8 = "", // the disk the selections belong to
    parts: []const Part = &.{}, // its partitions, as last scanned
    efi: []const u8 = "", // chosen device paths ("" = not chosen)
    root: []const u8 = "",
    format_efi: bool = false, // off so other bootloaders on the ESP survive
    cursor: i64 = 0,
    stage: Stage = .menu,
    err: []const u8 = "", // cfdisk failure
};

fn scan(disk: []const u8) []const Part {
    return disks.sysDiskLayout(disk).parts;
}

/// The command the cfdisk action runs.
pub fn cfdiskArgv(disk: []const u8) []const []const u8 {
    return app.arena.dupe([]const u8, &.{ "cfdisk", disk }) catch app.oom();
}

/// Tests replace it to supply a partition table.
pub var scan_disk: *const fn (disk: []const u8) []const Part = scan;

/// Runs on entering the step: selections survive a revisit but not a change of
/// target disk.
pub fn loadCustom(m: *Model) void {
    if (!eql(u8, m.custom.disk, m.disk_dev)) m.custom = .{ .disk = m.disk_dev };
    m.custom.stage = .menu;
    m.custom.err = "";
    rescanCustom(m);
}

fn unchanged(old: []const Part, new: []const Part, path: []const u8) bool {
    const a = findPart(old, path) orelse return false;
    const b = findPart(new, path) orelse return false;
    return a.bytes == b.bytes and eql(u8, a.ptype, b.ptype) and eql(u8, a.fs, b.fs);
}

/// Re-reads the partition table. A selection is kept only if that partition is
/// unchanged: after repartitioning the same path can name a different one, and
/// the root one gets erased.
pub fn rescanCustom(m: *Model) void {
    const old = m.custom;
    m.custom.parts = scan_disk(m.disk_dev);
    if (!unchanged(old.parts, m.custom.parts, old.efi)) {
        m.custom.efi = "";
        m.custom.format_efi = false;
    }
    if (!unchanged(old.parts, m.custom.parts, old.root)) m.custom.root = "";
}

pub fn findPart(parts: []const Part, path: []const u8) ?Part {
    if (path.len == 0) return null;
    for (parts) |p| if (eql(u8, p.path, path)) return p;
    return null;
}

fn isESP(p: Part) bool {
    return eql(u8, p.ptype, disks.esp_type_guid) or eql(u8, p.ptype, disks.esp_type_mbr);
}

/// Whether lsblk reports a FAT filesystem (an ESP's fs reads "fat32" whether or
/// not it is formatted, so this uses the probed one).
fn isFAT(p: Part) bool {
    return eql(u8, p.raw_fs, "vfat");
}

/// Why the selection cannot be installed to, "" when it can.
pub fn customBlockReason(m: *const Model) []const u8 {
    const c = m.custom;
    if (!eql(u8, c.disk, m.disk_dev)) return i18n.t("Choose the partitions for this disk.");
    if (c.parts.len == 0) return i18n.t("This disk has no partitions. Create them with cfdisk.");
    const efi = findPart(c.parts, c.efi) orelse return i18n.t("Choose the EFI partition.");
    if (!isESP(efi)) return i18n.tf("{s} is not an EFI System partition (set its type in cfdisk).", .{efi.path});
    if (!c.format_efi and !isFAT(efi)) return i18n.tf("{s} has no FAT filesystem; choose another or turn Format on.", .{efi.path});
    const root = findPart(c.parts, c.root) orelse return i18n.t("Choose the root partition.");
    if (eql(u8, root.path, efi.path)) return i18n.t("EFI and root cannot be the same partition.");
    if (isESP(root)) return i18n.tf("{s} is an EFI System partition; it cannot be the root.", .{root.path});
    if (root.bytes < @as(i64, model.min_root_gib) << 30) {
        return i18n.tf("Root needs at least {d} GiB.", .{model.min_root_gib});
    }
    return "";
}

/// The custom strategy's part of the backend environment.
pub fn customEnv(m: *const Model) []const []const u8 {
    return app.arena.dupe([]const u8, &.{
        app.join(&.{ "VOID_EFI_PART=", m.custom.efi }),
        if (m.custom.format_efi) "VOID_EFI_FORMAT=1" else "VOID_EFI_FORMAT=0",
        app.join(&.{ "VOID_ROOT_PART=", m.custom.root }),
    }) catch app.oom();
}

/// The one-line "what is this partition" used in the pickers.
fn partDescription(p: Part) []const u8 {
    const fs = if (p.raw_fs.len == 0) i18n.t("unformatted") else p.raw_fs;
    const out = ui.cat(&.{ ui.humanSize(p.bytes), " · ", fs });
    if (isESP(p)) return ui.cat(&.{ out, " · ESP" });
    // p.dev is the partition label, or a stand-in when it has none.
    if (eql(u8, p.dev, i18n.t("partition")) or std.ascii.eqlIgnoreCase(p.dev, p.raw_fs)) return out;
    return ui.cat(&.{ out, " · ", p.dev });
}

pub fn openCustomPicker(m: *Model, stage: Stage) void {
    if (m.custom.parts.len == 0) return;
    const chosen = if (stage == .pick_root) m.custom.root else m.custom.efi;
    const items = app.arena.alloc(model.Item, m.custom.parts.len) catch app.oom();
    var cursor: i64 = 0;
    for (m.custom.parts, items, 0..) |p, *item, i| {
        item.* = .{ .key = p.path, .label = p.path, .hint = app.keep(partDescription(p)) };
        if (eql(u8, p.path, chosen)) cursor = @intCast(i);
    }
    m.screens.custom.pick = model.Picker.init(items, true);
    m.screens.custom.pick.height = ui.clamp(@intCast(items.len), 3, views.listRows(m));
    m.screens.custom.pick.cursor = cursor;
    m.screens.custom.pick.fixScroll();
    m.custom.stage = stage;
}

pub fn customKey(m: *Model, k: []const u8) model.Cmd {
    const c = &m.custom;
    if (c.stage != .menu) {
        if (eql(u8, k, "esc") and !m.screens.custom.pick.searching) {
            c.stage = .menu;
            return .none;
        }
        if (m.screens.custom.pick.update(k)) |sel| {
            const path = m.screens.custom.pick.items[sel].key;
            if (c.stage == .pick_efi) {
                if (!eql(u8, path, c.efi)) c.format_efi = false;
                c.efi = path;
                c.cursor = row_format;
            } else {
                c.root = path;
            }
            c.stage = .menu;
        }
        return .none;
    }
    if (eql(u8, k, "up") or eql(u8, k, "k")) {
        c.cursor = ui.clamp(c.cursor - 1, 0, row_count - 1);
    } else if (eql(u8, k, "down") or eql(u8, k, "j")) {
        c.cursor = ui.clamp(c.cursor + 1, 0, row_count - 1);
    } else if (eql(u8, k, "enter") or eql(u8, k, "space")) {
        switch (c.cursor) {
            row_cfdisk => {
                c.err = "";
                return .{ .cfdisk = m.disk_dev };
            },
            row_efi => openCustomPicker(m, .pick_efi),
            row_format => c.format_efi = !c.format_efi,
            row_root => openCustomPicker(m, .pick_root),
            else => {},
        }
    } else if (eql(u8, k, "tab")) {
        if (customBlockReason(m).len > 0) return .none;
        const short = if (std.mem.startsWith(u8, c.root, "/dev/")) c.root["/dev/".len..] else c.root;
        m.picks.put(model.pickKey(.custom), short);
        m.advance();
    }
    return .none;
}

fn wrapped(color: ui.Rgb, inner: i64, s: []const u8) []const u8 {
    return ui.render(ui.sty().foreground(color).width(@intCast(inner)), s);
}

fn chosenCell(c: State, path: []const u8) []const u8 {
    const p = findPart(c.parts, path) orelse return ui.fg(ui.c_dim, i18n.t("not chosen"));
    return ui.cat(&.{ ui.bold(ui.c_text, p.path), "  ", ui.fg(ui.c_dim, partDescription(p)) });
}

pub fn customBody(m: *const Model, inner: i64) []const u8 {
    var b: ui.Buf = .{};
    const c = m.custom;
    const head = ui.cat(&.{ m.disk_dev, " · ", ui.humanSize(m.disk_bytes) });
    b.add(&.{ ui.fg(ui.c_sub, ui.truncW(head, inner)), "\n\n" });

    if (c.stage != .menu) {
        const title = if (c.stage == .pick_root)
            i18n.t("Root partition (will be erased, Btrfs):")
        else
            i18n.t("EFI partition (mounted at /boot/efi):");
        b.add(&.{ ui.fg(ui.c_text, ui.truncW(title, inner)), "\n", m.screens.custom.pick.view(inner, m.phase) });
        return b.str();
    }

    var format = ui.cat(&.{ ui.fg(ui.c_dim, ui.g.off), "  ", ui.fg(ui.c_dim, i18n.t("keep what is on it")) });
    if (c.format_efi) {
        format = ui.cat(&.{ ui.fg(ui.c_red, ui.g.on), "  ", ui.fg(ui.c_red, i18n.t("erases every bootloader on it")) });
    }
    const rows = [row_count][2][]const u8{
        .{ i18n.t("Partition with cfdisk"), ui.fg(ui.c_dim, i18n.t("its Write saves immediately")) },
        .{ i18n.t("EFI partition"), chosenCell(c, c.efi) },
        .{ i18n.t("Format EFI"), format },
        .{ i18n.t("Root partition"), chosenCell(c, c.root) },
    };
    var label_w: i64 = 0;
    for (rows) |r| label_w = @max(label_w, ui.dw(r[0]));
    for (rows, 0..) |r, i| {
        const on = @as(i64, @intCast(i)) == c.cursor;
        const prefix = if (on) ui.bold(banner.gradStep(m.phase, banner.small_w), ui.g.sel_cur) else "  ";
        const line = ui.cat(&.{ prefix, views.labelStyled(on, r[0], label_w), "  ", r[1] });
        b.add(&.{ ui.truncate(line, inner, "…"), "\n" });
    }
    b.add(&.{"\n"});
    if (c.err.len > 0) b.add(&.{ wrapped(ui.c_red, inner, ui.cat(&.{ "⚠ ", c.err })), "\n" });
    const reason = customBlockReason(m);
    if (reason.len > 0) {
        b.add(&.{wrapped(ui.c_yell, inner, ui.cat(&.{ "⚠ ", reason }))});
    } else {
        b.add(&.{ui.fg(ui.c_green, ui.cat(&.{ ui.g.ok_text, " ", i18n.t("ready, press tab to continue") }))});
    }
    return ui.trimRightNewlines(b.str());
}

pub fn customHints(m: *const Model) []const []const u8 {
    var out: ui.Lines = .{};
    if (m.custom.stage != .menu) {
        out.add(&.{
            views.keyHint("↑↓", i18n.t("move")),
            views.keyHint("enter", i18n.t("select")),
            views.keyHint("esc", i18n.t("cancel")),
        });
        return out.items();
    }
    const action = switch (m.custom.cursor) {
        row_cfdisk => i18n.t("run"),
        row_format => i18n.t("toggle"),
        else => i18n.t("choose"),
    };
    out.add(&.{
        views.keyHint("enter", action),
        views.keyHint("↑↓", i18n.t("move")),
        views.keyHint("tab", i18n.t("done")),
        views.keyHint("esc", i18n.t("back")),
        views.keyHint("q", i18n.t("quit")),
    });
    return out.items();
}

/// The custom strategy's summary on Review.
pub fn customReviewLines(m: *const Model, w: i64) []const []const u8 {
    var efi = i18n.t("kept, not formatted");
    var color = ui.c_text;
    if (m.custom.format_efi) {
        efi = i18n.t("FORMATTED (FAT32)");
        color = ui.c_red;
    }
    const cell = struct {
        fn f(k: []const u8, v: []const u8, width: i64) []const u8 {
            return ui.cat(&.{ ui.fg(ui.c_sub, k), ui.truncate(v, width - 11, "…") });
        }
    }.f;
    var out: ui.Lines = .{};
    out.add(&.{
        cell("efi        ", ui.fg(color, ui.cat(&.{ def(m.custom.efi, "-"), " · /boot/efi · ", efi })), w),
        cell("root       ", ui.fg(ui.c_red, ui.cat(&.{ def(m.custom.root, "-"), " · ", i18n.t("erased, new Btrfs") })), w),
    });
    return out.items();
}
