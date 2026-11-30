// disks.zig: disk probes (lsblk, blkid, blockdev) and the backend's read-only
// probes. Strings and lists returned here live in the permanent arena, except
// ResizePart.name, which screens call every frame.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const i18n = @import("i18n.zig");
const Item = @import("picker.zig").Item;
const strings = @import("strings.zig");

const eql = std.mem.eql;
const endsWith = std.mem.endsWith;
const contains = strings.contains;
const fields = strings.fields;
const lines = strings.lines;
const lower = strings.lower;
const parseI64 = strings.parseI64;
const parseInt = strings.parseInt;
const trim = strings.trim;
const upper = strings.upper;

// ───────────────────────── disks ─────────────────────────

pub const Pair = struct { key: []const u8, value: []const u8 };

/// One `lsblk -P` line.
pub const Row = struct {
    pairs: []const Pair,

    pub fn get(r: Row, key: []const u8) []const u8 {
        var v: []const u8 = "";
        for (r.pairs) |p| if (eql(u8, p.key, key)) {
            v = p.value;
        };
        return v;
    }
};

fn parseRow(line: []const u8) Row {
    var pairs: std.ArrayList(Pair) = .empty;
    for (splitPairs(line)) |tok| {
        const i = std.mem.indexOfScalar(u8, tok, '=') orelse continue;
        const v = unescapeLsblk(std.mem.trim(u8, tok[i + 1 ..], "\""));
        app.append(Pair, &pairs, .{ .key = tok[0..i], .value = v });
    }
    return .{ .pairs = pairs.items };
}

/// Parses `lsblk -P` key="value" lines.
pub fn lsblkPairs(columns: []const u8) []const Row {
    const out = app.run(&.{ "lsblk", "-dpno", columns, "-P" }) orelse return &.{};
    var rows: std.ArrayList(Row) = .empty;
    var it = lines(out);
    while (it.next()) |l| {
        const line = trim(l);
        if (line.len > 0) app.append(Row, &rows, parseRow(line));
    }
    return rows.items;
}

/// Splits a `lsblk -P` line into KEY="value" tokens (values may hold spaces).
pub fn splitPairs(line: []const u8) []const []const u8 {
    var toks: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var quoted = false;
    for (line, 0..) |c, i| {
        if (c == '"') {
            quoted = !quoted;
        } else if (c == ' ' and !quoted) {
            if (i > start) app.append([]const u8, &toks, line[start..i]);
            start = i + 1;
        }
    }
    if (line.len > start) app.append([]const u8, &toks, line[start..]);
    return toks.items;
}

/// Decodes the \xNN escapes `lsblk -P` emits for spaces and other special bytes
/// in values (PARTLABEL="Windows\x20Data").
pub fn unescapeLsblk(s: []const u8) []const u8 {
    if (!contains(s, "\\x")) return app.keep(s);
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 3 < s.len and s[i + 1] == 'x') {
            const hi = std.fmt.charToDigit(s[i + 2], 16);
            const lo = std.fmt.charToDigit(s[i + 3], 16);
            if (hi) |h| {
                if (lo) |l| {
                    app.append(u8, &out, h * 16 + l);
                    i += 3;
                    continue;
                } else |_| {}
            } else |_| {}
        }
        app.append(u8, &out, s[i]);
    }
    return out.items;
}

/// The first word of s, so a multi-line reply collapses to one value.
fn firstField(s: []const u8) []const u8 {
    const f = fields(s);
    return if (f.len > 0) f[0] else "";
}

/// The whole disk backing the live boot medium, so sysDisks can hide it (never
/// offer to erase the stick we booted from). "" off the live medium.
pub fn liveDisk() []const u8 {
    if (!app.exists(app.paths.live_mount)) return "";
    var src = app.run(&.{ "findmnt", "-nro", "SOURCE", app.paths.live_mount }) orelse return "";
    src = firstField(src);
    if (src.len == 0) return "";
    if (app.run(&.{ "lsblk", "-no", "PKNAME", src })) |out| {
        const pk = firstField(out);
        if (pk.len > 0) return app.join(&.{ "/dev/", pk }); // PKNAME is a bare kernel name
    }
    // No partition parent: a layered boot medium (Ventoy maps the ISO through a
    // device-mapper node, some tools use a loop). Walk the inverse device tree
    // to the disk it is built on.
    if (app.run(&.{ "lsblk", "-snpo", "NAME,TYPE", src })) |tree| {
        const d = bottomDisk(tree);
        if (d.len > 0) return d;
    }
    return src; // no resolvable parent: treat the source as the whole disk
}

/// The deepest TYPE=disk device in `lsblk -s` output, "" when none is listed.
pub fn bottomDisk(tree: []const u8) []const u8 {
    var disk: []const u8 = "";
    var it = lines(tree);
    while (it.next()) |line| {
        const f = fields(line);
        if (f.len >= 2 and eql(u8, f[1], "disk")) disk = f[0];
    }
    return disk;
}

/// Whether a whole-disk device must be hidden from the picker: zero-size and
/// pseudo devices, optical drives, eMMC boot areas and the live medium.
pub fn excludeDisk(name: []const u8, size: []const u8, live: []const u8) bool {
    if (name.len == 0 or size.len == 0 or eql(u8, size, "0B")) return true;
    for ([_][]const u8{ "zram", "/dev/sr", "/dev/nbd", "loop" }) |frag| {
        if (contains(name, frag)) return true;
    }
    if (contains(name, "mmcblk") and
        (endsWith(u8, name, "boot0") or endsWith(u8, name, "boot1") or endsWith(u8, name, "rpmb"))) return true;
    return live.len > 0 and eql(u8, name, live);
}

/// Installable whole disks.
pub fn sysDisks() []const Item {
    const rows = lsblkPairs("NAME,SIZE,MODEL,TRAN,ROTA,TYPE");
    const live = liveDisk();
    var items: std.ArrayList(Item) = .empty;
    for (rows) |r| {
        const name = r.get("NAME");
        if (!eql(u8, r.get("TYPE"), "disk") or excludeDisk(name, r.get("SIZE"), live)) continue;
        const kind = if (eql(u8, r.get("ROTA"), "1")) "HDD" else "SSD";
        const tran = upper(r.get("TRAN"));
        const model = trim(r.get("MODEL"));
        // Lead with what is on the disk so it survives truncation.
        const sum = diskSummary(sysDiskLayout(name));
        const hint = trim(app.print("{s} · {s} · {s} · {s} {s}", .{ sum, ui.humanSize(sysDiskBytes(name)), model, tran, kind }));
        app.append(Item, &items, .{ .key = name, .label = name, .hint = hint });
    }
    return items.items;
}

/// Explains an empty disk list. Intel VMD (RST) hides NVMe drives from a kernel
/// without the vmd module, so there the fix is a firmware setting.
pub fn diskHint() []const u8 {
    if (hasVMD()) {
        return i18n.t("No disks found. This machine has Intel VMD (RST) enabled -- enable AHCI / disable VMD (Intel RST) in BIOS setup, then reboot the installer. Dual-boot note: Windows installed under RST will not boot after switching.");
    }
    return i18n.t("No disks found. Check that a drive is connected and detected in firmware, then reboot the installer.");
}

fn hasVMD() bool {
    const out = app.run(&.{ "sh", "-c", "lspci -nn" }) orelse return false;
    var it = lines(out);
    while (it.next()) |l| {
        if (contains(l, "Volume Management Device") and (contains(l, "8086") or contains(lower(l), "intel"))) return true;
    }
    return false;
}

/// A device's exact size in bytes, 0 when unknown.
pub fn sysDiskBytes(dev: []const u8) i64 {
    const out = app.run(&.{ "blockdev", "--getsize64", dev }) orelse return 0;
    return parseI64(trim(out));
}

/// A device's size in whole GiB (for the layout math).
pub fn sysDiskSize(dev: []const u8) i64 {
    return @divTrunc(sysDiskBytes(dev), 1024 * 1024 * 1024);
}

/// The partition types of an EFI System Partition on GPT and MBR disks.
pub const esp_type_guid = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b";
pub const esp_type_mbr = "0xef";

/// A partition, as probed or as planned.
pub const Part = struct {
    dev: []const u8 = "",
    size: i64 = 0, // GiB
    fs: []const u8 = "",
    mount: []const u8 = "",
    flags: []const u8 = "",
    status: []const u8 = "", // keep | new | free | reclaim
    reclaim: bool = false, // leftover of a failed install, freed by the backend
    used: i64 = 0, // GiB in use (content-map shading); 0 = no shading
    path: []const u8 = "", // device node, e.g. /dev/sda2 (custom partition)
    bytes: i64 = 0, // exact size (custom partition)
    ptype: []const u8 = "", // GPT type GUID or MBR type code
    raw_fs: []const u8 = "", // filesystem as probed ("" = unformatted)
};

/// A disk's partitions plus what the backend's read-only alongside probe says
/// about free space (the single source of truth for it).
pub const DiskLayout = struct {
    parts: []const Part = &.{},
    free_g: i64 = 0,
    region_start: i64 = 0, // chosen free region, first sector (0 when none)
    region_end: i64 = 0,
    probe_verdict: []const u8 = "", // ok|none|no-gpt|no-esp|create-esp|error
    probe_message: []const u8 = "", // cause of a non-ok verdict
    windows: bool = false,
    gpt: bool = false,
    bitlocker: bool = false,
    esp_kind: []const u8 = "", // windows|void|linux ("" when none)
    existing_boot: []const u8 = "", // the existing OS's EFI binary, or "none"
    leftovers: []const Part = &.{}, // failed-install debris the backend reclaims
    esp_count: i64 = 0,
    esp_free_kib: i64 = 0, // below 8192 selects a dedicated ESP
};

pub fn sysDiskLayout(disk: []const u8) DiskLayout {
    var dl: DiskLayout = .{};
    if (app.run(&.{ "blkid", "-o", "value", "-s", "PTTYPE", disk })) |pt| {
        dl.gpt = eql(u8, trim(pt), "gpt");
    }
    if (app.run(&.{ "lsblk", "-pnbo", "NAME,TYPE,SIZE,FSTYPE,PARTTYPE,PARTLABEL", "-P", disk })) |out| {
        const p = parseDiskParts(out);
        dl.parts = p.parts;
        dl.windows = p.windows;
        dl.bitlocker = p.bitlocker;
    }
    const pr = probeAlongside(disk);
    dl.free_g = pr.free_g;
    dl.region_start = pr.region_start;
    dl.region_end = pr.region_end;
    dl.probe_verdict = pr.verdict;
    dl.probe_message = pr.message;
    dl.esp_kind = pr.esp_kind;
    dl.existing_boot = pr.existing_boot;
    dl.leftovers = pr.leftovers;
    dl.esp_count = pr.esp_count;
    dl.esp_free_kib = pr.esp_free_kib;
    return dl;
}

pub const DiskParts = struct { parts: []const Part, windows: bool, bitlocker: bool };

/// Parses `lsblk -pnbo NAME,TYPE,SIZE,FSTYPE,PARTTYPE,PARTLABEL -P`. Every
/// `part` row is listed whatever its table type or filesystem, so an MBR disk or
/// an unformatted partition never reads as blank.
pub fn parseDiskParts(out: []const u8) DiskParts {
    var parts: std.ArrayList(Part) = .empty;
    var windows = false;
    var bitlocker = false;
    var it = lines(out);
    while (it.next()) |l| {
        const line = trim(l);
        if (line.len == 0) continue;
        const r = parseRow(line);
        if (!eql(u8, r.get("TYPE"), "part")) continue;
        const bytes = parseI64(r.get("SIZE"));
        const fs = lower(r.get("FSTYPE"));
        // Locked NTFS: booting Windows via our menu will demand the recovery key.
        if (eql(u8, fs, "bitlocker")) bitlocker = true;
        var p: Part = .{
            .size = @divTrunc(bytes + (1 << 29), 1 << 30), // nearest GiB
            .fs = fs,
            .mount = "-",
            .flags = "-",
            .status = "keep",
            .path = app.keep(r.get("NAME")),
            .bytes = bytes,
            .ptype = lower(r.get("PARTTYPE")),
            .raw_fs = fs,
        };
        if (std.ascii.eqlIgnoreCase(r.get("PARTTYPE"), esp_type_guid)) {
            p.dev = "EFI System";
            p.fs = "fat32";
            p.flags = "esp";
        } else if (eql(u8, fs, "ntfs")) {
            p.dev = winLabel(r.get("PARTLABEL"));
            p.mount = "Windows";
            windows = true;
        } else {
            p.dev = partLabel(r.get("PARTLABEL"), fs);
        }
        app.append(Part, &parts, p);
    }
    return .{ .parts = parts.items, .windows = windows, .bitlocker = bitlocker };
}

fn winLabel(label: []const u8) []const u8 {
    const l = trim(label);
    if (l.len > 0) return app.print("Windows ({s})", .{l});
    return "Windows (NTFS)";
}

fn partLabel(label: []const u8, fs: []const u8) []const u8 {
    const l = trim(label);
    if (l.len > 0) return app.keep(l);
    if (fs.len > 0) return upper(fs);
    return i18n.t("partition");
}

// ───────────────────────── backend probes ─────────────────────────

/// The backend's path in a source checkout.
pub const default_backend = "backend/void-install-backend";

/// VOID_BACKEND, else the checkout's backend (from the current directory), else
/// void-install-backend on PATH.
pub fn backendPath() []const u8 {
    const p = app.getenv("VOID_BACKEND");
    if (p.len > 0) return p;
    if (app.exists(default_backend)) return default_backend;
    return "void-install-backend";
}

/// The alongside probe's report.
pub const Probe = struct {
    free_g: i64 = 0,
    region_start: i64 = 0,
    region_end: i64 = 0,
    verdict: []const u8 = "",
    message: []const u8 = "",
    esp_kind: []const u8 = "",
    existing_boot: []const u8 = "",
    esp_count: i64 = 0,
    esp_free_kib: i64 = -1,
    leftovers: []const Part = &.{},
};

pub fn probeAlongside(disk: []const u8) Probe {
    const out = app.run(&.{ backendPath(), "probe", "alongside", disk }) orelse
        return .{ .verdict = "error", .message = i18n.t("could not run the disk probe (backend probe alongside).") };
    var r: Probe = .{};
    var best_mib: i64 = 0;
    var leftovers: std.ArrayList(Part) = .empty;
    var it = lines(out);
    while (it.next()) |l| {
        const line = trim(l);
        const f = fields(line);
        if (f.len == 0) continue;
        const key = f[0];
        const two = f.len >= 2;
        if (f.len == 4 and eql(u8, key, "region")) {
            const m = parseI64(f[3]);
            if (m > best_mib) {
                best_mib = m;
                r.region_start = parseI64(f[1]);
                r.region_end = parseI64(f[2]);
            }
        } else if (two and eql(u8, key, "esp_kind")) {
            r.esp_kind = f[1];
        } else if (two and eql(u8, key, "existing_boot")) {
            r.existing_boot = f[1];
        } else if (two and eql(u8, key, "esp_count")) {
            r.esp_count = parseI64(f[1]);
        } else if (two and eql(u8, key, "esp_free_kib")) {
            r.esp_free_kib = parseI64(f[1]);
        } else if (f.len == 4 and eql(u8, key, "leftover")) {
            // leftover <dev> <partlabel> <sizeMiB>: debris the backend frees.
            app.append(Part, &leftovers, .{
                .dev = i18n.t("failed install"),
                .fs = f[2],
                .size = gibRound(parseI64(f[3])),
                .reclaim = true,
                .status = "reclaim",
            });
        } else if (two and eql(u8, key, "verdict")) {
            r.verdict = f[1];
        } else if (eql(u8, key, "message")) {
            r.message = trim(line["message".len..]);
        }
    }
    r.free_g = @divTrunc(best_mib, 1024);
    r.leftovers = leftovers.items;
    return r;
}

/// A MiB count rounded to the nearest whole GiB (bar segments are integers).
pub fn gibRound(mib: i64) i64 {
    return @divTrunc(mib + 512, 1024);
}

/// One `part` line of the resize probe: a partition and whether it may be
/// shrunk.
pub const ResizePart = struct {
    dev: []const u8 = "", // handed back verbatim as VOID_RESIZE_PART
    index: i64 = 0,
    fs: []const u8 = "",
    label: []const u8 = "", // "" when the probe reported "-"
    size_mib: i64 = 0,
    used_mib: i64 = 0,
    min_mib: i64 = 0, // smallest the filesystem can shrink to
    shrinkable: bool = false,
    reason: []const u8 = "", // why not, when not shrinkable

    /// The short label: the partition's own, else "Windows" for plain NTFS, else
    /// the filesystem in caps.
    pub fn name(p: ResizePart) []const u8 {
        if (p.label.len > 0) return p.label;
        if (eql(u8, p.fs, "ntfs")) return "Windows";
        if (p.fs.len == 0) return i18n.t("partition");
        const caps = ui.fa.alloc(u8, p.fs.len) catch app.oom();
        return std.ascii.upperString(caps, p.fs);
    }
};

/// Parses the lines
///
///     part <dev> <index> <fstype> <label> <sizeMiB> <usedMiB> <minMiB> <yes|no> <reason...>
///
/// A malformed line is skipped, so a garbled probe fails closed to "nothing
/// shrinkable" instead of offering a bad resize.
pub fn parseResizeParts(out: []const u8) []const ResizePart {
    var parts: std.ArrayList(ResizePart) = .empty;
    var it = lines(out);
    while (it.next()) |line| {
        const f = fields(line);
        if (f.len < 9 or !eql(u8, f[0], "part")) continue;
        const idx = parseInt(i64, f[2]) orelse continue;
        const size = parseInt(i64, f[5]) orelse continue;
        const used = parseInt(i64, f[6]) orelse continue;
        const min = parseInt(i64, f[7]) orelse continue;
        app.append(ResizePart, &parts, .{
            .dev = f[1],
            .index = idx,
            .fs = lower(f[3]),
            .label = if (eql(u8, f[4], "-")) "" else f[4],
            .size_mib = size,
            .used_mib = used,
            .min_mib = min,
            .shrinkable = eql(u8, f[8], "yes"),
            .reason = std.mem.join(app.arena, " ", f[9..]) catch app.oom(),
        });
    }
    return parts.items;
}

/// A probe that will not run yields no candidates, so resizing is not offered.
pub fn probeResize(disk: []const u8) []const ResizePart {
    const out = app.run(&.{ backendPath(), "probe", "resize", disk }) orelse return &.{};
    return parseResizeParts(out);
}

pub fn diskSummary(dl: DiskLayout) []const u8 {
    if (dl.parts.len == 0) return i18n.t("empty");
    var head = diskPrimary(dl);
    const more = dl.parts.len - 1;
    if (more > 0) head = app.print("{s} + {d} more", .{ head, more });
    // A failed probe knows nothing about free space: say nothing rather than
    // calling the disk full.
    if (eql(u8, dl.probe_verdict, "error")) return head;
    const free = if (dl.free_g > 0)
        app.print("{d} GiB free", .{@as(u64, @intCast(dl.free_g))})
    else
        i18n.t("full");
    return app.join(&.{ head, " · ", free });
}

/// The headline occupant: Windows when present, a failed install when the probe
/// flagged its debris, otherwise the biggest partition's label.
fn diskPrimary(dl: DiskLayout) []const u8 {
    if (dl.windows) return "Windows";
    if (dl.leftovers.len > 0) return i18n.t("failed install");
    var big = dl.parts[0];
    for (dl.parts[1..]) |p| if (p.size > big.size) {
        big = p;
    };
    return big.dev;
}
