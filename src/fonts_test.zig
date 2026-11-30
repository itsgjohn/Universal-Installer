// The Fonts step: the catalog, its starting state, the keys, the environment
// and the Review line.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const model = @import("model.zig");
const update = @import("update.zig");
const system = @import("system.zig");
const fonts = @import("fonts.zig");
const ui = @import("ui.zig");
const h = @import("testing.zig");
const Model = h.Model;

fn noTools(_: []const []const u8) app.Output {
    return .{ .ok = false, .stdout = "" };
}

fn press(m: *Model, keys: []const []const u8) void {
    for (keys) |k| _ = update.onKey(m, k);
}

fn atFonts(locale_extras: []const u8) Model {
    var m: Model = .{ .state = .wizard, .flow = model.steps() };
    m.picks.put(model.extraKey("locale"), locale_extras);
    h.atStep(&m, "fonts");
    m.loadStep();
    return m;
}

fn kept(st: fonts.State, family: []const u8) bool {
    for (st.kept) |k| if (std.mem.eql(u8, k, family)) return true;
    return false;
}

fn cursorKey(m: *const Model) []const u8 {
    return (m.pick.current() orelse return "").key;
}

test "the catalog parses" {
    const e = h.Env.init();
    defer e.deinit();
    const cat = system.parseFontCatalog("# comment\n\nA\tpa\tsans\t-\tsans\r\nB\tpb\tscript,serif\tar,zh_TW\t-\nshort\trow\n\tpc\tmono\t-\t-\n");
    try t.expectEqual(2, cat.len);
    try t.expectEqualStrings("pa", cat[0].package);
    try t.expectEqualStrings("sans", cat[0].suggested);
    try t.expectEqual(0, cat[0].langs.len);
    try t.expect(cat[1].hasKind("serif") and !cat[1].hasKind("sans"));
    try t.expectEqualStrings("", cat[1].suggested);

    // The built-in copy: every family once, one default per kind, emoji kept.
    const all = system.fontCatalog();
    try t.expectEqual(98, all.len);
    var sugg: usize = 0;
    for (all, 0..) |f, i| {
        if (f.suggested.len > 0) sugg += 1;
        for (all[i + 1 ..]) |g| try t.expect(!std.mem.eql(u8, f.family, g.family));
    }
    try t.expectEqual(4, sugg);
}

test "a locale pre-ticks its script's fonts" {
    const e = h.Env.init();
    defer e.deinit();
    const f: system.Font = .{ .family = "X", .package = "p", .kinds = &.{"script"}, .langs = &.{ "ar", "zh_TW", "pa_IN" } };
    try t.expect(f.forLocale("ar_EG.UTF-8"));
    try t.expect(f.forLocale("ar"));
    try t.expect(!f.forLocale("ary_MA.UTF-8")); // another language
    try t.expect(f.forLocale("zh_TW.UTF-8"));
    try t.expect(!f.forLocale("zh_CN.UTF-8"));
    try t.expect(f.forLocale("pa_IN@euro"));
    try t.expect(!f.forLocale("pa_PK.UTF-8"));
}

test "the starting state: catalog defaults, emoji and the locales' scripts" {
    const e = h.Env.init();
    defer e.deinit();
    const cat = system.fontCatalog();
    const st = fonts.seed(.{}, cat, &.{"en_US.UTF-8"});
    try t.expectEqualStrings("Noto Sans", st.sans);
    try t.expectEqualStrings("Noto Serif", st.serif);
    try t.expectEqualStrings("Noto Sans Mono", st.mono);
    try t.expectEqual(4, st.kept.len);
    try t.expect(kept(st, "Noto Color Emoji"));

    // A new locale adds its fonts; a seen one never re-ticks an untick.
    var ja = fonts.seed(st, cat, &.{ "en_US.UTF-8", "ja_JP.UTF-8" });
    try t.expect(kept(ja, "Noto Sans CJK JP") and kept(ja, "Noto Serif CJK JP"));
    try t.expect(!kept(ja, "Noto Sans CJK SC"));
    ja.kept = &.{ "Noto Sans", "Noto Serif", "Noto Sans Mono" };
    const again = fonts.seed(ja, cat, &.{ "en_US.UTF-8", "ja_JP.UTF-8" });
    try t.expectEqual(3, again.kept.len);
}

test "the list: group headers never hold the cursor" {
    const e = h.Env.init();
    defer e.deinit();
    var m = atFonts("");
    try t.expect(m.pick.items[0].header);
    try t.expectEqualStrings("Noto Sans", cursorKey(&m));
    press(&m, &.{"up"});
    try t.expectEqualStrings("Noto Sans", cursorKey(&m));
    press(&m, &.{"G"});
    try t.expectEqualStrings("Font Awesome 6 Free", cursorKey(&m));
    // Up from the first serif skips the Serif header.
    m.pick.moveTo("Noto Serif");
    press(&m, &.{"up"});
    try t.expectEqualStrings("Carlito", cursorKey(&m));
    press(&m, &.{ "down", "g" });
    try t.expectEqualStrings("Noto Sans", cursorKey(&m));
}

test "tab keeps, a default stays kept, s/r/m set defaults by kind" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    var m = atFonts("");
    press(&m, &.{"tab"}); // Noto Sans is the sans default
    try t.expect(kept(m.fonts, "Noto Sans"));
    try h.expectContains(m.fonts.msg, "always kept");

    m.pick.moveTo("Inter");
    press(&m, &.{"space"});
    try t.expect(kept(m.fonts, "Inter"));
    try t.expectEqualStrings("", m.fonts.msg);
    press(&m, &.{"r"}); // Inter is no serif
    try t.expectEqualStrings("Noto Serif", m.fonts.serif);
    try h.expectContains(m.fonts.msg, "not a serif");
    press(&m, &.{"tab"}); // untick Inter
    try t.expect(!kept(m.fonts, "Inter"));
    press(&m, &.{"s"}); // a default is ticked again
    try t.expectEqualStrings("Inter", m.fonts.sans);
    try t.expect(kept(m.fonts, "Inter"));
    try t.expect(kept(m.fonts, "Noto Sans")); // the old default stays ticked

    // A CJK sans may be the sans default; the mono key wants a mono font.
    m.pick.moveTo("Noto Sans CJK KR");
    press(&m, &.{"m"});
    try t.expectEqualStrings("Noto Sans Mono", m.fonts.mono);
    m.pick.moveTo("Hack");
    press(&m, &.{"m"});
    try t.expectEqualStrings("Hack", m.fonts.mono);

    press(&m, &.{"enter"});
    try t.expectEqualStrings("timezone", m.cur().key);
    try t.expectEqualStrings("6 kept", m.picks.get("fonts"));
    const env = m.installEnv();
    try t.expectEqualStrings("Inter", h.envValue(env, "VOID_FONT_SANS").?);
    try t.expectEqualStrings("Noto Serif", h.envValue(env, "VOID_FONT_SERIF").?);
    try t.expectEqualStrings("Hack", h.envValue(env, "VOID_FONT_MONO").?);
    try t.expectEqualStrings("noto-fonts-ttf font-inter font-hack-ttf noto-fonts-emoji", h.envValue(env, "VOID_FONT_PACKAGES").?);

    // Back on the step, everything is as left.
    m.back();
    try t.expectEqualStrings("fonts", m.cur().key);
    try t.expect(m.pick.isTicked("Hack") and m.pick.isTicked("Inter"));
    try t.expectEqualStrings("Hack", m.fonts.mono);
}

test "search finds fonts, not headers; enter ends it on the match" {
    const e = h.Env.init();
    defer e.deinit();
    var m = atFonts("");
    press(&m, &.{ "/", "s", "e", "r", "i", "f" });
    for (m.pick.matches.items) |i| try t.expect(!m.pick.items[i].header);
    try t.expect(m.pick.matches.items.len > 0);
    press(&m, &.{"r"}); // typed, not the serif default key
    try t.expectEqualStrings("serifr", m.pick.query);
    press(&m, &.{ "backspace", "tab" }); // tab still ticks while searching
    const found = cursorKey(&m);
    press(&m, &.{"enter"});
    try t.expectEqualStrings("fonts", m.cur().key);
    try t.expect(!m.pick.searching);
    try t.expectEqualStrings(found, cursorKey(&m));
    try t.expect(kept(m.fonts, found));
}

test "a Japanese locale ticks the CJK fonts, unvisited steps still send fonts" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    var m = h.withPicks(&.{ .{ "disk", "whole" }, .{ "locale", "ja_JP.UTF-8" } });
    var env = m.installEnv();
    try t.expectEqualStrings("noto-fonts-ttf noto-fonts-cjk-sans noto-fonts-cjk-serif noto-fonts-emoji", h.envValue(env, "VOID_FONT_PACKAGES").?);
    try t.expectEqualStrings("Noto Sans", h.envValue(env, "VOID_FONT_SANS").?);
    try h.expectContains(m.fontsReview(), "Noto Sans · Noto Serif · Noto Sans Mono · 6 kept");
    m.picks.put("locale", "en_US.UTF-8");
    env = m.installEnv();
    try t.expectEqualStrings("noto-fonts-ttf noto-fonts-emoji", h.envValue(env, "VOID_FONT_PACKAGES").?);
}

test "the catalog path can be overridden" {
    const e = h.Env.init();
    defer e.deinit();
    const path = app.join(&.{ e.dir, "/fonts.tsv" });
    try std.Io.Dir.cwd().writeFile(t.io, .{ .sub_path = path, .data = "Only\tonly-pkg\tsans\t-\tsans\n" });
    e.setenv("VOID_FONT_CATALOG", path);
    try t.expectEqual(1, system.fontCatalog().len);
    app.paths.font_catalog = app.join(&.{ e.dir, "/missing" }); // unreadable: built-in
    try t.expectEqual(98, system.fontCatalog().len);
}

test "the fonts footer and list fit an 80-column console" {
    const e = h.Env.init();
    defer e.deinit();
    var m = atFonts("");
    m.w = 80;
    m.h = 24;
    const foot = h.stripSgr(m.footer());
    try t.expect(ui.dw(std.mem.trim(u8, foot, " \n")) <= 80);
    try h.expectContains(foot, "s/r/m default");
    for (ui.splitLines(h.stripSgr(m.fontsBody(40)))) |l| try t.expect(ui.dw(l) <= 40);
}

test "review lists layouts with the switch key, languages and fonts" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    var m = h.withPicks(&.{
        .{ "disk", "whole" },         .{ "keyboard", "de" },
        .{ "keyboard-extra", "us" },  .{ "keyboard-switch", "grp:caps_toggle" },
        .{ "locale", "de_DE.UTF-8" }, .{ "locale-extra", "fr_FR.UTF-8" },
    });
    m.flow = model.steps();
    const body = h.stripSgr(m.reviewBody(100));
    try h.expectContains(body, "de + us · switch Caps Lock");
    try h.expectContains(body, "de_DE.UTF-8 + fr_FR.UTF-8 · others removed");
    try h.expectContains(body, "Noto Sans · Noto Serif · Noto Sans Mono · 4 kept");
    m.picks.put("keyboard-extra", "");
    try h.expectContains(h.stripSgr(m.reviewBody(100)), "keyboard   de\n");
}

test "the kind warning outlives the frame it was written in" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    var m = atFonts("");
    m.pick.moveTo("Inter");
    const frame_alloc = ui.fa;
    defer ui.fa = frame_alloc;
    var buf: [64 * 1024]u8 = undefined;
    var frame = std.heap.FixedBufferAllocator.init(&buf);
    ui.fa = frame.allocator();
    press(&m, &.{"r"}); // Inter is no serif
    @memset(&buf, 0); // the next frame reuses the memory
    try t.expectEqualStrings("Inter is not a serif font", m.fonts.msg);
}
