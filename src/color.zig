// color.zig: fitting truecolor output to what the terminal can show, as Bubble
// Tea does through charmbracelet/colorprofile and x/ansi (MIT, see NOTICE).
//
// The screens are styled in 24-bit colour. A Linux console shows 16 colours and
// many terminals 256, so each frame's SGR sequences are rewritten on the way out:
// a truecolor value becomes the nearest palette index, picked exactly as x/ansi
// picks it (the 6x6x6 cube or the grey ramp, whichever is closer in HSLuv).
const std = @import("std");
const math = std.math;

pub const Profile = enum(u8) {
    no_tty, // no styling at all (TERM unset or dumb)
    ascii, // attributes such as bold, no colour (NO_COLOR)
    ansi, // 16 colours
    ansi256,
    truecolor,
};

fn parseBool(s: []const u8) bool {
    // Go's strconv.ParseBool, true side.
    const yes = [_][]const u8{ "1", "t", "T", "TRUE", "true", "True" };
    for (yes) |y| if (std.mem.eql(u8, s, y)) return true;
    return false;
}

fn has(s: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, s, needle) != null;
}

/// The profile colorprofile.Env picks for a terminal on stdout. `get` returns an
/// environment variable or null when unset.
pub fn detect(get: *const fn ([]const u8) ?[]const u8) Profile {
    const term_opt = get("TERM");
    const term = term_opt orelse "";
    const dumb = term_opt == null or std.mem.eql(u8, term, "dumb");
    const envp = envProfile(term, get);
    var p: Profile = if (dumb) .no_tty else envp;
    if (parseBool(get("NO_COLOR") orelse "")) {
        if (@backingInt(p) > @backingInt(Profile.ascii)) p = .ascii;
        return p;
    }
    if (parseBool(get("CLICOLOR_FORCE") orelse "")) {
        if (@backingInt(p) < @backingInt(Profile.ansi)) p = .ansi;
        if (@backingInt(envp) > @backingInt(p)) p = envp;
        return p;
    }
    if (parseBool(get("CLICOLOR") orelse "") and !dumb and @backingInt(p) < @backingInt(Profile.ansi)) p = .ansi;
    return p;
}

fn envProfile(term: []const u8, get: *const fn ([]const u8) ?[]const u8) Profile {
    var p: Profile = if (term.len == 0 or std.mem.eql(u8, term, "dumb")) .no_tty else .ansi;
    const truecolor_terms = [_][]const u8{ "alacritty", "contour", "foot", "ghostty", "kitty", "rio", "st", "wezterm" };
    for (truecolor_terms) |n| if (has(term, n)) return .truecolor;
    const screen = std.mem.startsWith(u8, term, "tmux") or std.mem.startsWith(u8, term, "screen");
    if (screen) {
        if (@backingInt(p) < @backingInt(Profile.ansi256)) p = .ansi256;
    } else if (std.mem.startsWith(u8, term, "xterm")) {
        if (@backingInt(p) < @backingInt(Profile.ansi)) p = .ansi;
    }
    const wt: []const u8 = get("WT_SESSION") orelse "";
    if (wt.len > 0) return .truecolor;
    if (parseBool(get("GOOGLE_CLOUD_SHELL") orelse "")) return .truecolor;
    const ct = get("COLORTERM") orelse "";
    const colorterm = std.ascii.eqlIgnoreCase(ct, "truecolor") or std.ascii.eqlIgnoreCase(ct, "24bit") or
        std.ascii.eqlIgnoreCase(ct, "yes") or std.ascii.eqlIgnoreCase(ct, "true");
    if (colorterm and !screen) return .truecolor;
    if (std.mem.endsWith(u8, term, "256color") and @backingInt(p) < @backingInt(Profile.ansi256)) p = .ansi256;
    if (std.mem.endsWith(u8, term, "direct")) return .truecolor;
    return p;
}

// ───────────────────────── HSLuv (go-colorful) ─────────────────────────

const Hsl = struct { h: f64, s: f64, l: f64 };

const hsluv_d65 = [3]f64{ 0.95045592705167, 1.0, 1.089057750759878 };
const mtx = [3][3]f64{
    .{ 3.2409699419045214, -1.5373831775700935, -0.49861076029300328 },
    .{ -0.96924363628087983, 1.8759675015077207, 0.041555057407175613 },
    .{ 0.055630079696993609, -0.20397695888897657, 1.0569715142428786 },
};
const kappa = 903.2962962962963;
const epsilon = 0.0088564516790356308;

fn linearize(v: f64) f64 {
    if (v <= 0.04045) return v / 12.92;
    return math.pow(f64, (v + 0.055) / 1.055, 2.4);
}

fn xyzToUv(x: f64, y: f64, z: f64) [2]f64 {
    const d = x + 15.0 * y + 3.0 * z;
    if (d == 0.0) return .{ 0, 0 };
    return .{ 4.0 * x / d, 9.0 * y / d };
}

fn getBounds(l: f64) [6][2]f64 {
    var ret: [6][2]f64 = undefined;
    const sub1 = math.pow(f64, l + 16.0, 3.0) / 1560896.0;
    const sub2 = if (sub1 > epsilon) sub1 else l / kappa;
    for (mtx, 0..) |row, i| {
        for (0..2) |k| {
            const kf: f64 = @floatFromInt(k);
            const top1 = (284517.0 * row[0] - 94839.0 * row[2]) * sub2;
            const top2 = (838422.0 * row[2] + 769860.0 * row[1] + 731718.0 * row[0]) * l * sub2 - 769860.0 * kf * l;
            const bottom = (632260.0 * row[2] - 126452.0 * row[1]) * sub2 + 126452.0 * kf;
            ret[i * 2 + k] = .{ top1 / bottom, top2 / bottom };
        }
    }
    return ret;
}

fn maxChromaForLH(l: f64, h: f64) f64 {
    const rad = h / 360.0 * math.pi * 2.0;
    var min_len: f64 = math.floatMax(f64);
    for (getBounds(l)) |line| {
        const len = line[1] / (@sin(rad) - line[0] * @cos(rad));
        if (len > 0.0 and len < min_len) min_len = len;
    }
    return min_len;
}

fn clamp01(v: f64) f64 {
    return @max(0.0, @min(v, 1.0));
}

fn hsluv(rgb: [3]u8) Hsl {
    const r = linearize(@as(f64, @floatFromInt(rgb[0])) / 255.0);
    const g = linearize(@as(f64, @floatFromInt(rgb[1])) / 255.0);
    const b = linearize(@as(f64, @floatFromInt(rgb[2])) / 255.0);
    const x = 0.41239079926595948 * r + 0.35758433938387796 * g + 0.18048078840183429 * b;
    const y = 0.21263900587151036 * r + 0.71516867876775593 * g + 0.072192315360733715 * b;
    const z = 0.019330818715591851 * r + 0.11919477979462599 * g + 0.95053215224966058 * b;
    const w = hsluv_d65;
    const l = if (y / w[1] <= 6.0 / 29.0 * 6.0 / 29.0 * 6.0 / 29.0)
        y / w[1] * (29.0 / 3.0 * 29.0 / 3.0 * 29.0 / 3.0) / 100.0
    else
        1.16 * math.cbrt(y / w[1]) - 0.16;
    const uv = xyzToUv(x, y, z);
    const n = xyzToUv(w[0], w[1], w[2]);
    const u = 13.0 * l * (uv[0] - n[0]);
    const v = 13.0 * l * (uv[1] - n[1]);
    // Luv -> LCh
    const hue = if (@abs(v - u) > 1e-4 and @abs(u) > 1e-4)
        @mod(57.29577951308232087721 * math.atan2(v, u) + 360.0, 360.0)
    else
        0.0;
    const c = @sqrt(u * u + v * v) * 100.0;
    const l100 = l * 100.0;
    // LCh -> HSLuv
    var s: f64 = 0;
    if (!(l100 > 99.9999999 or l100 < 0.00000001)) s = c / maxChromaForLH(l100, hue) * 100.0;
    return .{ .h = hue, .s = clamp01(s / 100.0), .l = clamp01(l100 / 100.0) };
}

fn distanceHSLuv(a: [3]u8, b: [3]u8) f64 {
    const p = hsluv(a);
    const q = hsluv(b);
    const dh = (p.h - q.h) / 100.0;
    return @sqrt(dh * dh + (p.s - q.s) * (p.s - q.s) + (p.l - q.l) * (p.l - q.l));
}

// ───────────────────────── palette reduction ─────────────────────────

fn to6Cube(v: f64) usize {
    if (v < 48) return 0;
    if (v < 115) return 1;
    return @intFromFloat((v - 35) / 40);
}

/// The xterm-256 index nearest to rgb (x/ansi Convert256).
pub fn convert256(rgb: [3]u8) u8 {
    const q2c = [6]u8{ 0x00, 0x5f, 0x87, 0xaf, 0xd7, 0xff };
    const qr = to6Cube(@floatFromInt(rgb[0]));
    const qg = to6Cube(@floatFromInt(rgb[1]));
    const qb = to6Cube(@floatFromInt(rgb[2]));
    const cube = [3]u8{ q2c[qr], q2c[qg], q2c[qb] };
    const ci: u8 = @intCast(36 * qr + 6 * qg + qb);
    if (std.mem.eql(u8, &cube, &rgb)) return 16 + ci;
    const avg = @divTrunc(@as(i64, rgb[0]) + rgb[1] + rgb[2], 3);
    const grey_idx: i64 = if (avg > 238) 23 else @divTrunc(avg - 3, 10);
    const grey: u8 = @intCast(8 + 10 * grey_idx);
    if (distanceHSLuv(rgb, cube) <= distanceHSLuv(rgb, .{ grey, grey, grey })) return 16 + ci;
    return @intCast(232 + grey_idx);
}

/// x/ansi's ansi256To16 table.
const to16 = [256]u8{
    0,  1,  2,  3,  4,  5,  6,  7,  8,  9,  10, 11, 12, 13, 14, 15, 0,  4,  4,  4,  12, 12, 2,  6,  4,  4,  12, 12, 2,  2,  6,  4,
    12, 12, 2,  2,  2,  6,  12, 12, 10, 10, 10, 10, 14, 12, 10, 10, 10, 10, 10, 14, 1,  5,  4,  4,  12, 12, 3,  8,  4,  4,  12, 12,
    2,  2,  6,  4,  12, 12, 2,  2,  2,  6,  12, 12, 10, 10, 10, 10, 14, 12, 10, 10, 10, 10, 10, 14, 1,  1,  5,  4,  12, 12, 1,  1,
    5,  4,  12, 12, 3,  3,  8,  4,  12, 12, 2,  2,  2,  6,  12, 12, 10, 10, 10, 10, 14, 12, 10, 10, 10, 10, 10, 14, 1,  1,  1,  5,
    12, 12, 1,  1,  1,  5,  12, 12, 1,  1,  1,  5,  12, 12, 3,  3,  3,  7,  12, 12, 10, 10, 10, 10, 14, 12, 10, 10, 10, 10, 10, 14,
    9,  9,  9,  9,  13, 12, 9,  9,  9,  9,  13, 12, 9,  9,  9,  9,  13, 12, 9,  9,  9,  9,  13, 12, 11, 11, 11, 11, 7,  12, 10, 10,
    10, 10, 10, 14, 9,  9,  9,  9,  9,  13, 9,  9,  9,  9,  9,  13, 9,  9,  9,  9,  9,  13, 9,  9,  9,  9,  9,  13, 9,  9,  9,  9,
    9,  13, 11, 11, 11, 11, 11, 15, 0,  0,  0,  0,  0,  0,  8,  8,  8,  8,  8,  8,  7,  7,  7,  7,  7,  7,  15, 15, 15, 15, 15, 15,
};

/// The basic 16-colour index nearest to rgb (x/ansi Convert16).
pub fn convert16(rgb: [3]u8) u8 {
    return to16[convert256(rgb)];
}

// ───────────────────────── SGR rewriting ─────────────────────────

fn appendInt(out: *std.ArrayList(u8), a: std.mem.Allocator, n: u32) !void {
    var buf: [10]u8 = undefined;
    try out.appendSlice(a, std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable);
}

/// One colour parameter group (38/48 ...) rewritten for p, appended with a
/// leading ';' when out already holds parameters. `base` is 30 or 40.
fn appendColor(out: *std.ArrayList(u8), a: std.mem.Allocator, p: Profile, base: u32, rgb: ?[3]u8, index: ?u8) !void {
    if (out.items.len > 0) try out.append(a, ';');
    if (rgb) |c| switch (p) {
        .truecolor => {
            try appendInt(out, a, base + 8);
            try out.appendSlice(a, ";2;");
            try appendInt(out, a, c[0]);
            try out.append(a, ';');
            try appendInt(out, a, c[1]);
            try out.append(a, ';');
            try appendInt(out, a, c[2]);
            return;
        },
        .ansi256 => return appendIndexed(out, a, base, convert256(c)),
        else => return appendBasic(out, a, base, convert16(c)),
    };
    const i = index.?;
    if (p == .ansi) return appendBasic(out, a, base, to16[i]);
    return appendIndexed(out, a, base, i);
}

fn appendIndexed(out: *std.ArrayList(u8), a: std.mem.Allocator, base: u32, i: u8) !void {
    try appendInt(out, a, base + 8);
    try out.appendSlice(a, ";5;");
    try appendInt(out, a, i);
}

fn appendBasic(out: *std.ArrayList(u8), a: std.mem.Allocator, base: u32, i: u8) !void {
    try appendInt(out, a, if (i < 8) base + i else base + 60 + i - 8);
}

fn isColorParam(n: u32) bool {
    return (n >= 30 and n <= 39) or (n >= 40 and n <= 49) or (n >= 90 and n <= 97) or (n >= 100 and n <= 107);
}

/// Rewrites the SGR parameters `params` (the bytes between "ESC [" and "m") for
/// p. Returns null when the whole sequence should be dropped.
fn rewriteSgr(out: *std.ArrayList(u8), a: std.mem.Allocator, p: Profile, params: []const u8) !bool {
    if (params.len == 0) {
        // "ESC [ m" is a full reset; keep it unless styling is off entirely.
        return p != .no_tty;
    }
    var nums: [32]u32 = undefined;
    var n: usize = 0;
    var it = std.mem.splitAny(u8, params, ";:");
    while (it.next()) |f| {
        if (n == nums.len) return error.TooManyParams;
        nums[n] = std.fmt.parseInt(u32, f, 10) catch 0;
        n += 1;
    }
    if (p == .no_tty) return false;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const v = nums[i];
        if ((v == 38 or v == 48) and i + 1 < n) {
            const base: u32 = if (v == 38) 30 else 40;
            if (nums[i + 1] == 2 and i + 4 < n) {
                const c = [3]u8{ @truncate(nums[i + 2]), @truncate(nums[i + 3]), @truncate(nums[i + 4]) };
                if (p != .ascii) try appendColor(out, a, p, base, c, null);
                i += 4;
                continue;
            }
            if (nums[i + 1] == 5 and i + 2 < n) {
                if (p != .ascii) try appendColor(out, a, p, base, null, @truncate(nums[i + 2]));
                i += 2;
                continue;
            }
        }
        if (p == .ascii and isColorParam(v)) continue;
        if (out.items.len > 0) try out.append(a, ';');
        try appendInt(out, a, v);
    }
    return out.items.len > 0;
}

/// s with every SGR sequence fitted to p. Other escape sequences pass through.
pub fn downsample(a: std.mem.Allocator, s: []const u8, p: Profile) ![]const u8 {
    if (p == .truecolor) return s;
    var out: std.ArrayList(u8) = try .initCapacity(a, s.len);
    var params: std.ArrayList(u8) = .empty;
    defer params.deinit(a);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == 0x1b and i + 1 < s.len and s[i + 1] == '[') {
            var j = i + 2;
            while (j < s.len and ((s[j] >= '0' and s[j] <= '9') or s[j] == ';' or s[j] == ':')) j += 1;
            if (j < s.len and s[j] == 'm') {
                params.clearRetainingCapacity();
                if (try rewriteSgr(&params, a, p, s[i + 2 .. j])) {
                    try out.appendSlice(a, "\x1b[");
                    try out.appendSlice(a, params.items);
                    try out.append(a, 'm');
                }
                i = j + 1;
                continue;
            }
        }
        try out.append(a, s[i]);
        i += 1;
    }
    return out.toOwnedSlice(a);
}

// ───────────────────────── tests ─────────────────────────

const t = std.testing;

test "colour reduction matches x/ansi" {
    // testdata/golden/colors.txt: "rrggbb idx256 idx16" from the Go version.
    const data = try std.Io.Dir.cwd().readFileAlloc(t.io, "testdata/golden/colors.txt", t.allocator, .limited(1 << 20));
    defer t.allocator.free(data);
    var lines = std.mem.tokenizeScalar(u8, data, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        const hex = try std.fmt.parseInt(u32, f.next().?, 16);
        const want256 = try std.fmt.parseInt(u8, f.next().?, 10);
        const want16 = try std.fmt.parseInt(u8, f.next().?, 10);
        const rgb = [3]u8{ @truncate(hex >> 16), @truncate(hex >> 8), @truncate(hex) };
        t.expectEqual(want256, convert256(rgb)) catch |e| {
            std.debug.print("256 for {s}\n", .{line});
            return e;
        };
        try t.expectEqual(want16, convert16(rgb));
        n += 1;
    }
    try t.expect(n > 1000);
}

test "SGR downsampling per profile" {
    const a = t.allocator;
    const s = "\x1b[1;38;2;199;93;43mYes\x1b[m \x1b[38;2;6;6;7;48;2;255;255;255mx";
    const cases = [_]struct { p: Profile, want: []const u8 }{
        .{ .p = .truecolor, .want = s },
        .{ .p = .ansi256, .want = "\x1b[1;38;5;166mYes\x1b[m \x1b[38;5;232;48;5;231mx" },
        .{ .p = .ansi, .want = "\x1b[1;91mYes\x1b[m \x1b[30;107mx" },
        .{ .p = .ascii, .want = "\x1b[1mYes\x1b[m x" },
        .{ .p = .no_tty, .want = "Yes x" },
    };
    for (cases) |c| {
        const got = try downsample(a, s, c.p);
        defer if (got.ptr != s.ptr) a.free(got);
        try t.expectEqualStrings(c.want, got);
    }
}

var fake_env: []const [2][]const u8 = &.{};
fn fakeGet(name: []const u8) ?[]const u8 {
    for (fake_env) |kv| if (std.mem.eql(u8, kv[0], name)) return kv[1];
    return null;
}

test "colour profile from the environment" {
    const cases = [_]struct { env: []const [2][]const u8, want: Profile }{
        .{ .env = &.{.{ "TERM", "linux" }}, .want = .ansi },
        .{ .env = &.{.{ "TERM", "xterm-256color" }}, .want = .ansi256 },
        .{ .env = &.{ .{ "TERM", "xterm-256color" }, .{ "COLORTERM", "truecolor" } }, .want = .truecolor },
        .{ .env = &.{ .{ "TERM", "tmux-256color" }, .{ "COLORTERM", "truecolor" } }, .want = .ansi256 },
        .{ .env = &.{.{ "TERM", "foot" }}, .want = .truecolor },
        .{ .env = &.{.{ "TERM", "dumb" }}, .want = .no_tty },
        .{ .env = &.{}, .want = .no_tty },
        .{ .env = &.{ .{ "TERM", "xterm-256color" }, .{ "NO_COLOR", "1" } }, .want = .ascii },
    };
    for (cases) |c| {
        fake_env = c.env;
        try t.expectEqual(c.want, detect(fakeGet));
    }
}
