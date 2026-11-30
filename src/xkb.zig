// xkb.zig: applying a console keymap, what XKB offers, the console to XKB
// mapping, and the file that carries the choice across a graphical relaunch.
const std = @import("std");
const app = @import("app.zig");
const strings = @import("strings.zig");

const eql = std.mem.eql;
const endsWith = std.mem.endsWith;
const lines = strings.lines;
const listWords = strings.listWords;
const trim = strings.trim;
const whitespace = strings.whitespace;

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
    return strings.has(known, l);
}

/// Cached per layout. A failed probe rejects the suffix: many console suffixes,
/// such as "latin1", are not XKB variants.
fn validXkbVariant(layout: []const u8, variant: []const u8) bool {
    if (variant.len == 0) return false;
    for (xkb_variants.items) |v| {
        if (eql(u8, v.name, layout)) return strings.has(v.known orelse return false, variant);
    }
    const known = xkbVariantList(layout);
    app.append(XkbList, &xkb_variants, .{ .name = app.keep(layout), .known = known });
    return strings.has(known orelse return false, variant);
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
pub fn keymapRelaunch(code: []const u8, extras: []const []const u8, option: []const u8) bool {
    if (!eql(u8, app.getenv("VOID_SESSION"), "graphical")) return false;
    const x = xkbFromKeymap(code);
    var active = app.getenv("VOID_XKB");
    if (active.len == 0) active = "us"; // cage's default
    if (eql(u8, x.layout, active) and eql(u8, x.variant, app.getenv("XKB_DEFAULT_VARIANT"))) return false;
    std.Io.Dir.cwd().writeFile(app.io, .{
        .sub_path = app.paths.xkb_file,
        .data = app.print("{s}\n{s}\n{s}\n{s}\n{s}\n", .{ code, x.layout, x.variant, std.mem.join(app.arena, " ", extras) catch app.oom(), option }),
    }) catch {};
    return true;
}

pub const KbPreset = struct { extras: []const []const u8, option: []const u8 };

/// The extra layouts and switch key keymapRelaunch saved for this preset, or
/// null when the file is missing or was written for another keymap.
pub fn kbPreset(code: []const u8) ?KbPreset {
    const data = app.readFile(app.paths.xkb_file) orelse return null;
    var it = std.mem.splitScalar(u8, data, '\n');
    var line: [5][]const u8 = .{ "", "", "", "", "" };
    for (&line) |*l| l.* = trim(it.next() orelse "");
    if (!eql(u8, line[0], code)) return null;
    return .{ .extras = strings.fields(line[3]), .option = line[4] };
}
