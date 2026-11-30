// system.zig: everything that asks the real machine something: live lists for
// the pickers (keymaps, locales, time zones, disks, Wi-Fi), hardware and disk
// probes, and the small live actions (apply a keymap, connect Wi-Fi). The
// handoff to the install backend is in install.zig.
//
// Strings and lists returned here live in the permanent arena, except
// ResizePart.name, which screens call every frame.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const i18n = @import("i18n.zig");
const Item = @import("picker.zig").Item;

const eql = std.mem.eql;
const startsWith = std.mem.startsWith;
const endsWith = std.mem.endsWith;
const contains = struct {
    fn f(s: []const u8, needle: []const u8) bool {
        return std.mem.indexOf(u8, s, needle) != null;
    }
}.f;

const whitespace = " \t\r\n\x0b\x0c";

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, whitespace);
}

/// The whitespace-separated words of s (Go: strings.Fields).
pub fn fields(s: []const u8) []const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, s, whitespace);
    while (it.next()) |f| app.append([]const u8, &list, f);
    return list.items;
}

fn lines(s: []const u8) std.mem.SplitIterator(u8, .scalar) {
    return std.mem.splitScalar(u8, s, '\n');
}

pub fn lower(s: []const u8) []const u8 {
    const out = app.arena.alloc(u8, s.len) catch app.oom();
    return std.ascii.lowerString(out, s);
}

pub fn upper(s: []const u8) []const u8 {
    const out = app.arena.alloc(u8, s.len) catch app.oom();
    return std.ascii.upperString(out, s);
}

/// A decimal integer, or null (no "_" separators, unlike std.fmt.parseInt).
fn parseInt(comptime T: type, s: []const u8) ?T {
    if (std.mem.indexOfScalar(u8, s, '_') != null) return null;
    return std.fmt.parseInt(T, s, 10) catch null;
}

pub fn parseI64(s: []const u8) i64 {
    return parseInt(i64, s) orelse 0;
}

// ───────────────────────── picker lists ─────────────────────────

/// Reorders items so the preferred keys lead (good defaults at the top of a
/// long system list), keeping everything else in its original order.
pub fn promote(items: []const Item, prefer: []const []const u8) []const Item {
    const lead = app.arena.alloc(?Item, prefer.len) catch app.oom();
    @memset(lead, null);
    var rest: std.ArrayList(Item) = .empty;
    next: for (items) |it| {
        for (prefer, 0..) |k, i| {
            if (eql(u8, k, it.key)) {
                lead[i] = it;
                continue :next;
            }
        }
        app.append(Item, &rest, it);
    }
    var out: std.ArrayList(Item) = .empty;
    for (lead) |l| if (l) |it| app.append(Item, &out, it);
    out.appendSlice(app.arena, rest.items) catch app.oom();
    return out.items;
}

fn lessString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// Sorts names in byte order and drops repeats, in place.
fn sortUnique(names: [][]const u8) []const []const u8 {
    std.mem.sort([]const u8, names, {}, lessString);
    var n: usize = 0;
    for (names) |name| {
        if (n > 0 and eql(u8, names[n - 1], name)) continue;
        names[n] = name;
        n += 1;
    }
    return names[0..n];
}

/// The files and symlinks below root, as paths relative to it. Empty when root
/// cannot be read. Symlinked directories are not followed.
fn filesUnder(root: []const u8) []const []const u8 {
    var dir = std.Io.Dir.cwd().openDir(app.io, root, .{ .iterate = true }) catch return &.{};
    defer dir.close(app.io);
    var walker = dir.walk(app.arena) catch app.oom();
    defer walker.deinit();
    var found: std.ArrayList([]const u8) = .empty;
    // An unreadable subdirectory ends the walk; what was found is still offered.
    while (walker.next(app.io) catch null) |entry| {
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        app.append([]const u8, &found, app.keep(entry.path));
    }
    return found.items;
}

/// The names `loadkeys` accepts: every *.map.gz below root, without the
/// directory or the suffix. include/ holds fragments, not whole keymaps.
fn keymapFiles(root: []const u8) []const []const u8 {
    const suffix = ".map.gz";
    var names: std.ArrayList([]const u8) = .empty;
    for (filesUnder(root)) |path| {
        if (startsWith(u8, path, "include/") or contains(path, "/include/")) continue;
        const base = std.fs.path.basename(path);
        if (base.len <= suffix.len or !endsWith(u8, base, suffix)) continue;
        app.append([]const u8, &names, base[0 .. base.len - suffix.len]);
    }
    return sortUnique(names.items);
}

/// Console keymaps from the kbd files, or from localectl when there are none.
pub fn sysKeymaps() []const Item {
    var names = keymapFiles(app.paths.keymaps);
    if (names.len == 0) {
        const out = app.run(&.{ "localectl", "list-keymaps" }) orelse return &.{};
        names = listWords(out);
    }
    const labels = [_][2][]const u8{
        .{ "us", "US (QWERTY)" }, .{ "uk", "United Kingdom" },  .{ "gb", "United Kingdom" },
        .{ "de", "German" },      .{ "fr", "French (AZERTY)" }, .{ "es", "Spanish" },
        .{ "it", "Italian" },     .{ "dvorak", "Dvorak" },      .{ "colemak", "Colemak" },
    };
    var items: std.ArrayList(Item) = .empty;
    for (names) |c| {
        var label = c;
        for (labels) |kv| if (eql(u8, kv[0], c)) {
            label = i18n.t(kv[1]);
        };
        app.append(Item, &items, .{ .key = c, .label = label });
    }
    return promote(items.items, &.{ "us", "uk", "gb", "de", "fr", "es", "it", "dvorak", "colemak" });
}

/// The UTF-8 locales of a list of "name charset" lines: glibc's SUPPORTED, or
/// libc-locales, where disabled entries start with "#". Anything that is not
/// exactly two words (the prose comments) is skipped.
fn localeLines(data: []const u8) []const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    var it = lines(data);
    while (it.next()) |l| {
        const f = fields(std.mem.trimStart(u8, trim(l), "#"));
        if (f.len != 2 or !eql(u8, f[1], "UTF-8")) continue;
        app.append([]const u8, &found, f[0]);
    }
    return found.items;
}

/// The supported UTF-8 locales (the ones that can be generated).
pub fn sysLocales() []const Item {
    var list: []const []const u8 = &.{};
    for ([_][]const u8{ app.paths.locales_supported, app.paths.libc_locales }) |path| {
        if (list.len > 0) break;
        if (app.readFile(path)) |data| list = localeLines(data);
    }
    if (list.len == 0) {
        if (app.run(&.{ "locale", "-a" })) |out| list = utf8Locales(out);
    }
    var items: std.ArrayList(Item) = .empty;
    for (list) |c| {
        if (c.len == 0) continue;
        app.append(Item, &items, .{ .key = c, .label = c });
    }
    return promote(items.items, &.{ "en_US.UTF-8", "en_GB.UTF-8", "de_DE.UTF-8", "fr_FR.UTF-8", "es_ES.UTF-8" });
}

/// The UTF-8 entries of `locale -a`, which prints glibc's normalized
/// "de_DE.utf8" and "sr_RS.utf8@latin"; SUPPORTED and the promoted defaults
/// spell them "de_DE.UTF-8" and "sr_RS.UTF-8@latin".
pub fn utf8Locales(out: []const u8) []const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    var it = lines(out);
    while (it.next()) |l| {
        const entry = trim(l);
        const at = std.mem.indexOfScalar(u8, entry, '@');
        const name = if (at) |i| entry[0..i] else entry;
        const modifier = if (at) |i| entry[i + 1 ..] else "";
        if (!endsWith(u8, name, ".utf8")) continue;
        const base = name[0 .. name.len - ".utf8".len];
        const sep = if (modifier.len > 0) "@" else "";
        app.append([]const u8, &found, app.join(&.{ base, ".UTF-8", sep, modifier }));
    }
    return found.items;
}

pub fn localeTerritory(locale: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, locale, ".@") orelse locale.len;
    const v = locale[0..end];
    const i = std.mem.indexOfScalar(u8, v, '_') orelse return "";
    return upper(v[i + 1 ..]);
}

/// Floats the keyboard's own country to the top: "be" is the Belgian layout and
/// the Belarusian language, and be_BY sorted ahead of fr_BE, which handed
/// Belgians a Cyrillic locale.
pub fn promoteKbLocales(items: []const Item, keymap: []const u8) []const Item {
    const terr = upper(xkbFromKeymap(keymap).layout);
    // us is already the promoted default; nothing to disambiguate.
    if (terr.len == 0 or eql(u8, terr, "US")) return items;
    var prefer: std.ArrayList([]const u8) = .empty;
    for (items) |it| {
        if (eql(u8, localeTerritory(it.key), terr)) app.append([]const u8, &prefer, it.key);
    }
    return promote(items, prefer.items);
}

// ───────────────────────── time zones ─────────────────────────

pub const Timezone = union(enum) { ok: []const u8, err: []const u8 };

/// The hour of a "UTC-3" / "GMT+5" offset, or null if value is not one.
fn parseOffset(value: []const u8) ?struct { minus: bool, hour: u8 } {
    if (value.len < 5 or value.len > 6) return null;
    if (!startsWith(u8, value, "UTC") and !startsWith(u8, value, "GMT")) return null;
    if (value[3] != '+' and value[3] != '-') return null;
    for (value[4..]) |c| if (!std.ascii.isDigit(c)) return null;
    const hour = std.fmt.parseInt(u8, value[4..], 10) catch return null;
    return .{ .minus = value[3] == '-', .hour = hour };
}

/// Whether the system's zone database has this zone.
fn zoneExists(name: []const u8) bool {
    if (eql(u8, name, "UTC")) return true;
    return isTzif(app.join(&.{ app.paths.zoneinfo, "/", name }));
}

fn isTzif(path: []const u8) bool {
    var magic: [4]u8 = undefined;
    const data = std.Io.Dir.cwd().readFile(app.io, path, &magic) catch return false;
    return eql(u8, data, "TZif");
}

pub fn normalizeTimezone(raw: []const u8) Timezone {
    var value = trim(raw);
    if (eql(u8, value, "auto")) return .{ .ok = value };
    if (parseOffset(value)) |off| {
        if (off.hour == 0) {
            value = "UTC";
        } else if (off.minus) {
            value = app.print("Etc/GMT+{d}", .{off.hour});
        } else {
            value = app.print("Etc/GMT-{d}", .{off.hour});
        }
    }
    if (value.len == 0 or value[0] == '/' or contains(value, "..")) {
        return .{ .err = app.print("unknown timezone \"{s}\"", .{value}) };
    }
    if (!zoneExists(value)) {
        return .{ .err = app.print("unknown timezone \"{s}\"; choose a Region/City or a whole-hour offset such as UTC-3", .{value}) };
    }
    return .{ .ok = value };
}

pub fn timezoneOffsetAliases(zones: []const Item) []const Item {
    var aliases: std.ArrayList(Item) = .empty;
    var offset: i32 = -12;
    while (offset <= 14) : (offset += 1) {
        if (offset == 0) continue;
        const sign = if (offset > 0) "+" else "-";
        const zone_sign = if (offset > 0) "-" else "+";
        const hour: u32 = @abs(offset);
        const zone = app.print("Etc/GMT{s}{d}", .{ zone_sign, hour });
        for (zones) |z| {
            if (!eql(u8, z.key, zone)) continue;
            app.append(Item, &aliases, .{
                .key = zone,
                .label = app.print("UTC{s}{d}", .{ sign, hour }),
                .hint = app.print("{s} · Etc/GMT signs are reversed", .{zone}),
            });
            break;
        }
    }
    return aliases.items;
}

/// The zones of a zone database: every TZif file below root. posix/ and right/
/// are second copies of the whole tree; posixrules, localtime and Factory are
/// not places anyone lives.
fn zoneFiles(root: []const u8) []const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    next: for (filesUnder(root)) |path| {
        if (startsWith(u8, path, "posix/") or startsWith(u8, path, "right/")) continue;
        for ([_][]const u8{ "posixrules", "localtime", "Factory" }) |skip| {
            if (eql(u8, path, skip)) continue :next;
        }
        // zone.tab and friends sit in the same tree; only the magic tells.
        if (isTzif(app.join(&.{ root, "/", path }))) app.append([]const u8, &names, path);
    }
    return sortUnique(names.items);
}

/// Time zones, with the auto-detect entry first. Read from the zone database,
/// or from timedatectl when there is none.
pub fn sysTimezones() []const Item {
    var names = zoneFiles(app.paths.zoneinfo);
    if (names.len == 0) {
        const out = app.run(&.{ "timedatectl", "list-timezones" }) orelse return &.{};
        names = listWords(out);
    }
    var items: std.ArrayList(Item) = .empty;
    app.append(Item, &items, .{ .key = "auto", .label = i18n.t("Detect automatically"), .hint = i18n.t("via IP, also sets the clock") });
    for (names) |c| app.append(Item, &items, .{ .key = c, .label = c });
    const aliases = timezoneOffsetAliases(items.items[1..]);
    items.appendSlice(app.arena, aliases) catch app.oom();
    return promote(items.items, &.{ "UTC", "auto" });
}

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
fn lsblkPairs(columns: []const u8) []const Row {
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
fn liveDisk() []const u8 {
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

// ───────────────────────── Wi-Fi list ─────────────────────────

/// The cached nearby networks. --rescan no never blocks the UI on a scan.
pub fn sysSSIDs() []const Item {
    const out = app.run(&.{ "nmcli", "-t", "-f", "SSID,SIGNAL,SECURITY", "dev", "wifi", "list", "--rescan", "no" }) orelse return &.{};
    var items: std.ArrayList(Item) = .empty;
    var it = lines(out);
    next: while (it.next()) |line| {
        const f = splitNMTerse(line);
        if (f.len < 3 or f[0].len == 0) continue;
        for (items.items) |seen| if (eql(u8, seen.key, f[0])) continue :next;
        const sec = if (f[2].len == 0) "open" else f[2];
        app.append(Item, &items, .{ .key = f[0], .label = f[0], .hint = app.join(&.{ bars(f[1]), " · ", sec }) });
    }
    return items.items;
}

/// Splits an `nmcli -t` line on unescaped ':' and unescapes the values (a
/// literal ':' is "\:" and a literal '\' is "\\").
pub fn splitNMTerse(line: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var b: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        const c = line[i];
        if (c == '\\' and i + 1 < line.len) {
            app.append(u8, &b, line[i + 1]);
            i += 1;
        } else if (c == ':') {
            app.append([]const u8, &out, b.items);
            b = .empty;
        } else {
            app.append(u8, &b, c);
        }
    }
    app.append([]const u8, &out, b.items);
    return out.items;
}

/// A 0-100 signal value as a four-cell bar graph.
fn bars(signal: []const u8) []const u8 {
    const n = parseI64(trim(signal));
    const full: usize = @intCast(std.math.clamp(@divTrunc(n, 25), 0, 4));
    const blocks = "▆▆▆▆";
    return app.join(&.{ blocks[0 .. full * "▆".len], "____"[0 .. 4 - full] });
}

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

// ───────────────────────── keymaps ─────────────────────────

/// Loads the console keymap so the rest of the wizard is typed in that layout.
pub fn applyKeymap(code: []const u8) void {
    _ = app.succeeds(&.{ "loadkeys", code });
}

/// What XKB offers, probed once. `known` is null when neither the rules file nor
/// localectl could be asked.
pub const XkbList = struct { name: []const u8 = "", known: ?[]const []const u8 };

pub var xkb_layouts: ?XkbList = null;
pub var xkb_variants: std.ArrayList(XkbList) = .empty;

fn listWords(out: []const u8) []const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = lines(out);
    while (it.next()) |l| {
        const s = trim(l);
        if (s.len > 0) app.append([]const u8, &list, s);
    }
    return list.items;
}

fn listHas(list: []const []const u8, s: []const u8) bool {
    for (list) |e| if (eql(u8, e, s)) return true;
    return false;
}

pub const XkbVariant = struct { layout: []const u8, name: []const u8 };
pub const XkbRules = struct { layouts: []const []const u8, variants: []const XkbVariant };

/// The layouts and variants of an XKB rules list (base.lst): sections start with
/// "! name"; a variant line reads "dvorak  us: English (Dvorak)".
fn parseXkbRules(data: []const u8) XkbRules {
    var layouts: std.ArrayList([]const u8) = .empty;
    var variants: std.ArrayList(XkbVariant) = .empty;
    var section: []const u8 = "";
    var it = lines(data);
    while (it.next()) |l| {
        var words = std.mem.tokenizeAny(u8, l, whitespace);
        const first = words.next() orelse continue;
        if (eql(u8, first, "!")) {
            section = words.next() orelse "";
        } else if (eql(u8, section, "layout")) {
            app.append([]const u8, &layouts, first);
        } else if (eql(u8, section, "variant")) {
            const of = words.next() orelse continue;
            if (!endsWith(u8, of, ":")) continue;
            app.append(XkbVariant, &variants, .{ .layout = of[0 .. of.len - 1], .name = first });
        }
    }
    return .{ .layouts = layouts.items, .variants = variants.items };
}

/// The parsed rules file, read once; the inner null means it is unusable.
pub var xkb_rules: ??XkbRules = null;

fn xkbRules() ?XkbRules {
    if (xkb_rules == null) {
        var rules: ?XkbRules = null;
        if (app.readFile(app.paths.xkb_rules)) |data| {
            const parsed = parseXkbRules(data);
            if (parsed.layouts.len > 0) rules = parsed;
        }
        xkb_rules = rules;
    }
    return xkb_rules.?;
}

fn xkbLayoutList() ?[]const []const u8 {
    if (xkbRules()) |r| return r.layouts;
    const out = app.run(&.{ "localectl", "list-x11-keymap-layouts" }) orelse return null;
    return listWords(out);
}

fn xkbVariantList(layout: []const u8) ?[]const []const u8 {
    if (xkbRules()) |r| {
        var names: std.ArrayList([]const u8) = .empty;
        for (r.variants) |v| if (eql(u8, v.layout, layout)) app.append([]const u8, &names, v.name);
        return names.items;
    }
    const out = app.run(&.{ "localectl", "list-x11-keymap-variants", layout }) orelse return null;
    return listWords(out);
}

/// A bogus layout would stop the graphical session from starting. With no list
/// to check against, the input is trusted rather than forced to "us".
fn validXkbLayout(l: []const u8) bool {
    if (xkb_layouts == null) xkb_layouts = .{ .known = xkbLayoutList() };
    const known = xkb_layouts.?.known orelse return true;
    return listHas(known, l);
}

/// Cached per layout. A failed probe rejects the suffix: many console suffixes,
/// such as "latin1", are not XKB variants.
fn validXkbVariant(layout: []const u8, variant: []const u8) bool {
    if (variant.len == 0) return false;
    for (xkb_variants.items) |v| {
        if (eql(u8, v.name, layout)) return listHas(v.known orelse return false, variant);
    }
    const known = xkbVariantList(layout);
    app.append(XkbList, &xkb_variants, .{ .name = app.keep(layout), .known = known });
    return listHas(known orelse return false, variant);
}

pub const Xkb = struct { layout: []const u8, variant: []const u8 = "" };

/// Maps a console keymap to the XKB layout and variant the graphical stack
/// needs. Anything that is not a real XKB layout falls back to "us".
pub fn xkbFromKeymap(code: []const u8) Xkb {
    if (code.len == 0) return .{ .layout = "us" };
    const aliases = [_][3][]const u8{
        .{ "dvorak", "us", "dvorak" },              .{ "ANSI-dvorak", "us", "dvorak" },
        .{ "colemak", "us", "colemak" },            .{ "dvorak-programmer", "us", "dvp" },
        .{ "dvorak-l", "us", "dvorak-l" },          .{ "dvorak-r", "us", "dvorak-r" },
        .{ "dvorak-uk", "gb", "dvorak" },           .{ "fr-bepo", "fr", "bepo" },
        .{ "fr-bepo-latin9", "fr", "bepo_latin9" },
    };
    for (aliases) |a| if (eql(u8, a[0], code)) return .{ .layout = a[1], .variant = a[2] };

    var base = code;
    var suffix: []const u8 = "";
    if (std.mem.indexOfScalar(u8, code, '-')) |i| {
        if (i > 0) {
            base = code[0..i];
            suffix = code[i + 1 ..];
        }
    }
    if (eql(u8, base, "uk")) {
        base = "gb";
    } else if (eql(u8, base, "trq") or eql(u8, base, "trf")) {
        base = "tr";
    }
    if (validXkbLayout(base)) {
        if (validXkbVariant(base, suffix)) return .{ .layout = base, .variant = suffix };
        return .{ .layout = base };
    }
    if (validXkbLayout(code)) return .{ .layout = code };
    return .{ .layout = "us" };
}

/// The graphical wizard runs in cage, whose keyboard layout is fixed at launch,
/// so a password typed after the keyboard pick would still be captured in the
/// launch layout. When the picked pair differs, write it for the session and
/// return true: the caller quits, the session relaunches cage, and the wizard
/// resumes past the keyboard step (VOID_KB_PRESET). On the console loadkeys
/// already applied, so this does nothing.
///
/// Cage only gets the main layout. The file's lines are: console keymap, XKB
/// layout, XKB variant (read by the session), then the extra keymaps (a space
/// list) and the switch key, which kbPreset reads back after the relaunch.
pub fn keymapRelaunch(code: []const u8, extras: []const u8, option: []const u8) bool {
    if (!eql(u8, app.getenv("VOID_SESSION"), "graphical")) return false;
    const x = xkbFromKeymap(code);
    var active = app.getenv("VOID_XKB");
    if (active.len == 0) active = "us"; // cage's default
    if (eql(u8, x.layout, active) and eql(u8, x.variant, app.getenv("XKB_DEFAULT_VARIANT"))) return false;
    std.Io.Dir.cwd().writeFile(app.io, .{
        .sub_path = app.paths.xkb_file,
        .data = app.print("{s}\n{s}\n{s}\n{s}\n{s}\n", .{ code, x.layout, x.variant, extras, option }),
    }) catch {};
    return true;
}

pub const KbPreset = struct { extras: []const u8, option: []const u8 };

/// The extra layouts and switch key keymapRelaunch saved for this preset, or
/// null when the file is missing or was written for another keymap.
pub fn kbPreset(code: []const u8) ?KbPreset {
    const data = app.readFile(app.paths.xkb_file) orelse return null;
    var it = std.mem.splitScalar(u8, data, '\n');
    var line: [5][]const u8 = .{ "", "", "", "", "" };
    for (&line) |*l| l.* = trim(it.next() orelse "");
    if (!eql(u8, line[0], code)) return null;
    return .{ .extras = line[3], .option = line[4] };
}

// ───────────────────────── exit and network ─────────────────────────

/// Runs the done screen's choice. Plain reboot and poweroff work under runit;
/// anything else just returns, ending the session to a shell.
pub fn applyExit(action: []const u8) void {
    if (!eql(u8, action, "reboot") and !eql(u8, action, "poweroff")) return;
    if (!app.succeeds(&.{action})) std.debug.print("void-installer: {s} failed\n", .{action});
}

/// Whether the file pins `wifi.backend = wpa_supplicant` at the start of a line.
fn pinsWpaSupplicant(conf: []const u8) bool {
    var start: usize = 0;
    while (true) {
        var rest = std.mem.trimStart(u8, conf[start..], whitespace);
        match: {
            for ([_][]const u8{ "wifi.backend", "=", "wpa_supplicant" }, 0..) |word, i| {
                if (i > 0) rest = std.mem.trimStart(u8, rest, whitespace);
                if (!std.ascii.startsWithIgnoreCase(rest, word)) break :match;
                rest = rest[word.len..];
            }
            return true;
        }
        start = (std.mem.indexOfScalarPos(u8, conf, start, '\n') orelse return false) + 1;
    }
}

/// NetworkManager's Wi-Fi backend in the live session. Anything that is not an
/// explicit wpa_supplicant pin reads as iwd. The installer carries the final
/// setting into the target so first boot uses the backend that associated here.
pub fn activeWifiBackend() []const u8 {
    if (app.readFile(app.paths.wifi_conf)) |conf| {
        if (pinsWpaSupplicant(conf)) return "wpa_supplicant";
    }
    return "iwd";
}

pub fn otherWifiBackend(current: []const u8) []const u8 {
    return if (eql(u8, current, "wpa_supplicant")) "iwd" else "wpa_supplicant";
}

/// Repoints NetworkManager at backend, restarts it, and waits (bounded) for the
/// Wi-Fi device to come back. iwd cannot associate with WPA3-SAE networks, so
/// the connect path falls back through here.
fn switchWifiBackend(backend: []const u8) bool {
    const body = app.join(&.{
        "# Set by the " ++ ui.product_name ++ " installer: the Wi-Fi backend that associated in the\n",
        "# live session, carried into the target so first boot stays online.\n",
        "[device]\nwifi.backend=",
        backend,
        "\n",
    });
    std.Io.Dir.cwd().writeFile(app.io, .{ .sub_path = app.paths.wifi_conf, .data = body }) catch return false;
    const to_wpa = eql(u8, backend, "wpa_supplicant");
    const leaving: []const u8 = if (to_wpa) "iwd" else "wpa_supplicant";
    // Under runit NetworkManager cannot start iwd by D-Bus activation, so the
    // supervised service is raised by hand; wpa_supplicant is bus-activated.
    _ = app.succeeds(&.{ "sv", "down", leaving });
    if (!to_wpa) _ = app.succeeds(&.{ "sv", "up", "iwd" });
    if (!app.succeeds(&.{ "sv", "restart", "NetworkManager" })) return false;
    for (0..20) |_| {
        if (app.run(&.{ "nmcli", "-t", "-f", "TYPE,STATE", "dev" })) |out| {
            if (contains(out, "wifi:")) break;
        }
        std.Io.sleep(app.io, .fromMilliseconds(250), .awake) catch break;
    }
    return true;
}

/// Joins a network with nmcli; if the live backend cannot associate, switches to
/// the other one and retries once.
pub fn wifiConnect(ssid: []const u8, pass: []const u8) bool {
    if (nmWifiConnect(ssid, pass)) return true;
    return switchWifiBackend(otherWifiBackend(activeWifiBackend())) and nmWifiConnect(ssid, pass);
}

fn nmWifiConnect(ssid: []const u8, pass: []const u8) bool {
    if (pass.len == 0) return app.succeeds(&.{ "nmcli", "dev", "wifi", "connect", ssid });
    return app.succeeds(&.{ "nmcli", "dev", "wifi", "connect", ssid, "password", pass });
}

/// Whether the live system already has internet, and nothing else.
pub fn netOnline() bool {
    net_iface = null; // the route may have changed
    if (app.run(&.{ "ip", "-4", "route" })) |out| {
        if (contains(out, "default")) return true;
    }
    // No default route: probe over HTTPS. Many firewalls drop ping even where
    // package mirrors are reachable.
    return app.succeeds(&.{ "curl", "-fsS", "--max-time", "4", "-o", "/dev/null", "https://repo-default.voidlinux.org/" });
}

/// The path of the live medium's package repository, when it has a usable one.
pub fn offlineRepo() ?[]const u8 {
    const path = app.paths.offline_repo;
    // Screens ask every frame, so the scratch string goes in the frame arena.
    const index = ui.cat(&.{ path, "/x86_64-repodata" });
    const st = std.Io.Dir.cwd().statFile(app.io, index, .{}) catch return null;
    if (st.kind == .directory) return null;
    var dir = std.Io.Dir.cwd().openDir(app.io, path, .{ .iterate = true }) catch return null;
    defer dir.close(app.io);
    var it = dir.iterate();
    while (it.next(app.io) catch return null) |entry| {
        if (endsWith(u8, entry.name, ".xbps")) return path;
    }
    return null;
}

pub fn hasOfflineRepo() bool {
    return offlineRepo() != null;
}

/// netInterface's answer, kept until the next connectivity probe: the screen
/// asks every frame, and running a command 30 times a second is wasteful.
pub var net_iface: ?[]const u8 = null;

/// The default route's interface name, for the connected screen.
pub fn netInterface() []const u8 {
    if (net_iface) |name| return name;
    var name = i18n.t("online");
    if (app.run(&.{ "sh", "-c", "ip -4 route show default | awk '{print $5; exit}'" })) |out| {
        if (out.len > 0) name = out;
    }
    net_iface = name;
    return name;
}

/// One row of the font catalog (data/fonts.tsv, format in its header).
pub const Font = struct {
    family: []const u8,
    package: []const u8,
    kinds: []const []const u8, // the first is the screen group
    langs: []const []const u8,
    /// "sans", "serif" or "mono": the starting default; "keep": starts ticked.
    suggested: []const u8 = "",

    pub fn hasKind(f: Font, kind: []const u8) bool {
        for (f.kinds) |k| if (std.mem.eql(u8, k, kind)) return true;
        return false;
    }

    /// Whether choosing locale (en_US.UTF-8, sr_RS@latin) pre-ticks the font:
    /// "ar" matches every ar_*, "zh_TW" only that one.
    pub fn forLocale(f: Font, locale: []const u8) bool {
        const end = std.mem.indexOfAny(u8, locale, ".@") orelse locale.len;
        const base = locale[0..end];
        for (f.langs) |l| {
            if (std.mem.eql(u8, base, l)) return true;
            if (std.mem.startsWith(u8, base, l) and base.len > l.len and base[l.len] == '_') return true;
        }
        return false;
    }
};

const builtin_catalog = @embedFile("fonts.tsv");

/// The font catalog: app.paths.font_catalog, else VOID_FONT_CATALOG, else the
/// copy built into the installer.
pub fn fontCatalog() []const Font {
    const path = if (app.paths.font_catalog.len > 0) app.paths.font_catalog else app.getenv("VOID_FONT_CATALOG");
    if (path.len > 0) {
        if (app.readFile(path)) |text| return parseFontCatalog(text);
    }
    return parseFontCatalog(builtin_catalog);
}

/// Parses the catalog; rows with fewer than five columns are skipped.
pub fn parseFontCatalog(text: []const u8) []const Font {
    const list = struct {
        fn f(col: []const u8) []const []const u8 {
            var out: std.ArrayList([]const u8) = .empty;
            if (std.mem.eql(u8, col, "-")) return out.items;
            var it = std.mem.tokenizeScalar(u8, col, ',');
            while (it.next()) |w| app.append([]const u8, &out, std.mem.trim(u8, w, " "));
            return out.items;
        }
    }.f;
    var out: std.ArrayList(Font) = .empty;
    var rows = lines(text);
    while (rows.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0 or line[0] == '#') continue;
        var cols: [5][]const u8 = undefined;
        var n: usize = 0;
        var it = std.mem.splitScalar(u8, line, '\t');
        while (it.next()) |c| : (n += 1) {
            if (n < cols.len) cols[n] = std.mem.trim(u8, c, " ");
        }
        if (n < cols.len or cols[0].len == 0 or cols[1].len == 0) continue;
        const kinds = list(cols[2]);
        if (kinds.len == 0) continue;
        app.append(Font, &out, .{
            .family = app.keep(cols[0]),
            .package = app.keep(cols[1]),
            .kinds = kinds,
            .langs = list(cols[3]),
            .suggested = if (std.mem.eql(u8, cols[4], "-")) "" else cols[4],
        });
    }
    return out.items;
}
