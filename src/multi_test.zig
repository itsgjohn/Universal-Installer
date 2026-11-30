// Multi-select lists: the picker's ticks, the keyboard's switch-key step, the
// extras in the install environment and across the kiosk relaunch.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const model = @import("model.zig");
const update = @import("update.zig");
const xkb = @import("xkb.zig");
const ui = @import("ui.zig");
const h = @import("testing.zig");
const install = @import("install.zig");
const views = @import("views.zig");
const Model = h.Model;

/// A machine with no localectl, loadkeys or XKB lists: the fallback lists.
fn noTools(_: []const []const u8) app.Output {
    return .{ .ok = false, .stdout = "" };
}

fn items() []const model.Item {
    return app.arena.dupe(model.Item, &.{
        .{ .key = "a", .label = "alpha" }, .{ .key = "b", .label = "beta" },
        .{ .key = "c", .label = "gamma" }, .{ .key = "d", .label = "delta" },
    }) catch app.oom();
}

fn ticked(p: model.Picker) []const []const u8 {
    return p.selection().extras;
}

fn multi(main: []const u8, extras: []const []const u8) @import("picker.zig").Multi {
    return .{ .sel = .{ .main = main, .extras = extras }, .main_tag = "main" };
}

fn order(p: model.Picker) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (p.matches.items) |i| app.append(u8, &out, p.items[i].key[0]);
    return out.items;
}

fn press(m: *Model, keys: []const []const u8) update.Cmd {
    var cmd: update.Cmd = .none;
    for (keys) |k| cmd = update.onKey(m, k);
    return cmd;
}

fn wizardAt(key: []const u8) Model {
    var m: Model = .{ .state = .wizard, .flow = model.steps() };
    h.atStep(&m, key);
    m.loadStep();
    return m;
}

test "setMulti keeps known extras and floats them" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti(multi("c", &.{ "d", "zz", "c", "a", "d" }));
    try t.expectEqualStrings("c", p.selection().main);
    try t.expectEqual(2, ticked(p).len); // zz unknown, c is main, d once
    try t.expectEqualStrings("cadb", order(p)); // main, ticked in list order, rest

    var q = model.Picker.init(items(), false);
    q.setMulti(multi("zz", &.{}));
    try t.expectEqualStrings("", q.selection().main);
    try t.expectEqualStrings("abcd", order(q));
}

test "tab and space tick, the cursor keeps its row" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti(multi("a", &.{}));
    _ = p.update("tab"); // on the main pick: no change
    try t.expectEqual(0, ticked(p).len);
    _ = p.update("down");
    _ = p.update("down");
    _ = p.update("space"); // ticks c, which floats up under the main pick
    try t.expect(p.isKept("c"));
    try t.expectEqualStrings("acbd", order(p));
    try t.expectEqual(2, p.cursor);
    _ = p.update("up");
    _ = p.update("tab"); // unticks c
    try t.expectEqual(0, ticked(p).len);
    try t.expectEqualStrings("abcd", order(p));
}

test "space types while searching, tab still ticks" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti(multi("a", &.{}));
    _ = p.update("/");
    _ = p.update("d");
    _ = p.update("e");
    _ = p.update("l");
    try t.expectEqualStrings("d", order(p));
    _ = p.update("tab");
    try t.expect(p.isKept("d"));
    _ = p.update("space");
    try t.expectEqualStrings("del ", p.query);
    try t.expect(p.isKept("d"));
}

test "enter makes the main pick and drops it from the extras" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti(multi("a", &.{ "b", "c" }));
    try t.expectEqualStrings("abcd", order(p));
    _ = p.update("down"); // b
    const sel = p.update("enter").?;
    try t.expectEqualStrings("b", p.items[sel].key);
    try t.expectEqualStrings("b", p.selection().main);
    try t.expectEqual(1, ticked(p).len);
    try t.expectEqualStrings("c", ticked(p)[0]);
}

test "pinned keys stay kept; unpinning keeps the tick" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti(.{ .sel = .{ .extras = &.{ "a", "c" } }, .pinned = &.{"a"}, .float_kept = false });
    try t.expectEqual(1, ticked(p).len); // a is pinned, not an extra
    _ = p.update("tab"); // the cursor is on a
    try t.expect(p.pinned_hit and p.isKept("a"));
    _ = p.update("down");
    try t.expect(!p.pinned_hit);
    p.setPinned(&.{"b"});
    try t.expect(p.isKept("a") and p.isKept("b") and p.isKept("c"));
    try t.expectEqual(3, p.kept().len);
    try t.expectEqualStrings("abcd", order(p)); // float_kept off: list order
}

test "a picker copy does not share ticks" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti(multi("a", &.{}));
    const before = p;
    _ = p.update("down");
    _ = p.update("tab");
    try t.expectEqual(0, ticked(before).len);
    try t.expectEqual(1, ticked(p).len);
}

test "one layout skips the switch key" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    e.setenv("VOID_SESSION", "");
    var m = wizardAt("keyboard");
    // Nothing ticked: straight on to the locale.
    _ = press(&m, &.{"enter"});
    try t.expectEqualStrings("locale", m.cur().key);
    try t.expectEqualStrings("us", m.picks.get("keyboard"));
    try t.expectEqual(0, m.picks.extras("keyboard").len);
    try t.expectEqualStrings("", m.xkbOptions());
}

test "extra layouts ask for the switch key" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    e.setenv("VOID_SESSION", "");
    var m = wizardAt("keyboard");
    // Tick de (row 3); it floats to the top, so us is now row 2. Make it main.
    _ = press(&m, &.{ "down", "down", "tab", "up", "enter" });
    try t.expectEqualStrings(model.pickKey(.switch_key), m.cur().key);
    try t.expectEqualStrings("us", m.picks.get("keyboard"));
    try t.expectEqualStrings("de", m.picks.extras("keyboard")[0]);
    try t.expectEqualStrings("grp:win_space_toggle", m.screens.switch_key.pick.items[0].key);

    // esc returns to the layouts with the ticks restored.
    _ = press(&m, &.{"esc"});
    try t.expectEqualStrings("keyboard", m.cur().key);
    try t.expect(m.screens.keyboard.pick.isKept("de"));

    _ = press(&m, &.{ "enter", "3" }); // Ctrl+Shift by number
    try t.expectEqualStrings("locale", m.cur().key);
    try t.expectEqualStrings("grp:ctrl_shift_toggle", m.xkbOptions());
    const env = install.installEnv(&m);
    try t.expectEqualStrings("us", h.envValue(env, "VOID_KEYMAP").?);
    try t.expectEqualStrings("us,de", h.envValue(env, "VOID_XKB_LAYOUT").?);
    try t.expectEqualStrings(",", h.envValue(env, "VOID_XKB_VARIANT").?);
    try t.expectEqualStrings("grp:ctrl_shift_toggle", h.envValue(env, "VOID_XKB_OPTIONS").?);

    // Back on the switch step, the list opens on the saved choice.
    m.back();
    try t.expectEqualStrings(model.pickKey(.switch_key), m.cur().key);
    try t.expectEqual(2, m.screens.switch_key.pick.cursor);
}

test "the switch-key step needs two layouts" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    e.setenv("VOID_SESSION", "");
    var m = wizardAt("keyboard");
    const i = model.stepIndex(m.flow, .switch_key).?;
    try t.expectEqual(model.stepIndex(m.flow, .keyboard).? + 1, i);
    try t.expect(!m.stepActive(i));
    const one = views.activeTotal(&m);
    try t.expect(!h.contains(h.stripSgr(views.rail(&m)), "Switch key"));

    m.picks.putSel("keyboard", .{ .main = "us", .extras = &.{"de"} });
    m.picks.put(model.pickKey(.switch_key), "grp:caps_toggle");
    try t.expect(m.stepActive(i));
    try t.expectEqual(one + 1, views.activeTotal(&m));
    try h.expectContains(h.stripSgr(views.rail(&m)), "Switch key");

    // Back to one layout: the saved pick is neither asked, shown nor sent.
    m.picks.putSel("keyboard", .{ .main = "us" });
    try t.expect(!m.stepActive(i));
    try t.expect(!h.contains(h.reviewScreen(&m), "switch key"));
    try t.expectEqualStrings("", h.envValue(install.installEnv(&m), "VOID_XKB_OPTIONS").?);
}

test "keymaps with the same XKB layout count once" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    var m: Model = .{};
    m.picks.putSel("keyboard", .{ .main = "us", .extras = &.{ "us-acentos", "dvorak" } });
    // us-acentos has no known XKB variant here, so it is plain us again.
    const x = m.xkbLayouts(app.arena);
    try t.expectEqual(2, x.len);
    try t.expectEqualStrings("dvorak", x[1].variant);
    m.picks.putSel("keyboard", .{ .main = "us", .extras = &.{"us-acentos"} });
    try t.expectEqual(1, m.xkbLayouts(app.arena).len);
    try t.expectEqualStrings("", m.xkbOptions());
}

test "extra locales reach the backend" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    var m = wizardAt("locale");
    // Fallback list: en_US, en_GB, de_DE, fr_FR, es_ES. Keep en_GB and fr_FR,
    // main de_DE.
    _ = press(&m, &.{ "down", "tab", "down", "down", "tab", "enter" });
    try t.expectEqualStrings("fonts", m.cur().key);
    const env = install.installEnv(&m);
    try t.expectEqualStrings("de_DE.UTF-8", h.envValue(env, "VOID_LOCALE").?);
    try t.expectEqualStrings("en_GB.UTF-8 fr_FR.UTF-8", h.envValue(env, "VOID_EXTRA_LOCALES").?);

    // Coming back shows them ticked, main first.
    m.back();
    const p = m.screens.locale.pick;
    try t.expectEqualStrings("de_DE.UTF-8", p.items[p.matches.items[0]].key);
    try t.expect(p.isKept("en_GB.UTF-8") and p.isKept("fr_FR.UTF-8"));
}

test "nothing ticked sends empty extras" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    const m = h.withPicks(&.{.{ "disk", "whole" }});
    const env = install.installEnv(&m);
    try t.expectEqualStrings("", h.envValue(env, "VOID_EXTRA_LOCALES") orelse "missing");
    try t.expectEqualStrings("us", h.envValue(env, "VOID_XKB_LAYOUT").?);
    try t.expectEqualStrings("", h.envValue(env, "VOID_XKB_OPTIONS") orelse "missing");
}

test "the relaunch carries the extras" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    app.paths.xkb_file = app.join(&.{ e.dir, "/void-xkb" });
    e.setenv("VOID_SESSION", "graphical");
    e.setenv("VOID_XKB", "");
    e.setenv("XKB_DEFAULT_VARIANT", "");
    var m = wizardAt("keyboard");
    // Keep us, make de main: cage must restart under de.
    try t.expect(press(&m, &.{ "tab", "down", "down", "enter" }) == .quit);
    try t.expectEqualStrings("de", m.picks.get("keyboard"));
    try t.expectEqualStrings("us", m.picks.extras("keyboard")[0]);
    try t.expectEqualStrings("de\nde\n\nus\ngrp:win_space_toggle\n", app.readFile(app.paths.xkb_file).?);

    // The relaunched wizard skips the layouts and asks for the switch key, with
    // everything restored.
    e.setenv("VOID_KB_PRESET", "de");
    const p = xkb.kbPreset("de").?;
    try t.expectEqual(1, p.extras.len);
    try t.expectEqualStrings("us", p.extras[0]);
    try t.expectEqualStrings("grp:win_space_toggle", p.option);
    try t.expect(xkb.kbPreset("fr") == null); // another keymap's file
    var again = Model.init();
    try t.expectEqualStrings(model.pickKey(.switch_key), again.cur().key);
    try t.expectEqual(null, model.stepIndex(again.flow, .keyboard));
    again.state = .wizard;
    _ = press(&again, &.{"esc"}); // nothing before it
    try t.expectEqualStrings(model.pickKey(.switch_key), again.cur().key);
    _ = press(&again, &.{"enter"});
    try t.expectEqualStrings("locale", again.cur().key);

    // With one layout the relaunch starts at the locale, and esc stays there.
    try std.Io.Dir.cwd().writeFile(t.io, .{ .sub_path = app.paths.xkb_file, .data = "de\nde\n\n\n\n" });
    var single = Model.init();
    try t.expectEqualStrings("locale", single.cur().key);
    single.state = .wizard;
    _ = press(&single, &.{"esc"});
    try t.expectEqualStrings("locale", single.cur().key);
}

test "the multi-select hints fit an 80-column console" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    var m = wizardAt("locale");
    m.w = 80;
    m.h = 24;
    const foot = h.stripSgr(views.footer(&m));
    try t.expect(ui.dw(std.mem.trim(u8, foot, " \n")) <= 80);
    try h.expectContains(foot, "tab keep");
    try h.expectContains(foot, "q quit");
    // The status line under the list is cut to the card, never wrapped.
    for (ui.splitLines(h.stripSgr(m.screens.locale.pick.view(40, 0)))) |l| try t.expect(ui.dw(l) <= 40);
}
