// Ports of done_test.go: the done screen's exit choices.
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const hardware = @import("hardware.zig");
const update = @import("update.zig");
const h = @import("testing.zig");

// Enter records the chosen action so main can run it; q exits to a shell
// without acting.
test "done exit action" {
    const e = h.Env.init();
    defer e.deinit();
    const cases = [_]struct { sel: i64, want: []const u8 }{
        .{ .sel = 0, .want = "reboot" },
        .{ .sel = 1, .want = "poweroff" },
        .{ .sel = 2, .want = "shell" },
    };
    for (cases) |c| {
        var m: h.Model = .{ .state = .done, .done_sel = c.sel };
        try t.expectEqual(update.Cmd.quit, update.onKey(&m, "enter"));
        try t.expectEqualStrings(c.want, m.exit_action);
    }
    var m: h.Model = .{ .state = .done, .done_sel = 0 };
    _ = update.onKey(&m, "q");
    try t.expectEqualStrings("", m.exit_action);
}

var ran: std.ArrayList([]const u8) = .empty;

fn record(argv: []const []const u8) app.Output {
    app.append([]const u8, &ran, std.mem.join(app.arena, " ", argv) catch app.oom());
    return .{ .ok = true, .stdout = "" };
}

// systemctl does not exist under runit; the plain commands exist under both
// init systems.
test "applyExit runs commands every live medium ships" {
    const e = h.Env.init();
    defer e.deinit();
    ran = .empty;
    const real = app.runner;
    app.runner = record;
    defer app.runner = real;
    for ([_][]const u8{ "reboot", "poweroff", "shell", "" }) |action| hardware.applyExit(action);
    try t.expectEqualStrings("reboot, poweroff", try std.mem.join(app.arena, ", ", ran.items));
}
