// term.zig: the terminal layer (the part of Bubble Tea the installer uses):
// raw mode, the alternate screen, mouse-wheel reporting, the window size and
// its changes, drawing frames, and running a child program (cfdisk) on the
// normal screen before taking the screen back.
//
// It talks to Linux directly through std.os.linux: the binary is static and
// Linux-only, so there is no libc and no portability layer to go through.
const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;

pub const Size = struct { w: u16, h: u16 };

// Escape sequences, written as Bubble Tea writes them.
pub const alt_screen_on = "\x1b[?1049h";
pub const alt_screen_off = "\x1b[?1049l";
pub const cursor_hide = "\x1b[?25l";
pub const cursor_show = "\x1b[?25h";
pub const paste_on = "\x1b[?2004h";
pub const paste_off = "\x1b[?2004l";
pub const mouse_on = "\x1b[?1002h\x1b[?1006h"; // cell motion, SGR encoding
pub const mouse_off = "\x1b[?1002l\x1b[?1006l";
pub const clear_home = "\x1b[H\x1b[2J";

pub const Options = struct {
    title: []const u8 = "",
    /// Default background and foreground (OSC 11 and 10) as "#rrggbb", or "".
    /// Left out on consoles that do not understand OSC.
    bg: []const u8 = "",
    fg: []const u8 = "",
};

/// The terminal being used, so a panic can restore it.
var current: ?*Terminal = null;

pub const Terminal = struct {
    in_fd: posix.fd_t = posix.STDIN_FILENO,
    out_fd: posix.fd_t = posix.STDOUT_FILENO,
    saved: ?posix.termios = null,
    opts: Options = .{},
    /// The last frame drawn, line by line, so only changed lines are rewritten.
    prev: std.ArrayList(u8) = .empty,
    prev_valid: bool = false,

    /// Puts the terminal in raw mode and switches to the alternate screen.
    /// Raw mode is what cfmakeraw(3) sets: no echo, no line editing, no
    /// signal keys, 8-bit input, no output post-processing.
    pub fn enter(t: *Terminal, opts: Options) !void {
        t.opts = opts;
        const orig = try posix.tcgetattr(t.in_fd);
        var raw = orig;
        raw.iflag.IGNBRK = false;
        raw.iflag.BRKINT = false;
        raw.iflag.PARMRK = false;
        raw.iflag.ISTRIP = false;
        raw.iflag.INLCR = false;
        raw.iflag.IGNCR = false;
        raw.iflag.ICRNL = false;
        raw.iflag.IXON = false;
        raw.oflag.OPOST = false;
        raw.lflag.ECHO = false;
        raw.lflag.ECHONL = false;
        raw.lflag.ICANON = false;
        raw.lflag.ISIG = false;
        raw.lflag.IEXTEN = false;
        raw.cflag.CSIZE = .CS8;
        raw.cflag.PARENB = false;
        raw.cc[@backingInt(linux.V.MIN)] = 1;
        raw.cc[@backingInt(linux.V.TIME)] = 0;
        try posix.tcsetattr(t.in_fd, .FLUSH, raw);
        t.saved = orig;
        current = t;
        t.prev_valid = false;
        try t.write(alt_screen_on ++ cursor_hide ++ paste_on ++ mouse_on ++ clear_home);
        var buf: [256]u8 = undefined;
        if (opts.title.len > 0) try t.write(std.fmt.bufPrint(&buf, "\x1b]2;{s}\x07", .{opts.title}) catch "");
        if (opts.bg.len > 0) try t.write(std.fmt.bufPrint(&buf, "\x1b]11;{s}\x07", .{opts.bg}) catch "");
        if (opts.fg.len > 0) try t.write(std.fmt.bufPrint(&buf, "\x1b]10;{s}\x07", .{opts.fg}) catch "");
    }

    /// Undoes enter(). Safe to call more than once.
    pub fn leave(t: *Terminal) void {
        const orig = t.saved orelse return;
        if (t.opts.fg.len > 0) t.write("\x1b]110\x07") catch {};
        if (t.opts.bg.len > 0) t.write("\x1b]111\x07") catch {};
        t.write("\x1b[m" ++ mouse_off ++ paste_off ++ cursor_show ++ alt_screen_off) catch {};
        posix.tcsetattr(t.in_fd, .FLUSH, orig) catch {};
        t.saved = null;
        if (current == t) current = null;
    }

    pub fn size(t: *const Terminal) Size {
        var ws: posix.winsize = undefined;
        const rc = linux.ioctl(t.out_fd, linux.T.IOCGWINSZ, @intFromPtr(&ws));
        if (linux.errno(rc) != .SUCCESS or ws.col == 0 or ws.row == 0) return .{ .w = 80, .h = 24 };
        return .{ .w = ws.col, .h = ws.row };
    }

    pub fn write(t: *const Terminal, bytes: []const u8) !void {
        var rest = bytes;
        while (rest.len > 0) {
            const rc = linux.write(t.out_fd, rest.ptr, rest.len);
            switch (linux.errno(rc)) {
                .SUCCESS => rest = rest[rc..],
                .INTR, .AGAIN => continue,
                else => return error.WriteFailed,
            }
        }
    }

    /// Replaces the screen with `frame`, rewriting only the lines that differ
    /// from the last frame. `a` holds the scratch output for this call.
    pub fn draw(t: *Terminal, a: std.mem.Allocator, gpa: std.mem.Allocator, frame: []const u8) !void {
        var out: std.ArrayList(u8) = .empty;
        var old = std.mem.splitScalar(u8, if (t.prev_valid) t.prev.items else "", '\n');
        var new = std.mem.splitScalar(u8, frame, '\n');
        var row: usize = 0;
        var old_rows: usize = 0;
        while (true) : (row += 1) {
            const nl = new.next();
            const ol = if (t.prev_valid) old.next() else null;
            if (ol != null) old_rows += 1;
            if (nl == null and ol == null) break;
            if (nl) |line| {
                if (ol != null and std.mem.eql(u8, ol.?, line)) continue;
                try out.print(a, "\x1b[{d};1H\x1b[m", .{row + 1});
                try out.appendSlice(a, line);
                try out.appendSlice(a, "\x1b[m\x1b[K");
            }
        }
        // Clear whatever an older, taller frame left below this one.
        const rows = std.mem.count(u8, frame, "\n") + 1;
        if (!t.prev_valid or old_rows > rows) try out.print(a, "\x1b[{d};1H\x1b[J", .{rows + 1});
        try t.write(out.items);
        t.prev.clearRetainingCapacity();
        try t.prev.appendSlice(gpa, frame);
        t.prev_valid = true;
    }

    /// Forgets the last frame, so the next draw repaints everything.
    pub fn invalidate(t: *Terminal) void {
        t.prev_valid = false;
        t.write(clear_home) catch {};
    }

    /// Reads one chunk of input (blocking). Returns the bytes read.
    pub fn read(t: *const Terminal, buf: []u8) ![]u8 {
        while (true) {
            const rc = linux.read(t.in_fd, buf.ptr, buf.len);
            switch (linux.errno(rc)) {
                .SUCCESS => return buf[0..rc],
                .INTR, .AGAIN => continue,
                else => return error.ReadFailed,
            }
        }
    }

    /// Runs argv on the normal screen with the terminal in its original
    /// mode, waits for it, then takes the screen back. Used for cfdisk.
    pub fn runChild(t: *Terminal, io: std.Io, argv: []const []const u8) !std.process.Child.Term {
        const opts = t.opts;
        t.leave();
        defer {
            t.enter(opts) catch {};
            t.invalidate();
        }
        var child = try std.process.spawn(io, .{ .argv = argv });
        return child.wait(io);
    }
};

/// Restores the terminal if a panic happens while it is in raw mode.
pub fn restoreOnPanic() void {
    if (current) |t| t.leave();
}

// ───────────────────────── signals ─────────────────────────
//
// Signal handlers only write the signal number into a pipe; the event loop
// polls the pipe's read end. Handlers reset to the default on exec, so a child
// such as cfdisk gets normal signals.

pub var signal_fd: i32 = -1;
var signal_write_fd: i32 = -1;

fn onSignal(sig: linux.SIG) callconv(.c) void {
    const b: u8 = @intCast(@backingInt(sig));
    _ = linux.write(signal_write_fd, @ptrCast(&b), 1);
}

/// Window changes, and the polite ways to end a process (TERM, HUP).
pub fn installSignals() !void {
    var fds: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true })) != .SUCCESS) return error.Pipe;
    signal_fd = fds[0];
    signal_write_fd = fds[1];
    const act: linux.Sigaction = .{
        .handler = .{ .handler = onSignal },
        .mask = linux.sigemptyset(),
        .flags = linux.SA.RESTART,
    };
    for ([_]linux.SIG{ .WINCH, .TERM, .HUP }) |sig| _ = linux.sigaction(sig, &act, null);
}

pub const Signals = struct { resize: bool = false, quit: bool = false };

/// Drains the signal pipe.
pub fn readSignals() Signals {
    var got: Signals = .{};
    var buf: [64]u8 = undefined;
    while (true) {
        const rc = linux.read(signal_fd, &buf, buf.len);
        if (linux.errno(rc) != .SUCCESS or rc == 0) break;
        for (buf[0..rc]) |b| {
            if (b == @backingInt(linux.SIG.WINCH)) got.resize = true else got.quit = true;
        }
    }
    return got;
}
