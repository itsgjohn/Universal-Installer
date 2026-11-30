// keys.zig: turns raw terminal input into the key names Bubble Tea v2 gives
// (msg.String()): "a", "space", "enter", "esc", "ctrl+c", "shift+left", ...
//
// Besides keys the terminal sends mouse reports (only the wheel is used) and
// bracketed pastes. Bubble Tea delivers a paste as its own message, which the
// Go installer ignored, so a paste is parsed and dropped here too: its bytes must
// not reach the screens as key presses.
const std = @import("std");

pub const Event = union(enum) {
    key: []const u8, // points into the input buffer or a static string
    wheel_up,
    wheel_down,
};

pub const Parser = struct {
    in_paste: bool = false,

    /// Splits one read of terminal input into events, calling emit for each.
    /// A read holds whole sequences in practice; a paste may span reads.
    pub fn feed(p: *Parser, input: []const u8, ctx: anytype, emit: fn (@TypeOf(ctx), Event) void) void {
        var i: usize = 0;
        while (i < input.len) {
            if (p.in_paste) {
                const end = std.mem.indexOfPos(u8, input, i, paste_end) orelse return;
                p.in_paste = false;
                i = end + paste_end.len;
                continue;
            }
            const r = parseOne(input[i..]);
            switch (r.what) {
                .event => |e| emit(ctx, e),
                .paste_start => p.in_paste = true,
                .ignore => {},
            }
            i += r.len;
        }
    }
};

const paste_start = "\x1b[200~";
const paste_end = "\x1b[201~";

const What = union(enum) { event: Event, paste_start, ignore };
const Parsed = struct { what: What, len: usize };

fn key(name: []const u8, len: usize) Parsed {
    return .{ .what = .{ .event = .{ .key = name } }, .len = len };
}

const ctrl_names = [_][]const u8{
    "ctrl+@", "ctrl+a", "ctrl+b", "ctrl+c", "ctrl+d",  "ctrl+e", "ctrl+f", "ctrl+g",
    "ctrl+h", "tab",    "ctrl+j", "ctrl+k", "ctrl+l",  "enter",  "ctrl+n", "ctrl+o",
    "ctrl+p", "ctrl+q", "ctrl+r", "ctrl+s", "ctrl+t",  "ctrl+u", "ctrl+v", "ctrl+w",
    "ctrl+x", "ctrl+y", "ctrl+z", "esc",    "ctrl+\\", "ctrl+]", "ctrl+^", "ctrl+_",
};

/// The event at the start of s and how many bytes it used (at least 1).
fn parseOne(s: []const u8) Parsed {
    const c = s[0];
    if (c == 0x1b) return parseEscape(s);
    if (c == 0x7f or c == 0x08) return key("backspace", 1); // ^H: some consoles' backspace
    if (c == ' ') return key("space", 1);
    if (c < 0x20) return key(ctrl_names[c], 1);
    // One UTF-8 character; a broken byte is skipped.
    const n = std.unicode.utf8ByteSequenceLength(c) catch return .{ .what = .ignore, .len = 1 };
    if (n > s.len) return .{ .what = .ignore, .len = s.len };
    _ = std.unicode.utf8Decode(s[0..n]) catch return .{ .what = .ignore, .len = 1 };
    return key(s[0..n], n);
}

fn parseEscape(s: []const u8) Parsed {
    if (s.len == 1) return key("esc", 1);
    const c = s[1];
    if (c == '[') return parseCsi(s);
    if (c == 'O' and s.len >= 3) {
        // SS3: application-mode cursor keys and F1-F4.
        return switch (s[2]) {
            'A' => key("up", 3),
            'B' => key("down", 3),
            'C' => key("right", 3),
            'D' => key("left", 3),
            'H' => key("home", 3),
            'F' => key("end", 3),
            else => .{ .what = .ignore, .len = 3 },
        };
    }
    if (c == 0x1b) return key("esc", 1); // ESC ESC: the first one alone
    // ESC + key is alt+key; no screen uses alt, so name it and move on.
    const inner = parseOne(s[1..]);
    return .{ .what = switch (inner.what) {
        .event => |e| switch (e) {
            .key => |k| .{ .event = .{ .key = altName(k) } },
            else => .ignore,
        },
        else => .ignore,
    }, .len = 1 + inner.len };
}

fn altName(k: []const u8) []const u8 {
    if (std.mem.eql(u8, k, "enter")) return "alt+enter";
    if (std.mem.eql(u8, k, "backspace")) return "alt+backspace";
    return "alt+key";
}

/// CSI: ESC [ params intermediates final.
fn parseCsi(s: []const u8) Parsed {
    var j: usize = 2;
    while (j < s.len and s[j] >= 0x30 and s[j] <= 0x3f) j += 1; // parameters
    while (j < s.len and s[j] >= 0x20 and s[j] <= 0x2f) j += 1; // intermediates
    if (j >= s.len) return .{ .what = .ignore, .len = s.len }; // cut short
    const final = s[j];
    const params = s[2..j];
    const len = j + 1;
    // The Linux console's F1-F5: ESC [ [ A..E.
    if (final == '[' and params.len == 0) return .{ .what = .ignore, .len = @min(len + 1, s.len) };
    if (final == '~') {
        if (std.mem.eql(u8, s[0..len], paste_start)) return .{ .what = .paste_start, .len = len };
        const first = firstParam(params);
        const mod = modifier(params);
        const base: []const u8 = switch (first) {
            1, 7 => "home",
            2 => "insert",
            3 => "delete",
            4, 8 => "end",
            5 => "pgup",
            6 => "pgdown",
            else => return .{ .what = .ignore, .len = len },
        };
        return key(withMod(base, mod), len);
    }
    if (final == 'M' or final == 'm') {
        if (params.len > 0 and params[0] == '<') return mouse(params[1..], len);
        // X10 mouse: ESC [ M b x y.
        if (final == 'M' and params.len == 0) {
            if (s.len < 6) return .{ .what = .ignore, .len = s.len };
            const b = s[3] -% 32;
            return .{ .what = wheel(b), .len = 6 };
        }
        return .{ .what = .ignore, .len = len };
    }
    const mod = modifier(params);
    const base: []const u8 = switch (final) {
        'A' => "up",
        'B' => "down",
        'C' => "right",
        'D' => "left",
        'H' => "home",
        'F' => "end",
        'Z' => return key("shift+tab", len),
        else => return .{ .what = .ignore, .len = len },
    };
    return key(withMod(base, mod), len);
}

fn firstParam(params: []const u8) u32 {
    const end = std.mem.indexOfAny(u8, params, ";:") orelse params.len;
    return std.fmt.parseInt(u32, params[0..end], 10) catch 0;
}

/// The xterm modifier parameter (1 + bits: shift 1, alt 2, ctrl 4), 1 if none.
fn modifier(params: []const u8) u32 {
    const i = std.mem.indexOfScalar(u8, params, ';') orelse return 1;
    const rest = params[i + 1 ..];
    const end = std.mem.indexOfScalar(u8, rest, ':') orelse rest.len;
    return std.fmt.parseInt(u32, rest[0..end], 10) catch 1;
}

fn withMod(comptime_base: []const u8, mod: u32) []const u8 {
    const names = [_][]const u8{ "up", "down", "right", "left", "home", "end", "insert", "delete", "pgup", "pgdown" };
    const prefixes = [_][]const u8{ "", "shift+", "alt+", "alt+shift+", "ctrl+", "ctrl+shift+", "ctrl+alt+", "ctrl+alt+shift+" };
    const bits = if (mod >= 1 and mod <= 8) mod - 1 else 0;
    inline for (names) |n| {
        if (std.mem.eql(u8, n, comptime_base)) {
            const table = comptime blk: {
                var tbl: [prefixes.len][]const u8 = undefined;
                for (prefixes, 0..) |p, k| tbl[k] = p ++ n;
                break :blk tbl;
            };
            return table[bits];
        }
    }
    return comptime_base;
}

/// An SGR mouse report: "<b;x;y" then M (press) or m (release).
fn mouse(params: []const u8, len: usize) Parsed {
    const b = firstParam(params);
    return .{ .what = wheel(b), .len = len };
}

fn wheel(b: u32) What {
    if (b & 64 == 0 or b & 128 != 0) return .ignore; // not a wheel event
    return switch (b & 3) {
        0 => .{ .event = .wheel_up },
        1 => .{ .event = .wheel_down },
        else => .ignore,
    };
}

// ───────────────────────── tests ─────────────────────────

const t = std.testing;

const Collect = struct {
    buf: [64][]const u8 = undefined,
    n: usize = 0,
    fn add(c: *Collect, e: Event) void {
        c.buf[c.n] = switch (e) {
            .key => |k| k,
            .wheel_up => "wheel-up",
            .wheel_down => "wheel-down",
        };
        c.n += 1;
    }
    fn joined(c: *Collect, a: std.mem.Allocator) ![]u8 {
        return std.mem.join(a, " ", c.buf[0..c.n]);
    }
};

fn parse(p: *Parser, input: []const u8) ![]u8 {
    var c: Collect = .{};
    p.feed(input, &c, Collect.add);
    return c.joined(t.allocator);
}

test "keys are named as Bubble Tea names them" {
    const cases = [_][2][]const u8{
        .{ "a", "a" },
        .{ "Aé中", "A é 中" },
        .{ " ", "space" },
        .{ "\r", "enter" },
        .{ "\t", "tab" },
        .{ "\x7f\x08", "backspace backspace" },
        .{ "\x03", "ctrl+c" },
        .{ "\x1b", "esc" },
        .{ "\x1b[A\x1b[B\x1b[C\x1b[D", "up down right left" },
        .{ "\x1bOA\x1bOD", "up left" },
        .{ "\x1b[1;2C\x1b[1;2D", "shift+right shift+left" },
        .{ "\x1b[Z", "shift+tab" },
        .{ "\x1b[5~\x1b[6~\x1b[H\x1b[F\x1b[1~\x1b[4~", "pgup pgdown home end home end" },
        .{ "\x1b[3~", "delete" },
        .{ "\x1b[[A", "" }, // Linux console F1
        .{ "\x1bx", "alt+key" },
        .{ "\x1b[<64;10;5M\x1b[<65;10;5M\x1b[<0;1;1M", "wheel-up wheel-down" },
        .{ "\x1b[M`!!\x1b[Ma!!", "wheel-up wheel-down" },
        .{ "q\x1b[200~hello\r\x1b[201~w", "q w" },
    };
    for (cases) |c| {
        var p: Parser = .{};
        const got = try parse(&p, c[0]);
        defer t.allocator.free(got);
        t.expectEqualStrings(c[1], got) catch |e| {
            std.debug.print("input {any}\n", .{c[0]});
            return e;
        };
    }
}

test "a paste spanning reads is dropped whole" {
    var p: Parser = .{};
    const a = try parse(&p, "x\x1b[200~secret");
    defer t.allocator.free(a);
    try t.expectEqualStrings("x", a);
    const b = try parse(&p, " more\x1b[201~y");
    defer t.allocator.free(b);
    try t.expectEqualStrings("y", b);
}
