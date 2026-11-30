// The snapshot must match the Go version's frames byte for byte: text, colours
// and bold, in the three glyph modes.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const ui = @import("ui.zig");
const system = @import("system.zig");
const snapshot = @import("snapshot.zig");
const h = @import("testing.zig");

/// The machine the golden frames were captured on: only `locale -a` answered.
fn goldenMachine(argv: []const []const u8) app.Output {
    if (std.mem.eql(u8, argv[0], "locale")) return .{ .ok = true, .stdout = "C\nC.utf8\nPOSIX\n" };
    // `sh -c "ip ... | awk ..."` exits 0 with no output when ip is missing.
    const piped = argv.len == 3 and std.mem.startsWith(u8, argv[2], "ip -4 route");
    return .{ .ok = piped, .stdout = "" };
}

fn render(e: h.Env, term: []const u8) ![]const u8 {
    e.setenv("TERM", term);
    ui.initGlyphs();
    // That machine had no list files either (Env already hides the others).
    app.paths.zoneinfo = app.join(&.{ e.dir, "/none" });
    app.paths.offline_repo = app.paths.zoneinfo;
    const real = app.runner;
    app.runner = goldenMachine;
    defer app.runner = real;
    var out: std.Io.Writer.Allocating = .init(app.arena);
    try snapshot.run(&out.writer);
    return out.written();
}

fn golden(comptime name: []const u8) []const u8 {
    return app.readFile("testdata/golden/" ++ name).?;
}

/// With VOID_UPDATE_GOLDEN=1 the tests rewrite the golden files from this run
/// instead of comparing: for an intended screen change. Review the diff after.
fn updating() bool {
    return std.mem.eql(u8, app.getenv("VOID_UPDATE_GOLDEN"), "1");
}

fn writeGolden(path: []const u8, data: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(t.io, .{ .sub_path = path, .data = data });
}

/// A frame's file name: its number and its title, with every run of other
/// characters turned into one dash ("07-network-offline-Wi-Fi-.txt").
fn frameName(n: usize, title: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var dash = false;
    for (title) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            if (dash) app.append(u8, &out, '-');
            dash = false;
            app.append(u8, &out, c);
        } else {
            dash = true;
        }
    }
    if (dash) app.append(u8, &out, '-');
    return app.print("{d:0>2}-{s}.txt", .{ n, out.items });
}

/// Replaces testdata/golden/frames with one file per frame of got.
fn updateFrames(got: []const u8) !void {
    const path = "testdata/golden/frames";
    try std.Io.Dir.cwd().deleteTree(t.io, path);
    try std.Io.Dir.cwd().createDirPath(t.io, path);
    var rest = got;
    var n: usize = 0;
    while (rest.len > 0) {
        n += 1;
        const nl = std.mem.indexOfScalar(u8, rest, '\n').?;
        const title = rest["### ".len .. nl - " ###".len];
        rest = rest[nl + 1 ..];
        const next = std.mem.indexOf(u8, rest, "\n### ") orelse rest.len - 1;
        try writeGolden(app.join(&.{ path, "/", frameName(n, title) }), rest[0 .. next + 1]);
        rest = rest[next + 1 ..];
    }
}

test "frame file names" {
    const e = h.Env.init();
    defer e.deinit();
    try t.expectEqualStrings("07-network-offline-Wi-Fi-.txt", frameName(7, "network: offline (Wi-Fi)"));
    try t.expectEqualStrings("03-keyboard.txt", frameName(3, "keyboard"));
}

test "snapshot matches the golden frames (xterm-256color)" {
    const e = h.Env.init();
    defer e.deinit();
    const got = try render(e, "xterm-256color");
    if (updating()) return updateFrames(got);
    var dir = try std.Io.Dir.cwd().openDir(t.io, "testdata/golden/frames", .{ .iterate = true });
    defer dir.close(t.io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(t.io)) |entry| app.append([]const u8, &names, app.keep(entry.name));
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);
    try t.expectEqual(42, names.items.len);

    // Each file is one frame and its separator, without the "### title ###" line.
    var rest = got;
    for (names.items) |name| {
        const want = app.readFile(app.join(&.{ "testdata/golden/frames/", name })).?;
        try t.expect(std.mem.startsWith(u8, rest, "### "));
        rest = rest[std.mem.indexOfScalar(u8, rest, '\n').? + 1 ..];
        const frame = rest[0..@min(want.len, rest.len)];
        if (!std.mem.eql(u8, want, frame)) {
            std.debug.print("frame {s} differs\n", .{name});
            return error.FrameDiffers;
        }
        rest = rest[want.len..];
    }
    try t.expectEqual(0, rest.len);
}

test "snapshot matches the golden run (linux console)" {
    const e = h.Env.init();
    defer e.deinit();
    const got = try render(e, "linux");
    if (updating()) return writeGolden("testdata/golden/snapshot-linux.txt", got);
    try t.expect(std.mem.eql(u8, golden("snapshot-linux.txt"), got));
}

test "snapshot matches the golden run (dumb terminal)" {
    const e = h.Env.init();
    defer e.deinit();
    const got = try render(e, "dumb");
    if (updating()) return writeGolden("testdata/golden/snapshot-dumb.txt", got);
    try t.expect(std.mem.eql(u8, golden("snapshot-dumb.txt"), got));
}
