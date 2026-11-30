// Walks the wizard from the intro screen the way a user does: keys in, screen
// text out. These pin down behaviour from outside the steps, so they only look
// at the frame, the picks, the current step and the backend environment.
const std = @import("std");
const t = std.testing;
const install = @import("install.zig");
const update = @import("update.zig");
const views = @import("views.zig");
const h = @import("testing.zig");
const Model = h.Model;

const Stop = struct {
    key: []const u8,
    title: []const u8,
    /// Keys that finish the step with its ordinary answer.
    keys: []const []const u8 = &.{"enter"},
    /// Typed after `keys`, each followed by enter.
    text: []const []const u8 = &.{},
};

const password = "secret pw";

/// Every step of a guided install, in order, with two keyboard layouts.
const guided = [_]Stop{
    // Tick the second layout, which floats to the top and leaves the cursor on
    // the first, then pick that as the main one.
    .{ .key = "keyboard", .title = "Keyboard layout", .keys = &.{ "down", "tab", "enter" } },
    .{ .key = "keyboard-switch", .title = "Layout switch key" },
    .{ .key = "locale", .title = "System locale" },
    .{ .key = "fonts", .title = "Fonts" },
    .{ .key = "timezone", .title = "Time zone" },
    .{ .key = "network", .title = "Network" },
    .{ .key = "hardware", .title = "Hardware" },
    .{ .key = "diskpick", .title = "Target disk" },
    // A blank disk lists the whole disk first.
    .{ .key = "disk", .title = "Where to install", .keys = &.{"1"} },
    .{ .key = "partitions", .title = "Disk layout", .keys = &.{"tab"} },
    .{ .key = "hostname", .title = "Hostname" },
    // The username starts filled in; then no full name, and the password twice.
    .{ .key = "administrator", .title = "Administrator account", .keys = &.{ "enter", "enter" }, .text = &.{ password, password } },
    .{ .key = "root-account", .title = "Root account" },
    .{ .key = "other-people", .title = "Other people" },
    .{ .key = "encryption", .title = "Disk encryption" },
};

/// Presses through the intro and welcome screens to the first step.
fn start(m: *Model) !void {
    const welcome = h.drive(m, &.{ "x", "x" });
    try t.expectEqual(.welcome, m.state);
    try t.expect(welcome.len > 0);
    _ = h.drive(m, &.{"enter"});
    try t.expectEqual(.wizard, m.state);
}

/// Checks that the wizard shows `stop`.
fn expectStop(m: *Model, key: []const u8, title: []const u8) !void {
    try t.expectEqualStrings(key, m.cur().key);
    try h.expectContains(h.drive(m, &.{}), title);
}

fn answer(m: *Model, stop: Stop) void {
    _ = h.drive(m, stop.keys);
    for (stop.text) |text| {
        _ = h.typeText(m, text);
        _ = h.drive(m, &.{"enter"});
    }
}

/// Answers each stop until the wizard reaches the step `key`.
fn walk(m: *Model, stops: []const Stop, key: []const u8) !void {
    for (stops) |stop| {
        if (std.mem.eql(u8, m.cur().key, key)) return;
        try expectStop(m, stop.key, stop.title);
        answer(m, stop);
    }
    try t.expectEqualStrings(key, m.cur().key);
}

fn bootTo(e: h.Env, key: []const u8) !Model {
    var m = e.boot();
    try start(&m);
    try walk(&m, &guided, key);
    return m;
}

/// An ESP and a Linux root on /dev/vda.
const two_partitions =
    "NAME=\"/dev/vda1\" TYPE=\"part\" SIZE=\"536870912\" FSTYPE=\"vfat\" PARTTYPE=\"c12a7328-f81f-11d2-ba4b-00a0c93ec93b\" PARTLABEL=\"\"\n" ++
    "NAME=\"/dev/vda2\" TYPE=\"part\" SIZE=\"68719476736\" FSTYPE=\"ext4\" PARTTYPE=\"0fc63daf-8483-4772-8e79-3d69d8477de4\" PARTLABEL=\"linux\"";

fn expectEnv(m: *const Model, want: []const []const u8) !void {
    const env = install.installEnvChecked(m);
    try t.expect(env.err == null);
    for (want) |line| {
        if (!h.envHas(env.env, line)) {
            std.debug.print("missing from the environment: {s}\n", .{line});
            return error.MissingEnv;
        }
    }
}

test "flow: whole disk from the intro to the install" {
    const e = h.Env.init();
    defer e.deinit();
    var m = try bootTo(e, "review");
    const review = h.drive(&m, &.{});
    for ([_][]const u8{
        "Review, then confirm to install", "this writes the layout below to /dev/vda",
        "keyboard",                        "languages  en_US.UTF-8",
        "time zone  UTC",                  "network    connected",
        "firmware   UEFI",                 "disk       /dev/vda",
        "hostname   void",                 "admin      you",
        "root       locked",               "people     none",
        "encryption none",
    }) |text| try h.expectContains(review, text);

    _ = h.drive(&m, &.{ "y", "enter" });
    // A blank disk needs no typed ERASE.
    try t.expectEqual(.install, m.state);
    try expectEnv(&m, &.{
        "VOID_DISK=/dev/vda",      "VOID_STRATEGY=whole",
        "VOID_HOSTNAME=void",      "VOID_KEYMAP=us",
        "VOID_XKB_LAYOUT=us,gb",   "VOID_XKB_OPTIONS=grp:win_space_toggle",
        "VOID_LOCALE=en_US.UTF-8", "VOID_TIMEZONE=UTC",
        "VOID_ONLINE=1",           "VOID_ESP_GIB=1",
        "VOID_SWAP_GIB=16",        "VOID_ESP_MODE=auto",
    });
}

test "flow: a populated disk needs the typed ERASE" {
    const e = h.Env.init();
    defer e.deinit();
    var m = e.boot();
    h.machine.parts = two_partitions;
    try start(&m);
    try walk(&m, &guided, "disk");
    // Alongside leads on a populated disk; the whole disk is second.
    _ = h.drive(&m, &.{"2"});
    try walk(&m, guided[9..], "review");

    const prompt = h.drive(&m, &.{ "y", "enter" });
    try t.expectEqual(.wizard, m.state);
    try h.expectContains(prompt, "ERASE");
    _ = h.typeText(&m, "nope");
    _ = h.drive(&m, &.{"enter"});
    try t.expectEqual(.wizard, m.state);
    _ = h.drive(&m, &.{ "backspace", "backspace", "backspace", "backspace" });
    _ = h.typeText(&m, "erase");
    _ = h.drive(&m, &.{"enter"});
    try t.expectEqual(.install, m.state);
    try expectEnv(&m, &.{ "VOID_STRATEGY=whole", "VOID_WIPE_CONFIRMED=1" });
}

test "flow: one keyboard layout skips the switch key" {
    const e = h.Env.init();
    defer e.deinit();
    var m = e.boot();
    try start(&m);
    _ = h.drive(&m, &.{"enter"});
    try expectStop(&m, "locale", "System locale");
    _ = h.drive(&m, &.{"esc"});
    try expectStop(&m, "keyboard", "Keyboard layout");
}

test "flow: alongside keeps the disk and installs into the free region" {
    const e = h.Env.init();
    defer e.deinit();
    var m = e.boot();
    h.machine.parts = two_partitions;
    e.stubBackend(
        \\esp_kind linux
        \\esp_count 1
        \\esp_free_kib 100000
        \\region 2048 125831168 61440
        \\verdict ok
    );
    try start(&m);
    try walk(&m, &guided, "disk");
    try h.expectContains(h.drive(&m, &.{}), "Install alongside");
    _ = h.drive(&m, &.{"1"});
    try walk(&m, guided[9..], "review");
    try t.expectEqualStrings("alongside", m.picks.get("disk"));
    _ = h.drive(&m, &.{ "y", "enter" });
    try t.expectEqual(.install, m.state);
    try expectEnv(&m, &.{
        "VOID_STRATEGY=alongside", "VOID_ESP_MODE=shared",
        "VOID_REGION_START=2048",  "VOID_REGION_END=125831168",
    });
    try t.expect(h.envValue(install.installEnv(&m), "VOID_WIPE_CONFIRMED") == null);
}

test "flow: custom partitions are picked, then reviewed and erased" {
    const e = h.Env.init();
    defer e.deinit();
    var m = e.boot();
    h.machine.parts = two_partitions;
    try start(&m);
    try walk(&m, &guided, "disk");
    _ = h.drive(&m, &.{"3"});
    try expectStop(&m, "custom", "Custom partition");

    // Tab does nothing until both partitions are chosen.
    try h.expectContains(h.drive(&m, &.{"tab"}), "Choose the EFI partition.");
    try t.expectEqualStrings("custom", m.cur().key);
    try h.expectContains(h.drive(&m, &.{ "down", "enter" }), "EFI partition (mounted at /boot/efi):");
    // The EFI choice moves on to Format; the root row is the one below it.
    _ = h.drive(&m, &.{"enter"});
    try h.expectContains(h.drive(&m, &.{ "down", "enter" }), "Root partition (will be erased, Btrfs):");
    try h.expectContains(h.drive(&m, &.{ "down", "enter" }), "ready, press tab to continue");
    _ = h.drive(&m, &.{"tab"});

    // The guided layout step is skipped.
    try walk(&m, guided[10..], "review");
    const review = h.drive(&m, &.{});
    try h.expectContains(review, "/dev/vda1");
    try h.expectContains(review, "/dev/vda2");
    _ = h.drive(&m, &.{ "y", "enter" });
    _ = h.typeText(&m, "ERASE");
    _ = h.drive(&m, &.{"enter"});
    try t.expectEqual(.install, m.state);
    try expectEnv(&m, &.{
        "VOID_STRATEGY=custom",  "VOID_EFI_PART=/dev/vda1",
        "VOID_EFI_FORMAT=0",     "VOID_ROOT_PART=/dev/vda2",
        "VOID_WIPE_CONFIRMED=1",
    });
}

test "flow: esc walks back from Review to the first step" {
    const e = h.Env.init();
    defer e.deinit();
    var m = try bootTo(e, "review");
    var i = guided.len;
    while (i > 0) {
        i -= 1;
        _ = h.drive(&m, &.{"esc"});
        try expectStop(&m, guided[i].key, guided[i].title);
    }
    _ = h.drive(&m, &.{"esc"});
    try expectStop(&m, "keyboard", "Keyboard layout");
}

test "flow: each Review row opens its step" {
    const e = h.Env.init();
    defer e.deinit();
    // Every step of a guided install has a row, in flow order except the disk
    // layout, which comes last.
    const rows = guided[0..9] ++ guided[10..] ++ guided[9..10];
    for (rows, 0..) |stop, row| {
        var m = try bootTo(e, "review");
        for (0..row) |_| _ = h.drive(&m, &.{"down"});
        _ = h.drive(&m, &.{"enter"});
        try expectStop(&m, stop.key, stop.title);
    }
}

test "flow: ? and q are typed into text fields, and work elsewhere" {
    const e = h.Env.init();
    defer e.deinit();
    var m = e.boot();
    try start(&m);

    // A list search takes both.
    _ = h.drive(&m, &.{ "/", "q", "?" });
    try t.expect(!m.help);
    try h.expectContains(h.drive(&m, &.{}), "q?");
    _ = h.drive(&m, &.{"esc"});
    _ = h.drive(&m, &.{"?"});
    try t.expect(m.help);
    _ = h.drive(&m, &.{"esc"});
    try t.expect(!m.help);
    try t.expectEqual(.quit, update.update(&m, .{ .key = "q" }));

    try walk(&m, &guided, "hostname");
    try h.expectContains(h.drive(&m, &.{ "q", "?" }), "q?");
    try t.expect(!m.help);
    try t.expectEqualStrings("hostname", m.cur().key);
}

test "flow: an invalid hostname is refused" {
    const e = h.Env.init();
    defer e.deinit();
    var m = try bootTo(e, "hostname");
    _ = h.typeText(&m, "-bad");
    const frame = h.drive(&m, &.{"enter"});
    try h.expectContains(frame, "no leading or trailing dash");
    try t.expectEqualStrings("hostname", m.cur().key);
    _ = h.drive(&m, &.{ "backspace", "backspace", "backspace", "backspace" });
    _ = h.typeText(&m, "box");
    _ = h.drive(&m, &.{"enter"});
    try t.expectEqualStrings("administrator", m.cur().key);
    try t.expectEqualStrings("box", m.picks.get("hostname"));
}

test "flow: encryption asks for the passphrase twice" {
    const e = h.Env.init();
    defer e.deinit();
    var m = try bootTo(e, "encryption");
    _ = h.drive(&m, &.{ "y", "enter" });
    try h.expectContains(h.drive(&m, &.{"enter"}), "passphrase cannot be empty");
    // q is part of the passphrase here.
    _ = h.typeText(&m, "q one");
    _ = h.drive(&m, &.{"enter"});
    _ = h.typeText(&m, "other");
    try h.expectContains(h.drive(&m, &.{"enter"}), "did not match, try again");
    for (0..2) |_| {
        _ = h.typeText(&m, "q one");
        _ = h.drive(&m, &.{"enter"});
    }
    try t.expectEqualStrings("review", m.cur().key);
    try h.expectContains(h.drive(&m, &.{}), "encryption LUKS");
    // The rail shows the choice beside the done step too.
    try h.expectContains(h.stripSgr(views.rail(&m)), "encryption LUKS");
    try expectEnv(&m, &.{ "VOID_ENCRYPT=1", "VOID_LUKS_PASSPHRASE=q one" });
}

test "flow: a root password and another person reach Review" {
    const e = h.Env.init();
    defer e.deinit();
    var m = try bootTo(e, "root-account");
    _ = h.drive(&m, &.{ "2", "enter" });
    for (0..2) |_| {
        _ = h.typeText(&m, "rootpw");
        _ = h.drive(&m, &.{"enter"});
    }
    try expectStop(&m, "other-people", "Other people");

    _ = h.drive(&m, &.{"a"});
    // As recorded today: h and l pick the role even in the name field, so the
    // "l" of "alex" never arrives.
    _ = h.typeText(&m, "alex");
    try h.expectContains(h.drive(&m, &.{}), "aex");
    _ = h.drive(&m, &.{ "enter", "enter" }); // name, then the standard role
    for (0..2) |_| {
        _ = h.typeText(&m, "alexpw");
        _ = h.drive(&m, &.{"enter"});
    }
    try h.expectContains(h.drive(&m, &.{}), "aex  Standard");
    // The cursor rests on "add another"; continue is below it.
    _ = h.drive(&m, &.{ "down", "enter" });
    try walk(&m, guided[14..], "review");

    const review = h.drive(&m, &.{});
    try h.expectContains(review, "aex");
    try t.expect(!h.contains(review, "root       locked"));
}

test "flow: offline, a wrong Wi-Fi passphrase stays and a right one moves on" {
    const e = h.Env.init();
    defer e.deinit();
    var m = e.boot();
    h.machine.online = false;
    try start(&m);
    try walk(&m, &guided, "network");
    try h.expectContains(h.drive(&m, &.{}), "HomeNet");
    _ = h.drive(&m, &.{"enter"});
    _ = h.typeText(&m, h.wrong_passphrase);
    try h.expectContains(h.drive(&m, &.{"enter"}), "could not connect");
    try t.expectEqualStrings("network", m.cur().key);
    _ = h.typeText(&m, "q right");
    _ = h.drive(&m, &.{"enter"});
    try expectStop(&m, "hardware", "Hardware");
    try t.expectEqualStrings("wifi", m.picks.get("network"));
}
