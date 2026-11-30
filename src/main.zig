// Void installer: a full-screen TUI that collects the install choices and hands
// them to void-install-backend. Ported from installer-tui/ (Go), a fork of
// Ryoku's installer front-end (see NOTICE).
//
// The event loop: draw the current frame, then poll the keyboard, the signal
// pipe (window changes, TERM, HUP) and the backend's output, waking for the next
// animation tick. Every event goes through update.update, whose Cmd says what
// else to do (quit, run cfdisk, start or kill the backend).
const std = @import("std");
const linux = std.os.linux;
const app = @import("app.zig");
const ui = @import("ui.zig");
const i18n = @import("i18n.zig");
const color = @import("color.zig");
const keys = @import("keys.zig");
const term = @import("term.zig");
const catalog = @import("catalog.zig");
const hardware = @import("hardware.zig");
const custom = @import("custom.zig");
const model = @import("model.zig");
const update = @import("update.zig");
const stream = @import("stream.zig");
const snapshot = @import("snapshot.zig");
const views = @import("views.zig");

pub const panic = std.debug.FullPanic(onPanic);

fn onPanic(msg: []const u8, ret_addr: ?usize) noreturn {
    term.restoreOnPanic();
    std.debug.defaultPanic(msg, ret_addr);
}

pub fn main(init: std.process.Init) !void {
    app.io = init.io;
    app.arena = init.arena.allocator();
    app.environ = init.environ_map;
    var frames = std.heap.ArenaAllocator.init(init.gpa);
    defer frames.deinit();
    ui.fa = frames.allocator();
    ui.initGlyphs();

    const args = try init.minimal.args.toSlice(app.arena);
    catalog.loadFontCatalog() catch {
        std.debug.print("error: cannot read the font catalog {s}\n", .{catalog.fontCatalogPath()});
        std.process.exit(1);
    };
    if (args.len > 1 and std.mem.eql(u8, args[1], "snapshot")) {
        var buf: [4096]u8 = undefined;
        var out = std.Io.File.stdout().writer(init.io, &buf);
        try snapshot.run(&out.interface);
        try out.interface.flush();
        return;
    }
    if (args.len > 1) {
        std.debug.print("usage: void-installer [snapshot]\n", .{});
        std.process.exit(2);
    }
    const exit_action = run(init.gpa, &frames) catch |err| {
        std.debug.print("error: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    hardware.applyExit(exit_action);
}

fn getenv(name: []const u8) ?[]const u8 {
    return app.environ.get(name);
}

/// Feeds one event to the model and carries out its command.
const Loop = struct {
    m: *model.Model,
    t: *term.Terminal,
    backend: ?stream.Stream = null,
    quit: bool = false,

    fn send(l: *Loop, msg: update.Msg) void {
        switch (update.update(l.m, msg)) {
            .none => {},
            .quit => l.quit = true,
            .cfdisk => |disk| l.runCfdisk(disk),
            .start_install => l.backend = stream.start(l.m),
            .abort_install => {
                if (l.backend) |*b| b.kill();
                l.backend = null;
                l.quit = true;
            },
        }
    }

    fn runCfdisk(l: *Loop, disk: []const u8) void {
        var err: ?[]const u8 = null;
        if (l.t.runChild(app.io, custom.cfdiskArgv(disk))) |res| {
            switch (res) {
                .exited => |code| if (code != 0) {
                    err = app.print("exit status {d}", .{code});
                },
                else => err = app.keep("cfdisk was stopped by a signal"),
            }
        } else |e| err = app.print("{s}", .{@errorName(e)});
        l.send(.{ .cfdisk_done = err });
        l.resize(); // the window may have changed while cfdisk had it
    }

    fn resize(l: *Loop) void {
        const s = l.t.size();
        if (s.w != l.m.w or s.h != l.m.h) l.send(.{ .resize = .{ .w = s.w, .h = s.h } });
    }

    fn key(l: *Loop, e: keys.Event) void {
        if (l.quit) return;
        l.send(switch (e) {
            .key => |k| .{ .key = k },
            .wheel_up => .wheel_up,
            .wheel_down => .wheel_down,
        });
    }

    /// Hands every message the backend has produced to the model.
    fn drainBackend(l: *Loop) void {
        const b = &(l.backend orelse return);
        while (b.next()) |msg| l.send(msg);
        if (!b.active()) l.backend = null;
    }
};

fn run(gpa: std.mem.Allocator, frames: *std.heap.ArenaAllocator) ![]const u8 {
    var m = model.Model.init();
    const profile = color.detect(getenv);
    // OSC colours and the title confuse the Linux console; it is left alone.
    const plain = profile == .no_tty or std.mem.eql(u8, getenv("TERM") orelse "", "linux");
    var t: term.Terminal = .{};
    try term.installSignals();
    try t.enter(if (plain) .{} else .{
        .title = i18n.t(ui.product_name ++ " installer"),
        .bg = "#060607",
        .fg = "#eae2d5",
    });
    defer t.leave();
    defer t.prev.deinit(gpa);

    var loop: Loop = .{ .m = &m, .t = &t };
    var parser: keys.Parser = .{};
    loop.resize();
    var next_tick = app.nowMs() + update.tickMs(&m);
    var input: [4096]u8 = undefined;

    while (!loop.quit) {
        const frame = try color.downsample(ui.fa, views.view(&m), profile);
        try t.draw(ui.fa, gpa, frame);
        _ = frames.reset(.retain_capacity);

        var fds = [3]linux.pollfd{
            .{ .fd = t.in_fd, .events = linux.POLL.IN },
            .{ .fd = term.signal_fd, .events = linux.POLL.IN },
            .{ .fd = -1, .events = linux.POLL.IN },
        };
        if (loop.backend) |b| fds[2].fd = b.fd;
        const wait = @max(0, next_tick - app.nowMs());
        const rc = linux.poll(&fds, fds.len, @intCast(wait));
        if (linux.errno(rc) != .SUCCESS and linux.errno(rc) != .INTR) return error.PollFailed;

        if (fds[1].revents & linux.POLL.IN != 0) {
            const sig = term.readSignals();
            if (sig.resize) {
                t.invalidate(); // the terminal reflowed its own copy of the screen
                loop.resize();
            }
            if (sig.quit) {
                if (loop.backend) |*b| b.kill();
                loop.backend = null;
                loop.quit = true;
            }
        }
        if (fds[0].revents & (linux.POLL.IN | linux.POLL.HUP) != 0) {
            const got = try t.read(&input);
            if (got.len == 0) return error.EndOfInput; // the terminal went away
            parser.feed(got, &loop, Loop.key);
        }
        if (loop.backend) |*b| {
            if (fds[2].fd >= 0 and fds[2].revents != 0) b.pump();
        }
        loop.drainBackend(); // also delivers a failure queued at start
        if (app.nowMs() >= next_tick) {
            loop.send(.frame);
            next_tick = app.nowMs() + update.tickMs(&m);
        }
    }
    return m.exit_action;
}

test {
    _ = @import("style.zig");
    _ = @import("term.zig");
    _ = @import("spring.zig");
    _ = @import("fuzzy.zig");
    _ = @import("password.zig");
    _ = @import("width.zig");
    _ = @import("color.zig");
    _ = @import("keys.zig");
    _ = @import("tests.zig");
}
