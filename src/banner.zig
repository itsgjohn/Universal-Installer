// banner.zig: the gradient and the wordmarks.
const std = @import("std");
const ui = @import("ui.zig");
const style = @import("style.zig");

const grad_a = [3]f64{ 0xF2, 0x56, 0x23 };
const grad_b = [3]f64{ 0xFF, 0xD2, 0x4A };

pub fn gradColor(t_in: f64) ui.Rgb {
    const t = std.math.clamp(t_in, 0, 1);
    var c: ui.Rgb = undefined;
    for (0..3) |i| c[i] = @intFromFloat(grad_a[i] + (grad_b[i] - grad_a[i]) * t);
    return c;
}

/// gradColor(i / (n-1)).
pub fn gradStep(i: i64, n: i64) ui.Rgb {
    return gradColor(@as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n - 1)));
}

const small_rows = [_][]const u8{
    "█ █ █▀█ ▀█▀ █▀▄",
    "▀▄▀ █ █  █  █ █",
    " ▀  ▀▀▀ ▀▀▀ ▀▀ ",
};
pub const small_w = 15;

/// The wordmark for consoles without block glyphs: "V O I D".
const spaced_name = blk: {
    var out: [ui.product_name.len * 2 - 1]u8 = undefined;
    for (ui.product_name, 0..) |ch, i| {
        out[i * 2] = std.ascii.toUpper(ch);
        if (i * 2 + 1 < out.len) out[i * 2 + 1] = ' ';
    }
    break :blk out;
};

/// The ASCII-fallback wordmark.
pub fn wordmark(dim: bool) []const u8 {
    var b: ui.Buf = .{};
    for (0..spaced_name.len) |i| {
        const ch = spaced_name[i..][0..1];
        const c = if (dim) ui.c_dim else gradStep(@intCast(i), spaced_name.len);
        b.add(&.{ui.fg(c, ch)});
    }
    return b.str();
}

pub fn smallBanner(phase: i64) []const []const u8 {
    var out: ui.Lines = .{};
    if (ui.ascii) {
        out.add(&.{wordmark(false)});
        return out.items();
    }
    for (small_rows) |row| {
        var b: ui.Buf = .{};
        for (ui.runes(row), 0..) |ch, i| {
            const idx = @rem(@as(i64, @intCast(i)) + phase, small_w);
            b.add(&.{ui.fg(gradStep(idx, small_w), ch)});
        }
        out.add(&.{b.str()});
    }
    return out.items();
}

const big_letters = [_][5][]const u8{
    .{ "█   █", "█   █", "█   █", " █ █ ", "  █  " },
    .{ "█████", "█   █", "█   █", "█   █", "█████" },
    .{ "█████", "  █  ", "  █  ", "  █  ", "█████" },
    .{ "████ ", "█   █", "█   █", "█   █", "████ " },
};

const big_rows = blk: {
    var rows: [5][]const u8 = undefined;
    for (0..5) |r| {
        var row: []const u8 = big_letters[0][r];
        for (big_letters[1..]) |letter| row = row ++ " " ++ letter[r];
        rows[r] = row;
    }
    break :blk rows;
};

pub fn bigBanner(reveal: f64, phase: i64) []const []const u8 {
    var out: ui.Lines = .{};
    if (ui.ascii) {
        const cut: i64 = @intFromFloat(reveal * @as(f64, @floatFromInt(spaced_name.len + 1)));
        var b: ui.Buf = .{};
        for (0..spaced_name.len) |i| {
            const ch = spaced_name[i..][0..1];
            const n: i64 = @intCast(i);
            b.add(&.{ui.fg(if (n <= cut) gradStep(n, spaced_name.len) else ui.c_dim, ch)});
        }
        out.add(&.{ "", b.str(), "" });
        return out.items();
    }
    const total = ui.dw(big_rows[0]);
    const cut: i64 = @intFromFloat(reveal * @as(f64, @floatFromInt(total + 3)));
    for (big_rows) |row| {
        var b: ui.Buf = .{};
        for (ui.runes(row), 0..) |ch, i| {
            if (std.mem.eql(u8, ch, " ")) {
                b.add(&.{" "});
                continue;
            }
            const n: i64 = @intCast(i);
            const c = if (n <= cut) gradStep(@rem(n + phase, total), total) else ui.c_dim;
            b.add(&.{ui.fg(c, ch)});
        }
        out.add(&.{b.str()});
    }
    return out.items();
}

/// The wordmark as a dim, slowly shimmering backdrop for the welcome screen.
pub fn faintBig(phase: i64) []const []const u8 {
    var out: ui.Lines = .{};
    if (ui.ascii) {
        out.add(&.{ "", wordmark(true), "" });
        return out.items();
    }
    const total = ui.dw(big_rows[0]);
    for (big_rows) |row| {
        var b: ui.Buf = .{};
        for (ui.runes(row), 0..) |ch, i| {
            if (std.mem.eql(u8, ch, " ")) {
                b.add(&.{" "});
                continue;
            }
            const n: i64 = @intCast(i);
            const t = @as(f64, @floatFromInt(@rem(n + phase, total))) / @as(f64, @floatFromInt(total - 1));
            const c = ui.Rgb{
                @intFromFloat(0x39 + (0x52 - 0x39) * t),
                @intFromFloat(0x2c + (0x3e - 0x2c) * t),
                @intFromFloat(0x24 + (0x2a - 0x24) * t),
            };
            b.add(&.{ui.fg(c, ch)});
        }
        out.add(&.{b.str()});
    }
    return out.items();
}
