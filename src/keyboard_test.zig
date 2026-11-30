const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const lists = @import("lists.zig");
const xkb = @import("xkb.zig");
const model = @import("model.zig");
const h = @import("testing.zig");

test "XKB from console keymap" {
    const e = h.Env.init();
    defer e.deinit();
    // Seed the probe caches so variants are the same on every machine.
    xkb.xkb_layouts = .{ .known = &.{ "de", "fr", "gb", "it", "tr", "us" } };
    const variants = [_]xkb.XkbList{
        .{ .name = "de", .known = null },
        .{ .name = "fr", .known = &.{"bepo"} },
        .{ .name = "gb", .known = &.{ "colemak", "dvorak" } },
        .{ .name = "it", .known = null },
        .{ .name = "tr", .known = null },
        .{ .name = "us", .known = &.{ "colemak", "dvorak", "dvorak-l", "dvorak-r", "dvp", "workman" } },
    };
    for (variants) |v| app.append(xkb.XkbList, &xkb.xkb_variants, v);
    const cases = [_][3][]const u8{
        .{ "dvorak", "us", "dvorak" },              .{ "colemak", "us", "colemak" },
        .{ "ANSI-dvorak", "us", "dvorak" },         .{ "dvorak-programmer", "us", "dvp" },
        .{ "dvorak-l", "us", "dvorak-l" },          .{ "dvorak-r", "us", "dvorak-r" },
        .{ "dvorak-uk", "gb", "dvorak" },           .{ "fr-bepo", "fr", "bepo" },
        .{ "fr-bepo-latin9", "fr", "bepo_latin9" }, .{ "us-workman", "us", "workman" },
        .{ "uk-colemak", "gb", "colemak" },         .{ "it", "it", "" },
        .{ "de-latin1", "de", "" },                 .{ "fr-latin1", "fr", "" },
        .{ "uk", "gb", "" },                        .{ "trq", "tr", "" },
        .{ "trf", "tr", "" },                       .{ "us", "us", "" },
        .{ "", "us", "" },
    };
    for (cases) |c| {
        const x = xkb.xkbFromKeymap(c[0]);
        try t.expectEqualStrings(c[1], x.layout);
        try t.expectEqualStrings(c[2], x.variant);
    }
}

test "keymap relaunch" {
    const e = h.Env.init();
    defer e.deinit();
    app.paths.xkb_file = app.join(&.{ e.dir, "/void-xkb" });

    e.setenv("VOID_SESSION", "console");
    e.setenv("VOID_XKB", "");
    try t.expect(!xkb.keymapRelaunch("it", &.{}, ""));
    try t.expect(!app.exists(app.paths.xkb_file));

    e.setenv("VOID_SESSION", "graphical");
    e.setenv("XKB_DEFAULT_VARIANT", "");
    try t.expect(xkb.keymapRelaunch("it", &.{}, ""));
    try t.expectEqualStrings("it\nit\n\n\n\n", app.readFile(app.paths.xkb_file).?);

    e.setenv("VOID_XKB", "it"); // already active
    try t.expect(!xkb.keymapRelaunch("it", &.{}, ""));

    e.setenv("VOID_XKB", "us");
    try t.expect(xkb.keymapRelaunch("dvorak", &.{}, "")); // variant-only change
    try t.expectEqualStrings("dvorak\nus\ndvorak\n\n\n", app.readFile(app.paths.xkb_file).?);

    e.setenv("XKB_DEFAULT_VARIANT", "dvorak");
    try t.expect(!xkb.keymapRelaunch("dvorak", &.{}, ""));

    e.setenv("XKB_DEFAULT_VARIANT", "");
    e.setenv("VOID_XKB", ""); // cage default us, us pick
    try t.expect(!xkb.keymapRelaunch("us", &.{}, ""));
}

test "steps omit the keyboard on a preset" {
    const e = h.Env.init();
    defer e.deinit();
    e.setenv("VOID_KB_PRESET", "");
    const full = model.steps();
    try t.expectEqualStrings("keyboard", full[0].key);

    e.setenv("VOID_KB_PRESET", "it");
    const s = model.steps();
    try t.expectEqualStrings(model.pickKey(.switch_key), s[0].key);
    try t.expectEqualStrings("locale", s[1].key);
    try t.expectEqual(full.len - 1, s.len);
    try t.expectEqual(model.stepIndex(s, .hostname).? + 1, model.stepIndex(s, .administrator).?);
}

test "keyboard country locales are promoted" {
    const e = h.Env.init();
    defer e.deinit();
    const keys = [_][]const u8{ "en_US.UTF-8", "be_BY.UTF-8", "ru_RU.UTF-8", "fr_BE.UTF-8", "nl_BE.UTF-8" };
    var items: [keys.len]model.Item = undefined;
    for (keys, &items) |k, *it| it.* = .{ .key = k, .label = k };
    // A Belgian keyboard puts the Belgian locales above Belarusian be_BY.
    const got = lists.promoteKbLocales(&items, "be-latin1");
    try t.expectEqualStrings("fr_BE.UTF-8", got[0].key);
    try t.expectEqualStrings("nl_BE.UTF-8", got[1].key);
    // A us keyboard has nothing to disambiguate.
    try t.expectEqualStrings("en_US.UTF-8", lists.promoteKbLocales(&items, "us")[0].key);
}

test "locale territory" {
    const e = h.Env.init();
    defer e.deinit();
    const cases = [_]h.KV{
        .{ "fr_BE.UTF-8", "BE" }, .{ "be_BY.UTF-8", "BY" }, .{ "en_US.UTF-8", "US" },
        .{ "pt_BR", "BR" },       .{ "C", "" },             .{ "C.UTF-8", "" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], lists.localeTerritory(c[0]));
}
