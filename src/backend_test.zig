// Ports of backend_test.go: the shipped stub backend, driven the way the event
// loop drives it.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const disks = @import("disks.zig");
const install = @import("install.zig");
const model = @import("model.zig");
const update = @import("update.zig");
const stream = @import("stream.zig");
const password = @import("password.zig");
const custom_test = @import("custom_test.zig");
const h = @import("testing.zig");

const p1 = "/dev/nvme0n1p1";
const p3 = "/dev/nvme0n1p3";

// The stub backend must walk every stage in order, reach Done, and keep secrets
// out of the log. It also guards the hook names against install.stages.
test "the stub backend runs every stage" {
    const e = h.Env.init();
    defer e.deinit();
    e.setenv("VOID_BACKEND", disks.default_backend);
    e.setenv("VOID_HOOK_DELAY", "0");
    app.paths.runtime_dir = e.dir;
    var m = custom_test.customModel(p1, p3);
    m.state = .install;
    m.screens.review.wipe_stage = 2;
    const hash = app.keep(&(try password.hashPassword("hunter2")));
    m.pw_hash = hash;
    m.luks_pass = "open sesame";
    m.picks.put("encryption", "LUKS");
    m.picks.put("username", "carlos");

    const stages = stream.runToEnd(&m);
    const got = try std.mem.join(app.arena, " ", stages);
    const want = try std.mem.join(app.arena, " ", &install.stages);
    try t.expectEqualStrings(want, got);
    const log = try std.mem.join(app.arena, "\n", m.install_log.items);
    if (m.state != .done) {
        std.debug.print("state {t}; log:\n{s}\n", .{ m.state, log });
        return error.TestUnexpectedResult;
    }
    try h.expectContains(log, "VOID_ROOT_PART=" ++ p3);
    for ([_][]const u8{ hash, "open sesame" }) |secret| try t.expect(!h.contains(log, secret));
    try t.expectEqual(install.stages.len, install.step_labels.len);
}

test "the stub probe blocks alongside honestly" {
    const e = h.Env.init();
    defer e.deinit();
    e.setenv("VOID_BACKEND", disks.default_backend);
    const r = disks.probeAlongside("/nonexistent");
    try t.expectEqualStrings("error", r.verdict);
    try h.expectContains(r.message, "not implemented");
    try t.expectEqual(0, disks.probeResize("/nonexistent").len);
}

// A retry may wipe a once-blank disk only if the failed run got far enough to
// partition it; failing in preflight earns nothing.
test "only the partition stage onwards arms the retry wipe" {
    const e = h.Env.init();
    defer e.deinit();
    const cases = [_]struct { stage: []const u8, want: bool }{
        .{ .stage = "preflight", .want = false },
        .{ .stage = "partition", .want = true },
        .{ .stage = "mount", .want = true },
    };
    for (cases) |c| {
        var m: h.Model = .{ .state = .install, .flow = model.steps() };
        _ = update.update(&m, .{ .install_step = install.stepIndex(c.stage).? });
        try t.expectEqual(c.want, m.partitioned);
    }
}

// Not in the Go suite: a failing backend ends on the failure screen with its
// output in the log file; a missing backend and an environment that cannot be
// built (here: no password hash) fail the same way.
test "a failing backend shows the failure screen" {
    const e = h.Env.init();
    defer e.deinit();
    const path = app.join(&.{ e.dir, "/fail-backend" });
    try std.Io.Dir.cwd().writeFile(t.io, .{
        .sub_path = path,
        .data = "#!/bin/sh\necho '@@STEP preflight'\necho '@@STEP partition'\nprintf 'progress 10%%\\rprogress 99%%\\n'\necho 'oops' >&2\nexit 3\n",
        .flags = .{ .permissions = .fromMode(0o755) },
    });
    e.setenv("VOID_BACKEND", path);
    const hash = app.keep(&(try password.hashPassword("pw")));
    var m = h.strategy("whole");
    m.state = .install;
    m.pw_hash = hash;
    m.picks.put("username", "carlos");
    _ = stream.runToEnd(&m);
    try t.expectEqual(model.State.failed, m.state);
    try t.expectEqualStrings(install.step_labels[1], m.fail_step);
    try t.expectEqualStrings(app.paths.install_log, m.log_path);
    const log = app.readFile(m.log_path).?;
    try t.expectEqualStrings("progress 99%\noops\n", log);

    e.setenv("VOID_BACKEND", app.join(&.{ e.dir, "/missing" }));
    var gone = h.strategy("whole");
    gone.state = .install;
    gone.pw_hash = hash;
    gone.picks.put("username", "carlos");
    _ = stream.runToEnd(&gone);
    try t.expectEqual(model.State.failed, gone.state);

    var no_hash = h.strategy("whole");
    no_hash.state = .install;
    no_hash.picks.put("username", "carlos");
    _ = stream.runToEnd(&no_hash);
    try t.expectEqual(model.State.failed, no_hash.state);
    try t.expectEqualStrings(install.step_labels[0], no_hash.fail_step);
}
