// stream.zig: running the install backend and turning its output into
// messages (Go's startInstall and installStream).
//
// The backend runs in its own process group with stdout and stderr on one pipe
// and stdin on /dev/null. Its output is read on the event loop's thread: the
// loop polls `fd` and calls pump() when it is readable, so no second thread is
// needed. Each output line becomes a message: "@@STEP <id>" moves the progress
// panel, "@@DONE" is dropped, anything else is shown in the log. When the pipe
// closes, the process is reaped and its exit status ends the install.
const std = @import("std");
const linux = std.os.linux;
const app = @import("app.zig");
const disks = @import("disks.zig");
const install = @import("install.zig");
const model = @import("model.zig");
const update = @import("update.zig");
const Msg = update.Msg;

/// The longest line accepted (Go's bufio.Scanner buffer). A longer one stops
/// the install rather than leaving the backend blocked on a full pipe.
pub const max_line = 1 << 20;

pub const Stream = struct {
    pid: linux.pid_t = 0, // 0 once reaped or never started
    fd: i32 = -1, // read end of the output pipe, -1 once closed
    partial: std.ArrayList(u8) = .empty, // a line still missing its newline
    queue: std.ArrayList(Msg) = .empty,
    head: usize = 0,

    fn push(s: *Stream, msg: Msg) void {
        app.append(Msg, &s.queue, msg);
    }

    /// The next message, if one is ready.
    pub fn next(s: *Stream) ?Msg {
        if (s.head == s.queue.items.len) return null;
        const msg = s.queue.items[s.head];
        s.head += 1;
        if (s.head == s.queue.items.len) {
            s.queue.clearRetainingCapacity();
            s.head = 0;
        }
        return msg;
    }

    /// Whether the backend is still running or its output still being read.
    pub fn active(s: *const Stream) bool {
        return s.fd >= 0;
    }

    /// Reads once from the pipe (blocking until there is output or EOF) and
    /// queues what it holds.
    pub fn pump(s: *Stream) void {
        if (s.fd < 0) return;
        var buf: [16384]u8 = undefined;
        const rc = linux.read(s.fd, &buf, buf.len);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR, .AGAIN => return,
            else => return s.finish(false),
        }
        if (rc == 0) {
            // EOF: a last line without a newline still counts.
            if (s.partial.items.len > 0) s.line(s.partial.items);
            s.partial.clearRetainingCapacity();
            return s.finish(true);
        }
        var rest: []const u8 = buf[0..rc];
        while (std.mem.indexOfScalar(u8, rest, '\n')) |nl| {
            if (s.partial.items.len > 0) {
                s.partial.appendSlice(app.arena, rest[0..nl]) catch app.oom();
                s.line(s.partial.items);
                s.partial.clearRetainingCapacity();
            } else {
                s.line(rest[0..nl]);
            }
            rest = rest[nl + 1 ..];
        }
        s.partial.appendSlice(app.arena, rest) catch app.oom();
        if (s.partial.items.len > max_line) {
            // Kill the group and drain the pipe so it can exit, then fail.
            killGroup(s.pid);
            s.drain();
            s.close();
            _ = s.reap();
            s.push(.{ .install_done = false });
        }
    }

    /// One raw output line, without its newline (a trailing CR is dropped as
    /// bufio.ScanLines drops it).
    fn line(s: *Stream, raw_in: []const u8) void {
        const raw = if (raw_in.len > 0 and raw_in[raw_in.len - 1] == '\r') raw_in[0 .. raw_in.len - 1] else raw_in;
        if (std.mem.startsWith(u8, raw, "@@STEP ")) {
            if (install.stepIndex(std.mem.trim(u8, raw["@@STEP ".len..], " \t\r\n"))) |i| {
                s.push(.{ .install_step = i });
                return;
            }
        }
        if (std.mem.eql(u8, raw, "@@DONE")) return;
        s.push(.{ .install_line = app.keep(install.sanitizeLine(raw)) });
    }

    /// The pipe is done: reap the backend and report how it ended.
    fn finish(s: *Stream, read_ok: bool) void {
        s.close();
        const ok = s.reap() and read_ok;
        s.push(.{ .install_done = ok });
    }

    fn close(s: *Stream) void {
        if (s.fd >= 0) _ = linux.close(s.fd);
        s.fd = -1;
    }

    fn drain(s: *Stream) void {
        var buf: [16384]u8 = undefined;
        while (s.fd >= 0) {
            const rc = linux.read(s.fd, &buf, buf.len);
            if (linux.errno(rc) == .INTR) continue;
            if (linux.errno(rc) != .SUCCESS or rc == 0) return;
        }
    }

    /// Waits for the backend; true when it exited with status 0.
    fn reap(s: *Stream) bool {
        if (s.pid == 0) return false;
        var status: i32 = 0;
        while (true) {
            const rc = linux.waitpid(s.pid, &status, 0);
            switch (linux.errno(rc)) {
                .SUCCESS => break,
                .INTR => continue,
                else => {
                    s.pid = 0;
                    return false;
                },
            }
        }
        s.pid = 0;
        const st: u32 = @bitCast(status);
        return linux.W.IFEXITED(st) and linux.W.EXITSTATUS(st) == 0;
    }

    /// The ctrl+c abort: SIGKILL the whole group, so no partitioning or mkfs
    /// child keeps writing after the installer exits, and wait (at most 3 s)
    /// until it is reaped.
    pub fn kill(s: *Stream) void {
        if (s.pid == 0) return;
        killGroup(s.pid);
        s.close();
        var waited: u32 = 0;
        while (waited < 3000) : (waited += 50) {
            var status: i32 = 0;
            const rc = linux.waitpid(s.pid, &status, linux.W.NOHANG);
            if (linux.errno(rc) == .SUCCESS and rc != 0) break;
            if (linux.errno(rc) != .SUCCESS and linux.errno(rc) != .INTR) break;
            sleepMs(50);
        }
        s.pid = 0;
    }
};

fn killGroup(pid: linux.pid_t) void {
    if (pid == 0) return;
    if (linux.errno(linux.kill(-pid, .KILL)) != .SUCCESS) _ = linux.kill(pid, .KILL);
}

fn sleepMs(ms: i32) void {
    _ = linux.poll(@ptrFromInt(@alignOf(linux.pollfd)), 0, ms);
}

/// Launches the backend with the model's environment. A stream that could not
/// start already holds its failure message.
pub fn start(m: *const model.Model) Stream {
    var s: Stream = .{};
    const env = install.installEnvChecked(m);
    if (env.err != null) {
        s.push(.{ .install_done = false });
        return s;
    }
    // The child gets this process's environment plus the VOID_* values.
    const map = app.arena.create(std.process.Environ.Map) catch app.oom();
    map.* = app.environ.clone(app.arena) catch app.oom();
    for (env.env) |kv| {
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
        map.put(kv[0..eq], kv[eq + 1 ..]) catch app.oom();
    }
    var fds: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) {
        s.push(.{ .install_done = false });
        return s;
    }
    const out: std.Io.File = .{ .handle = fds[1], .flags = .{ .nonblocking = false } };
    const child = std.process.spawn(app.io, .{
        .argv = &.{disks.backendPath()},
        .environ_map = map,
        .stdin = .ignore,
        .stdout = .{ .file = out },
        .stderr = .{ .file = out },
        .pgid = 0, // its own group, so an abort can kill the whole tree
    }) catch {
        _ = linux.close(fds[0]);
        _ = linux.close(fds[1]);
        s.push(.{ .install_done = false });
        return s;
    };
    _ = linux.close(fds[1]); // the child holds the write end now
    s.pid = child.id.?;
    s.fd = fds[0];
    return s;
}

/// Runs the backend to the end, feeding every message to the model, the way
/// the event loop does. Returns the step ids seen, in order. For tests.
pub fn runToEnd(m: *model.Model) []const []const u8 {
    var steps: std.ArrayList([]const u8) = .empty;
    var s = start(m);
    while (true) {
        while (s.next()) |msg| {
            if (msg == .install_step) app.append([]const u8, &steps, install.stages[msg.install_step]);
            _ = update.update(m, msg);
            if (msg == .install_done) return steps.items;
        }
        s.pump();
    }
}
