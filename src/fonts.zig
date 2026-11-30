// fonts.zig: the Fonts step. The user ticks the font families to keep and picks
// the default sans, serif and mono; the image's prune tool removes the rest.
// The catalog is catalog.font_catalog (data/fonts.tsv), parsed once at startup.
const std = @import("std");
const app = @import("app.zig");
const i18n = @import("i18n.zig");
const catalog = @import("catalog.zig");
const picker = @import("picker.zig");
const strings = @import("strings.zig");
const ui = @import("ui.zig");
const model = @import("model.zig");
const views = @import("views.zig");
const Model = model.Model;
const Font = catalog.Font;

const eql = std.mem.eql;
const Allocator = std.mem.Allocator;

pub const State = struct {
    /// Kept families, defaults included. On the step it is the picker's kept
    /// set (the defaults are pinned there).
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

const has = strings.has;
const add = picker.with;

fn find(rows: []const Font, family: []const u8) ?Font {
    for (rows) |f| if (eql(u8, f.family, family)) return f;
    return null;
}

/// The chosen locales: the main one, then the extras.
fn chosenLocales(a: Allocator, m: *const Model) []const []const u8 {
    var out: []const []const u8 = &.{};
    const main = m.picks.get(model.pickKey(.locale));
    out = add(a, out, if (main.len == 0) model.default_locale else main);
    for (m.picks.extras(model.pickKey(.locale))) |l| out = add(a, out, l);
    return out;
}

/// Applies the catalog's starting state (once) and ticks the fonts for
/// locales not seen before. Returns a new state, its new lists in a; st is
/// unchanged.
pub fn seed(a: Allocator, st: State, rows: []const Font, locales: []const []const u8) State {
    var s = st;
    if (!s.seeded) {
        s.seeded = true;
        for (rows) |f| {
            if (eql(u8, f.suggested, "sans") and s.sans.len == 0) s.sans = f.family;
            if (eql(u8, f.suggested, "serif") and s.serif.len == 0) s.serif = f.family;
            if (eql(u8, f.suggested, "mono") and s.mono.len == 0) s.mono = f.family;
            if (eql(u8, f.suggested, "keep")) s.kept = add(a, s.kept, f.family);
        }
    }
    for (locales) |l| {
        if (has(s.langs_seen, l)) continue;
        s.langs_seen = add(a, s.langs_seen, l);
        for (rows) |f| {
            if (f.forLocale(l)) s.kept = add(a, s.kept, f.family);
        }
    }
    // A default is always kept.
    for ([_][]const u8{ s.sans, s.serif, s.mono }) |d| s.kept = add(a, s.kept, d);
    return s;
}

/// The fonts as they stand, seeded even when the step was never shown. Lists
/// it adds go in a: app.arena to store the result, ui.fa to render it.
pub fn fontState(m: *const Model, a: Allocator) State {
    return seed(a, m.fonts, catalog.font_catalog, chosenLocales(a, m));
}

/// The default sans, serif and mono that are set, in app.arena.
fn defaults(st: State) []const []const u8 {
    var out: []const []const u8 = &.{};
    for ([_][]const u8{ st.sans, st.serif, st.mono }) |d| out = add(app.arena, out, d);
    return out;
}

/// The list: a header per group, each family once (under its first kind).
fn items(rows: []const Font) []const picker.Item {
    var out: std.ArrayList(picker.Item) = .empty;
    for (groups) |g| {
        var first = true;
        for (rows) |f| {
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
    m.fonts = fontState(m, app.arena);
    m.fonts.msg = "";
    m.screens.fonts.pick = picker.Picker.init(items(catalog.font_catalog), false);
    m.screens.fonts.pick.setMulti(.{
        .sel = .{ .extras = m.fonts.kept },
        .pinned = defaults(m.fonts),
        .hint = i18n.t("/ search · enter next"),
        .tags = tags(m.fonts),
        .float_kept = false,
        .count_extras = false,
    });
    m.screens.fonts.pick.height = views.listRows(m);
}

/// One key on the Fonts step.
pub fn fontsKey(m: *Model, k: []const u8) void {
    m.fonts.msg = "";
    const p = &m.screens.fonts.pick;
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
        m.picks.put(model.pickKey(.fonts), app.print("{d} {s}", .{ m.fonts.kept.len, i18n.t("kept") }));
        m.advance();
        return;
    }
    const default_key: ?[3][]const u8 = if (p.searching) null else for (default_keys) |d| {
        if (eql(u8, k, d[0])) break d;
    } else null;
    if (default_key) |d| {
        setDefault(m, d[1], d[2]);
    } else {
        _ = p.update(k);
        if (p.pinned_hit) m.fonts.msg = i18n.t("a default font is always kept");
    }
    m.fonts.kept = p.kept();
}

fn setDefault(m: *Model, kind: []const u8, label: []const u8) void {
    const it = m.screens.fonts.pick.current() orelse return;
    const f = find(catalog.font_catalog, it.key) orelse return;
    if (!f.hasKind(kind)) {
        // Model state outlives the frame arena that tf formats into.
        m.fonts.msg = app.keep(i18n.tf("{s} is not a {s} font", .{ f.family, label }));
        return;
    }
    const slot = if (eql(u8, kind, "sans")) &m.fonts.sans else if (eql(u8, kind, "serif")) &m.fonts.serif else &m.fonts.mono;
    slot.* = f.family;
    // The old default loses its pin but stays kept.
    m.screens.fonts.pick.setPinned(defaults(m.fonts));
    m.screens.fonts.pick.multi.?.tags = tags(m.fonts);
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
    b.add(&.{ "\n", ui.bold(ui.c_text, count), "\n\n", m.screens.fonts.pick.view(w, m.phase) });
    if (m.fonts.msg.len > 0) b.add(&.{ "\n", ui.fg(ui.c_yell, ui.truncW(ui.cat(&.{ "⚠ ", m.fonts.msg }), w)) });
    return b.str();
}

/// VOID_FONT_PACKAGES (each package once, catalog order) and the defaults.
pub fn fontsEnv(m: *const Model) []const []const u8 {
    const st = fontState(m, app.arena);
    var pkgs: []const []const u8 = &.{};
    for (catalog.font_catalog) |f| {
        if (has(st.kept, f.family)) pkgs = add(app.arena, pkgs, f.package);
    }
    return app.arena.dupe([]const u8, &.{
        app.join(&.{ "VOID_FONT_PACKAGES=", std.mem.join(app.arena, " ", pkgs) catch app.oom() }),
        app.join(&.{ "VOID_FONT_SANS=", st.sans }),
        app.join(&.{ "VOID_FONT_SERIF=", st.serif }),
        app.join(&.{ "VOID_FONT_MONO=", st.mono }),
    }) catch app.oom();
}

/// Review's fonts line: the three defaults and the kept count. Drawn every
/// frame, so everything goes in the frame arena.
pub fn fontsReview(m: *const Model) []const u8 {
    const st = fontState(m, ui.fa);
    var parts: []const []const u8 = &.{};
    for ([_][]const u8{ st.sans, st.serif, st.mono }) |d| parts = add(ui.fa, parts, d);
    parts = add(ui.fa, parts, i18n.tf("{d} kept", .{st.kept.len}));
    return ui.joinSep(parts, " · ");
}
