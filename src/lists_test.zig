// The picker lists read from files, against fixture trees: keymaps, XKB rules,
// time zones and locales, each with its command fallback.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const lists = @import("lists.zig");
const xkb = @import("xkb.zig");
const model = @import("model.zig");
const h = @import("testing.zig");

/// Answers the fallback commands, so no test depends on the host's tools.
fn tools(argv: []const []const u8) app.Output {
    const cmd = std.mem.join(app.arena, " ", argv) catch app.oom();
    const replies = [_]h.KV{
        .{ "localectl list-keymaps", "de\nus\n" },
        .{ "localectl list-x11-keymap-layouts", "us\nse\n" },
        .{ "localectl list-x11-keymap-variants se", "nodeadkeys\n" },
        .{ "timedatectl list-timezones", "Europe/Oslo\nUTC\n" },
        .{ "locale -a", "C\nnb_NO.utf8\n" },
    };
    for (replies) |r| if (std.mem.eql(u8, r[0], cmd)) return .{ .ok = true, .stdout = r[1] };
    return .{ .ok = false, .stdout = "" };
}

fn noTools(_: []const []const u8) app.Output {
    return .{ .ok = false, .stdout = "" };
}

/// Writes each file below the scratch directory and returns the path of `root`.
fn tree(e: h.Env, root: []const u8, files: []const h.KV) []const u8 {
    const base = app.join(&.{ e.dir, "/", root });
    std.Io.Dir.cwd().createDirPath(t.io, base) catch @panic("fixture directory");
    for (files) |f| {
        const path = app.join(&.{ base, "/", f[0] });
        std.Io.Dir.cwd().createDirPath(t.io, std.fs.path.dirname(path).?) catch @panic("fixture directory");
        std.Io.Dir.cwd().writeFile(t.io, .{ .sub_path = path, .data = f[1] }) catch @panic("fixture file");
    }
    return base;
}

fn link(base: []const u8, target: []const u8, name: []const u8) !void {
    try std.Io.Dir.cwd().symLink(t.io, target, app.join(&.{ base, "/", name }), .{});
}

fn expectKeys(want: []const []const u8, got: []const model.Item) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g.key);
}

test "keymaps are read from the kbd tree" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = tools;
    defer app.runner = real;
    app.paths.keymaps = tree(e, "keymaps", &.{
        .{ "i386/qwerty/us.map.gz", "" },
        .{ "i386/qwerty/br-abnt2.map.gz", "" },
        .{ "i386/qwertz/de.map.gz", "" },
        .{ "mac/all/de.map.gz", "" }, // same name twice
        .{ "i386/include/euro.map.gz", "" },
        .{ "include/compose.map.gz", "" },
        .{ "i386/qwerty/README", "" },
        .{ "i386/qwerty/.map.gz", "" },
    });
    try link(app.paths.keymaps, "i386/qwerty/us.map.gz", "alias.map.gz");
    const got = lists.sysKeymaps();
    // Promoted defaults lead, the rest stay sorted.
    try expectKeys(&.{ "us", "de", "alias", "br-abnt2" }, got);
    try t.expectEqualStrings("US (QWERTY)", got[0].label);
    try t.expectEqualStrings("br-abnt2", got[3].label);
}

test "XKB layouts and variants come from the rules list" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = noTools;
    defer app.runner = real;
    const dir = tree(e, "xkb", &.{.{
        "base.lst",
        \\! model
        \\  pc105           Generic 105-key PC
        \\
        \\! layout
        \\  us              English (US)
        \\  de              German
        \\
        \\! variant
        \\  dvorak          us: English (Dvorak)
        \\  nodeadkeys      de: German (no dead keys)
        \\
        \\! option
        \\  grp             Switching to another layout
        \\  grp:alt_shift_toggle Alt+Shift
        \\
    }});
    app.paths.xkb_rules = app.join(&.{ dir, "/base.lst" });
    const cases = [_][3][]const u8{
        .{ "de-nodeadkeys", "de", "nodeadkeys" },
        .{ "de-dvorak", "de", "" }, // a variant of another layout
        .{ "us-dvorak", "us", "dvorak" },
        .{ "pc105", "us", "" }, // a model, not a layout
        .{ "grp", "us", "" },
    };
    for (cases) |c| {
        const x = xkb.xkbFromKeymap(c[0]);
        try t.expectEqualStrings(c[1], x.layout);
        try t.expectEqualStrings(c[2], x.variant);
    }
}

test "time zones are read from the zone database" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = tools;
    defer app.runner = real;
    const zone = "TZif2 data";
    app.paths.zoneinfo = tree(e, "zoneinfo", &.{
        .{ "UTC", zone },
        .{ "Europe/London", zone },
        .{ "America/Argentina/Salta", zone },
        .{ "Etc/GMT+3", zone },
        .{ "posix/Europe/London", zone },
        .{ "right/Europe/London", zone },
        .{ "posixrules", zone },
        .{ "localtime", zone },
        .{ "Factory", zone },
        .{ "zone.tab", "# country codes\n" },
        .{ "tzdata.zi", "TZ" },
    });
    try link(app.paths.zoneinfo, "Europe/London", "GB");
    try link(app.paths.zoneinfo, "Europe", "Europa"); // a directory link
    const got = lists.sysTimezones();
    try expectKeys(&.{ "UTC", "auto", "America/Argentina/Salta", "Etc/GMT+3", "Europe/London", "GB", "Etc/GMT+3" }, got);
    try t.expectEqualStrings("UTC-3", got[got.len - 1].label);
}

test "locales are read from SUPPORTED, then libc-locales" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = tools;
    defer app.runner = real;
    const dir = tree(e, "locales", &.{
        .{ "SUPPORTED", "de_DE.UTF-8 UTF-8\nde_DE ISO-8859-1\nen_US.UTF-8 UTF-8\naa_ER UTF-8\n" },
        .{
            "libc-locales",
            \\# This file names the list of locales to be built.
            \\# Uncomment the UTF-8 ones.
            \\#fr_FR.UTF-8 UTF-8
            \\#fr_FR ISO-8859-1
            \\en_US.UTF-8 UTF-8
            \\
        },
    });
    app.paths.libc_locales = app.join(&.{ dir, "/libc-locales" });
    try expectKeys(&.{ "en_US.UTF-8", "fr_FR.UTF-8" }, lists.sysLocales());
    app.paths.locales_supported = app.join(&.{ dir, "/SUPPORTED" });
    try expectKeys(&.{ "en_US.UTF-8", "de_DE.UTF-8", "aa_ER" }, lists.sysLocales());
}

test "missing or empty list files fall back to the system tools" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = tools;
    defer app.runner = real;
    // First nothing at all, then trees and files with nothing usable in them.
    for (0..2) |round| {
        xkb.xkb_rules = null;
        xkb.xkb_layouts = null;
        xkb.xkb_variants = .empty;
        if (round == 1) {
            const dir = tree(e, "empty", &.{.{ "file", "" }});
            app.paths.keymaps = dir;
            app.paths.zoneinfo = dir;
            app.paths.xkb_rules = app.join(&.{ dir, "/file" });
            app.paths.locales_supported = app.paths.xkb_rules;
        } else {
            app.paths.zoneinfo = "/nonexistent";
        }
        try expectKeys(&.{ "us", "de" }, lists.sysKeymaps());
        try expectKeys(&.{ "UTC", "auto", "Europe/Oslo" }, lists.sysTimezones());
        try expectKeys(&.{"nb_NO.UTF-8"}, lists.sysLocales());
        try t.expectEqualStrings("nodeadkeys", xkb.xkbFromKeymap("se-nodeadkeys").variant);
    }
    app.runner = noTools;
    try t.expectEqual(0, lists.sysKeymaps().len);
    try t.expectEqual(0, lists.sysTimezones().len);
    try t.expectEqual(0, lists.sysLocales().len);
}
