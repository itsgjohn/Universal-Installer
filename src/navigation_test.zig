// Ports of navigation_test.go and pickcommit_test.go: moving between steps and
// committing a picker choice through onKey.
const std = @import("std");
const t = std.testing;
const model = @import("model.zig");
const update = @import("update.zig");
const h = @import("testing.zig");
const Model = h.Model;

fn wizardAt(key: []const u8) Model {
    var m: Model = .{ .state = .wizard, .flow = model.steps() };
    h.atStep(&m, key);
    m.loadStep();
    return m;
}

// esc walks back out of text entry, including the multi-field administrator
// screen; text entry bypasses the global esc handler.
test "esc goes back from text steps" {
    const e = h.Env.init();
    defer e.deinit();
    for ([_][]const u8{ "hostname", "administrator" }) |key| {
        var m = wizardAt(key);
        try t.expect(m.idx > 0);
        if (std.mem.eql(u8, key, "hostname")) m.screens.hostname.input = "typed" else m.accounts.admin_name = "typed";
        const before = m.idx;
        _ = update.onKey(&m, "esc");
        try t.expect(m.idx < before);
        try t.expect(m.stepActive(m.idx));
    }
}

test "esc from the strategy returns to the disk pick" {
    const e = h.Env.init();
    defer e.deinit();
    var m = Model.init();
    m.state = .wizard;
    h.atStep(&m, "disk");
    m.loadStep();
    _ = update.onKey(&m, "esc");
    try t.expectEqualStrings("diskpick", m.cur().key);
}

// A printable key on a text step edits the field, it does not navigate.
test "an input step still types" {
    const e = h.Env.init();
    defer e.deinit();
    var m = wizardAt("hostname");
    const before = m.idx;
    _ = update.onKey(&m, "a");
    try t.expectEqual(before, m.idx);
    try t.expectEqualStrings("a", m.screens.hostname.input);
}

// Returning to a text step shows what was entered before.
test "an input step restores its value on back" {
    const e = h.Env.init();
    defer e.deinit();
    var m: Model = .{ .state = .wizard, .flow = model.steps() };
    m.picks.put("hostname", "box");
    h.atStep(&m, "hostname");
    m.loadStep();
    try t.expectEqualStrings("box", m.screens.hostname.input);
}

// pickcommit_test.go. loadStep swaps the per-disk strategies into the picker
// only; the commit must come from the list the user actually saw.
test "select commits the displayed item" {
    const e = h.Env.init();
    defer e.deinit();
    var m = Model.init();
    m.state = .wizard;
    m.w = 112;
    m.h = 42;
    m.enter_pos = 1;
    h.atStep(&m, "disk");
    const swapped = model.diskStrategiesFor(.{
        .parts = &.{ .{ .dev = "/dev/vda1" }, .{ .dev = "/dev/vda2" } },
        .gpt = true,
        .esp_kind = "void",
        .probe_verdict = "ok",
    });
    try t.expect(swapped.len >= 2);
    try t.expectEqualStrings("alongside", swapped[0].key);
    m.screens.disk.pick = model.Picker.init(swapped, true);
    _ = update.onKey(&m, "enter");
    try t.expectEqualStrings("alongside", m.picks.get("disk"));
}

test "a strategy number commits the displayed choice" {
    const e = h.Env.init();
    defer e.deinit();
    var m = Model.init();
    m.state = .wizard;
    m.w = 112;
    m.h = 42;
    m.enter_pos = 1;
    h.atStep(&m, "disk");
    m.screens.disk.pick = model.Picker.init(model.diskStrategiesFor(.{}), true);
    _ = update.onKey(&m, "2");
    try t.expectEqualStrings("custom", m.picks.get("disk"));
    try t.expectEqualStrings("custom", m.cur().key);
}
