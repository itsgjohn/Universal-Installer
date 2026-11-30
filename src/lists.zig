// lists.zig: the live lists for the keyboard, locale and time zone pickers.
// Strings and lists returned here live in the permanent arena.
const std = @import("std");
const app = @import("app.zig");
const i18n = @import("i18n.zig");
const Item = @import("picker.zig").Item;
const strings = @import("strings.zig");
const xkb = @import("xkb.zig");

const eql = std.mem.eql;
const startsWith = std.mem.startsWith;
const endsWith = std.mem.endsWith;
const contains = strings.contains;
const fields = strings.fields;
const lines = strings.lines;
const listWords = strings.listWords;
const trim = strings.trim;
const upper = strings.upper;
const xkbFromKeymap = xkb.xkbFromKeymap;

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
    const v = strings.localeBase(locale);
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
