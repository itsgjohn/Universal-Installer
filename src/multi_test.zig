// Multi-select lists: the picker's ticks, the keyboard's switch-key step, the
// extras in the install environment and across the kiosk relaunch.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const model = @import("model.zig");
const update = @import("update.zig");
const system = @import("system.zig");
const ui = @import("ui.zig");
const h = @import("testing.zig");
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
    p.setMulti("c", &.{ "d", "zz", "c", "a", "d" }, "main", "");
    try t.expectEqualStrings("c", p.main);
    try t.expectEqual(2, p.ticked.len); // zz unknown, c is main, d once
    try t.expectEqualStrings("cadb", order(p)); // main, ticked in list order, rest

    var q = model.Picker.init(items(), false);
    q.setMulti("zz", &.{}, "main", "");
    try t.expectEqualStrings("", q.main);
    try t.expectEqualStrings("abcd", order(q));
}

test "tab and space tick, the cursor keeps its row" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti("a", &.{}, "main", "");
    _ = p.update("tab"); // on the main pick: no change
    try t.expectEqual(0, p.ticked.len);
    _ = p.update("down");
    _ = p.update("down");
    _ = p.update("space"); // ticks c, which floats up under the main pick
    try t.expect(p.isTicked("c"));
    try t.expectEqualStrings("acbd", order(p));
    try t.expectEqual(2, p.cursor);
    _ = p.update("up");
    _ = p.update("tab"); // unticks c
    try t.expectEqual(0, p.ticked.len);
    try t.expectEqualStrings("abcd", order(p));
}

test "space types while searching, tab still ticks" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti("a", &.{}, "main", "");
    _ = p.update("/");
    _ = p.update("d");
    _ = p.update("e");
    _ = p.update("l");
    try t.expectEqualStrings("d", order(p));
    _ = p.update("tab");
    try t.expect(p.isTicked("d"));
    _ = p.update("space");
    try t.expectEqualStrings("del ", p.query);
    try t.expect(p.isTicked("d"));
}

test "enter makes the main pick and drops it from the extras" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti("a", &.{ "b", "c" }, "main", "");
    try t.expectEqualStrings("abcd", order(p));
    _ = p.update("down"); // b
    const sel = p.update("enter").?;
    try t.expectEqualStrings("b", p.items[sel].key);
    try t.expectEqualStrings("b", p.main);
    try t.expectEqual(1, p.ticked.len);
    try t.expectEqualStrings("c", p.ticked[0]);
}

test "a picker copy does not share ticks" {
    const e = h.Env.init();
    defer e.deinit();
    var p = model.Picker.init(items(), false);
    p.setMulti("a", &.{}, "main", "");
    const before = p;
    _ = p.update("down");
    _ = p.update("tab");
    try t.expectEqual(0, before.ticked.len);
    try t.expectEqual(1, p.ticked.len);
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
    try t.expectEqualStrings("", m.picks.get("keyboard-extra"));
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
    try t.expectEqualStrings("keyboard", m.cur().key);
    try t.expectEqual(1, m.kb_stage);
    try t.expectEqualStrings("us", m.picks.get("keyboard"));
    try t.expectEqualStrings("de", m.picks.get("keyboard-extra"));
    try t.expectEqualStrings("grp:win_space_toggle", m.pick.items[0].key);

    // esc returns to the layouts with the ticks restored.
    _ = press(&m, &.{"esc"});
    try t.expectEqualStrings("keyboard", m.cur().key);
    try t.expectEqual(0, m.kb_stage);
    try t.expect(m.pick.isTicked("de"));

    _ = press(&m, &.{ "enter", "3" }); // Ctrl+Shift by number
    try t.expectEqualStrings("locale", m.cur().key);
    try t.expectEqualStrings("grp:ctrl_shift_toggle", m.xkbOptions());
    const env = m.installEnv();
    try t.expectEqualStrings("us", h.envValue(env, "VOID_KEYMAP").?);
    try t.expectEqualStrings("us,de", h.envValue(env, "VOID_XKB_LAYOUT").?);
    try t.expectEqualStrings(",", h.envValue(env, "VOID_XKB_VARIANT").?);
    try t.expectEqualStrings("grp:ctrl_shift_toggle", h.envValue(env, "VOID_XKB_OPTIONS").?);

    // Back on the keyboard step, the switch list opens on the saved choice.
    m.back();
    try t.expectEqualStrings("keyboard", m.cur().key);
    _ = press(&m, &.{"enter"});
    try t.expectEqual(2, m.pick.cursor);
}

test "keymaps with the same XKB layout count once" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    var m = h.withPicks(&.{ .{ "keyboard", "us" }, .{ "keyboard-extra", "us-acentos dvorak" } });
    // us-acentos has no known XKB variant here, so it is plain us again.
    const x = m.xkbLayouts();
    try t.expectEqual(2, x.len);
    try t.expectEqualStrings("dvorak", x[1].variant);
    m.picks.put("keyboard-extra", "us-acentos");
    try t.expectEqual(1, m.xkbLayouts().len);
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
    const env = m.installEnv();
    try t.expectEqualStrings("de_DE.UTF-8", h.envValue(env, "VOID_LOCALE").?);
    try t.expectEqualStrings("en_GB.UTF-8 fr_FR.UTF-8", h.envValue(env, "VOID_EXTRA_LOCALES").?);

    // Coming back shows them ticked, main first.
    m.back();
    try t.expectEqualStrings("de_DE.UTF-8", m.pick.items[m.pick.matches.items[0]].key);
    try t.expect(m.pick.isTicked("en_GB.UTF-8") and m.pick.isTicked("fr_FR.UTF-8"));
}

test "nothing ticked sends empty extras" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    const m = h.withPicks(&.{.{ "disk", "whole" }});
    const env = m.installEnv();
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
    _ = press(&m, &.{ "tab", "down", "down", "enter" });
    try t.expectEqual(1, m.kb_stage);
    try t.expectEqualStrings("de", m.picks.get("keyboard"));
    try t.expectEqualStrings("us", m.picks.get("keyboard-extra"));
    try t.expect(press(&m, &.{"enter"}) == .quit);
    try t.expectEqualStrings("de\nde\n\nus\ngrp:win_space_toggle\n", app.readFile(app.paths.xkb_file).?);

    // The relaunched wizard starts at the locale with everything restored.
    e.setenv("VOID_KB_PRESET", "de");
    const p = system.kbPreset("de").?;
    try t.expectEqualStrings("us", p.extras);
    try t.expectEqualStrings("grp:win_space_toggle", p.option);
    try t.expect(system.kbPreset("fr") == null); // another keymap's file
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
    const foot = h.stripSgr(m.footer());
    try t.expect(ui.dw(std.mem.trim(u8, foot, " \n")) <= 80);
    try h.expectContains(foot, "tab keep");
    try h.expectContains(foot, "q quit");
    // The status line under the list is cut to the card, never wrapped.
    for (ui.splitLines(h.stripSgr(m.pick.view(40, 0)))) |l| try t.expect(ui.dw(l) <= 40);
}
