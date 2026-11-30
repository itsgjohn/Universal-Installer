// Ports of layout_test.go. A live-ISO user cannot resize a kernel console, so
// whatever grid the installer is handed, every screen has to live in it.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const ui = @import("ui.zig");
const model = @import("model.zig");
const views = @import("views.zig");
const review = @import("screens/review.zig");
const alongside_test = @import("alongside_test.zig");
const h = @import("testing.zig");
const Model = h.Model;

/// A wizard screen at a grid: every pick filled in and a whole-disk erase,
/// matching the state in the original bug report.
fn wizardAt(key: []const u8, w: i64, hh: i64) Model {
    var m = alongside_test.reviewModel();
    m.state = .wizard;
    m.flow = model.steps();
    m.picks.put("disk", "whole");
    m.disk_dev = "/dev/nvme0n1";
    m.kept = &.{};
    m.disk_g = 240;
    m.w = w;
    m.h = hh;
    h.atStep(&m, key);
    m.loadStep();
    m.enter_pos = 1;
    return m;
}

// No screen may render outside its grid: that keeps the VT from wrapping a
// frame and shearing the layout.
test "a frame never exceeds the grid" {
    const e = h.Env.init();
    defer e.deinit();
    for (h.grid_sizes) |sz| {
        for (model.steps()) |s| {
            const m = wizardAt(s.key, sz[0], sz[1]);
            const box = views.frameBox(views.fittedFrame(&m));
            if (box.w > sz[0] or box.h > sz[1]) {
                std.debug.print("step {s} at {d}x{d} rendered {d}x{d}\n", .{ s.key, sz[0], sz[1], box.w, box.h });
                return error.TestUnexpectedResult;
            }
        }
    }
}

// Review decides whether a disk is erased and is the tallest screen: every grid
// must still show what is destroyed and the buttons that confirm it.
test "review keeps the critical content" {
    const e = h.Env.init();
    defer e.deinit();
    for (h.grid_sizes) |sz| {
        const got = h.stripSgr(views.fittedFrame(&wizardAt("review", sz[0], sz[1])));
        for ([_][]const u8{ "/dev/nvme0n1", "ERASE whole disk", "Yes", "No" }) |want| {
            h.expectContains(got, want) catch |err| {
                std.debug.print("at {d}x{d}\n", .{ sz[0], sz[1] });
                return err;
            };
        }
    }
}

// Wherever the cursor is, its row is on screen, along with what is destroyed.
test "review keeps the cursor row on every grid" {
    const e = h.Env.init();
    defer e.deinit();
    for (h.grid_sizes) |sz| {
        var m = wizardAt("review", sz[0], sz[1]);
        m.picks.putSel("keyboard", .{ .main = "us", .extras = &.{"de"} });
        m.accounts.people = &.{ .{ .name = "alex", .role = "admin" }, .{ .name = "jo", .role = "standard" } };
        for (review.targets(&m)) |id| {
            m.screens.review.sel = id;
            const got = h.stripSgr(views.fittedFrame(&m));
            var marked: usize = 0;
            var rows = std.mem.splitScalar(u8, got, '\n');
            while (rows.next()) |row| marked += @intFromBool(h.contains(row, "❯ "));
            const box = views.frameBox(views.fittedFrame(&m));
            if (marked != 1 or box.h > sz[1] or !h.contains(got, "/dev/nvme0n1") or
                !h.contains(got, "ERASE whole disk") or !h.contains(got, "Yes"))
            {
                std.debug.print("{t} at {d}x{d}:\n{s}\n", .{ id, sz[0], sz[1], got });
                return error.TestUnexpectedResult;
            }
        }
    }
}

fn hasRail(w: i64, hh: i64) bool {
    return h.contains(h.stripSgr(views.fittedFrame(&wizardAt("review", w, hh))), "install steps");
}

fn hasBanner(w: i64, hh: i64) bool {
    // The wordmark rows use a half block; the progress bar does not.
    return h.contains(views.fittedFrame(&wizardAt("review", w, hh)), "▀");
}

// Chrome is spent on the grid it fits: a merely short terminal keeps the rail
// (it costs columns, not rows); the block banner costs rows.
test "chrome matches the grid" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expect(hasRail(100, 30));
    try t.expect(hasRail(240, 67));
    try t.expect(!hasRail(60, 40));
    try t.expect(hasBanner(80, 44));
    try t.expect(!hasBanner(80, 24));
    try t.expect(!hasBanner(80, 30));
}

// fitBlock is the last line of defence: truncate to the box and drop rows from
// the end the caller can afford to lose.
test "fitBlock clamps both axes" {
    const e = h.Env.init();
    defer e.deinit();
    const in = "aaaaaaaa\nbbbbbbbb\ncccccccc\ndddddddd";
    try t.expectEqualStrings("aaa\nbbb", views.fitBlock(in, 3, 2, false));
    try t.expectEqualStrings("ccc\nddd", views.fitBlock(in, 3, 2, true));
    // h == 0 means width only.
    try t.expectEqual(3, std.mem.count(u8, views.fitBlock(in, 4, 0, false), "\n"));
    // A styled row is measured in cells, not bytes.
    try t.expectEqual(4, ui.dw(views.fitBlock(ui.fg(ui.c_red, "abcdefgh"), 4, 0, false)));
}

// boxLines pads short rows and truncates long ones, so one long row cannot
// widen a card past its budget.
test "boxLines pads and truncates" {
    const e = h.Env.init();
    defer e.deinit();
    const got = ui.splitLines(views.boxLines("ab\nabcdefgh", 4));
    try t.expectEqual(4, ui.dw(got[0]));
    try t.expectEqual(4, ui.dw(got[1]));
    try t.expect(std.mem.startsWith(u8, got[0], "ab"));
}

fn lower(s: []const u8) []const u8 {
    return std.ascii.allocLowerString(app.arena, s) catch app.oom();
}

// On a short grid the rail scrolls around the current step instead of pushing
// the card's title off.
test "a short grid scrolls the rail" {
    const e = h.Env.init();
    defer e.deinit();
    for ([_][2]i64{ .{ 80, 24 }, .{ 80, 25 }, .{ 100, 24 } }) |sz| {
        for ([_][]const u8{ "keyboard", "disk", "hostname", "administrator" }) |key| {
            const m = wizardAt(key, sz[0], sz[1]);
            const got = lower(h.stripSgr(views.fittedFrame(&m)));
            for ([_][]const u8{ m.cur().title, "install steps", key }) |want| {
                h.expectContains(got, lower(want)) catch |err| {
                    std.debug.print("{s} at {d}x{d}\n", .{ key, sz[0], sz[1] });
                    return err;
                };
            }
        }
    }
}

// Every step is either on screen or counted in a marker, and the current one is
// always on screen.
test "windowRail accounts for every step" {
    const e = h.Env.init();
    defer e.deinit();
    const steps = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" };
    for (0..steps.len) |cur| {
        const got = views.windowRail(&steps, @intCast(cur), 5);
        try t.expectEqual(5, got.len);
        var seen: usize = 0;
        var counted: usize = 0;
        var has_cur = false;
        for (got) |row| {
            const plain = h.stripSgr(row);
            if (std.mem.eql(u8, row, steps[cur])) has_cur = true;
            const up = std.mem.startsWith(u8, plain, "↑ ");
            if (!up and !std.mem.startsWith(u8, plain, "↓ ")) {
                seen += 1;
                continue;
            }
            const rest = plain["↑ ".len..];
            const end = std.mem.indexOfScalar(u8, rest, ' ') orelse return error.TestUnexpectedResult;
            try t.expectEqualStrings(" more", rest[end..]);
            counted += try std.fmt.parseInt(usize, rest[0..end], 10);
        }
        try t.expectEqual(steps.len, seen + counted);
        try t.expect(has_cur);
    }
    try t.expectEqual(steps.len, views.windowRail(&steps, 3, 0).len);
}
