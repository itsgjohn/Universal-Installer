// fonts.zig: the Fonts step. The user ticks the font families to keep and picks
// the default sans, serif and mono; the image's prune tool removes the rest.
// The catalog is system.fontCatalog (data/fonts.tsv).
const std = @import("std");
const app = @import("app.zig");
const i18n = @import("i18n.zig");
const system = @import("system.zig");
const picker = @import("picker.zig");
const ui = @import("ui.zig");
const model = @import("model.zig");
const Model = model.Model;
const Font = system.Font;

const eql = std.mem.eql;

pub const State = struct {
    /// Kept families, defaults included.
    kept: []const []const u8 = &.{},
    sans: []const u8 = "",
    serif: []const u8 = "",
    mono: []const u8 = "",
    /// Set once the catalog's starting defaults and ticks are applied.
    seeded: bool = false,
    /// Locales whose script fonts were already pre-ticked: a later visit adds
    /// only the new ones' fonts, and never re-ticks what the user unticked.
    langs_seen: []const []const u8 = &.{},
    msg: []const u8 = "", // why the last key did nothing
};

/// The screen groups, in order: kind, title.
const groups = [_][2][]const u8{
    .{ "sans", "Sans" },
    .{ "serif", "Serif" },
    .{ "mono", "Monospace" },
    .{ "script", "CJK / script" },
    .{ "emoji", "Emoji / symbols" },
};

/// The default keys: key, kind, label.
const default_keys = [_][3][]const u8{
    .{ "s", "sans", "sans" },
    .{ "r", "serif", "serif" },
    .{ "m", "mono", "mono" },
};

fn has(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (eql(u8, x, s)) return true;
    return false;
}

fn add(list: []const []const u8, s: []const u8) []const []const u8 {
    if (s.len == 0 or has(list, s)) return list;
    const out = app.arena.alloc([]const u8, list.len + 1) catch app.oom();
    @memcpy(out[0..list.len], list);
    out[list.len] = s;
    return out;
}

fn find(catalog: []const Font, family: []const u8) ?Font {
    for (catalog) |f| if (eql(u8, f.family, family)) return f;
    return null;
}

/// The chosen locales: the main one, then the extras.
fn chosenLocales(m: *const Model) []const []const u8 {
    var out: []const []const u8 = &.{};
    const main = m.picks.get("locale");
    out = add(out, if (main.len == 0) model.default_locale else main);
    for (model.words(m.picks.get(model.extraKey("locale")))) |l| out = add(out, l);
    return out;
}

/// Applies the catalog's starting state (once) and ticks the fonts for
/// locales not seen before. Returns a new state; st is unchanged.
pub fn seed(st: State, catalog: []const Font, locales: []const []const u8) State {
    var s = st;
    if (!s.seeded) {
        s.seeded = true;
        for (catalog) |f| {
            if (eql(u8, f.suggested, "sans") and s.sans.len == 0) s.sans = f.family;
            if (eql(u8, f.suggested, "serif") and s.serif.len == 0) s.serif = f.family;
            if (eql(u8, f.suggested, "mono") and s.mono.len == 0) s.mono = f.family;
            if (eql(u8, f.suggested, "keep")) s.kept = add(s.kept, f.family);
        }
    }
    for (locales) |l| {
        if (has(s.langs_seen, l)) continue;
        s.langs_seen = add(s.langs_seen, l);
        for (catalog) |f| {
            if (f.forLocale(l)) s.kept = add(s.kept, f.family);
        }
    }
    // A default is always kept.
    for ([_][]const u8{ s.sans, s.serif, s.mono }) |d| s.kept = add(s.kept, d);
    return s;
}

/// The fonts as they stand, seeded even when the step was never shown.
pub fn fontState(m: *const Model) State {
    return seed(m.fonts, system.fontCatalog(), chosenLocales(m));
}

fn isDefault(st: State, family: []const u8) bool {
    return family.len > 0 and (eql(u8, family, st.sans) or eql(u8, family, st.serif) or eql(u8, family, st.mono));
}

/// The list: a header per group, each family once (under its first kind).
fn items(catalog: []const Font) []const picker.Item {
    var out: std.ArrayList(picker.Item) = .empty;
    for (groups) |g| {
        var first = true;
        for (catalog) |f| {
            if (!eql(u8, f.kinds[0], g[0])) continue;
            if (first) app.append(picker.Item, &out, .{ .key = g[0], .label = i18n.t(g[1]), .header = true });
            first = false;
            app.append(picker.Item, &out, .{ .key = f.family, .label = f.family, .hint = f.package });
        }
    }
    return out.items;
}

/// The default tags beside their fonts.
fn tags(st: State) []const picker.Tag {
    return app.arena.dupe(picker.Tag, &.{
        .{ .key = st.sans, .text = i18n.t("sans default") },
        .{ .key = st.serif, .text = i18n.t("serif default") },
        .{ .key = st.mono, .text = i18n.t("mono default") },
    }) catch app.oom();
}

pub fn loadFonts(m: *Model) void {
    m.fonts = m.fontState();
    m.fonts.msg = "";
    m.pick = picker.Picker.init(items(system.fontCatalog()), false);
    m.pick.grouped = true;
    m.pick.setMulti("", m.fonts.kept, "", i18n.t("/ search · enter next"));
    m.pick.tags = tags(m.fonts);
    m.pick.height = m.listRows();
}

/// One key on the Fonts step.
pub fn fontsKey(m: *Model, k: []const u8) void {
    m.fonts.msg = "";
    const p = &m.pick;
    if (p.searching and eql(u8, k, "enter")) {
        // Enter ends the search and keeps the cursor on the found font.
        const at = if (p.current()) |it| it.key else "";
        p.searching = false;
        p.query = "";
        p.refilter();
        p.moveTo(at);
        return;
    }
    if (!p.searching and eql(u8, k, "enter")) {
        m.picks.put("fonts", app.print("{d} {s}", .{ m.fonts.kept.len, i18n.t("kept") }));
        m.advance();
        return;
    }
    if (eql(u8, k, "tab") or (!p.searching and eql(u8, k, "space"))) {
        const it = p.current() orelse return;
        if (isDefault(m.fonts, it.key)) {
            m.fonts.msg = i18n.t("a default font is always kept");
            return;
        }
        p.toggle();
        m.fonts.kept = p.ticked;
        return;
    }
    if (!p.searching) {
        for (default_keys) |d| {
            if (eql(u8, k, d[0])) return setDefault(m, d[1], d[2]);
        }
    }
    _ = p.update(k);
}

fn setDefault(m: *Model, kind: []const u8, label: []const u8) void {
    const it = m.pick.current() orelse return;
    const f = find(system.fontCatalog(), it.key) orelse return;
    if (!f.hasKind(kind)) {
        // Model state outlives the frame arena that tf formats into.
        m.fonts.msg = app.keep(i18n.tf("{s} is not a {s} font", .{ f.family, label }));
        return;
    }
    const slot = if (eql(u8, kind, "sans")) &m.fonts.sans else if (eql(u8, kind, "serif")) &m.fonts.serif else &m.fonts.mono;
    slot.* = f.family;
    m.fonts.kept = add(m.fonts.kept, f.family);
    m.pick.ticked = m.fonts.kept;
    m.pick.tags = tags(m.fonts);
    m.pick.refilter();
}

fn defaultCount(st: State) usize {
    var n: usize = 0;
    for ([_][]const u8{ st.sans, st.serif, st.mono }) |d| n += @intFromBool(d.len > 0);
    return n;
}

/// The step's card body under the title.
pub fn fontsBody(m: *const Model, w: i64) []const u8 {
    var b: ui.Buf = .{};
    for (m.cur().desc) |d| b.add(&.{ ui.fg(ui.c_sub, ui.truncW(d, w)), "\n" });
    const count = i18n.tf("{d} defaults · {d} kept", .{ defaultCount(m.fonts), m.fonts.kept.len });
    b.add(&.{ "\n", ui.bold(ui.c_text, count), "\n\n", m.pick.view(w, m.phase) });
    if (m.fonts.msg.len > 0) b.add(&.{ "\n", ui.fg(ui.c_yell, ui.truncW(ui.cat(&.{ "⚠ ", m.fonts.msg }), w)) });
    return b.str();
}

/// VOID_FONT_PACKAGES (each package once, catalog order) and the defaults.
pub fn fontsEnv(m: *const Model) []const []const u8 {
    const st = m.fontState();
    var pkgs: []const []const u8 = &.{};
    for (system.fontCatalog()) |f| {
        if (has(st.kept, f.family)) pkgs = add(pkgs, f.package);
    }
    return app.arena.dupe([]const u8, &.{
        app.join(&.{ "VOID_FONT_PACKAGES=", std.mem.join(app.arena, " ", pkgs) catch app.oom() }),
        app.join(&.{ "VOID_FONT_SANS=", st.sans }),
        app.join(&.{ "VOID_FONT_SERIF=", st.serif }),
        app.join(&.{ "VOID_FONT_MONO=", st.mono }),
    }) catch app.oom();
}

/// Review's fonts line: the three defaults and the kept count.
pub fn fontsReview(m: *const Model) []const u8 {
    const st = m.fontState();
    var parts: []const []const u8 = &.{};
    for ([_][]const u8{ st.sans, st.serif, st.mono }) |d| parts = add(parts, d);
    parts = add(parts, i18n.tf("{d} kept", .{st.kept.len}));
    return ui.joinSep(parts, " · ");
}
