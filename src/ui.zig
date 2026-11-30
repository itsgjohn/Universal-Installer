// ui.zig: palette, glyphs and the small string helpers the screens are built
// from. Rendered strings live in the frame arena: screens never free them, the
// caller resets the arena after drawing.
const std = @import("std");
const style = @import("style.zig");
const wd = @import("width.zig");
const app = @import("app.zig");
const i18n = @import("i18n.zig");

pub const Rgb = style.Rgb;
pub const Style = style.Style;
pub const Pos = style.Pos;

/// The one place the product is named. The block-art wordmarks below spell it
/// too and have to be redrawn if it changes.
pub const product_name = "Void";

// ───────────────────────── palette ─────────────────────────
pub const c_bg = style.rgb(0x060607);
pub const c_text = style.rgb(0xeae2d5);
pub const c_sub = style.rgb(0x8c857a);
pub const c_dim = style.rgb(0x3a3630);
pub const c_brand = style.rgb(0xc75d2b);
pub const c_blue = style.rgb(0x8c857a);
pub const c_green = style.rgb(0x88a57d);
pub const c_yell = style.rgb(0xc79a5b);
pub const c_mauve = style.rgb(0xc75d2b);
pub const c_red = style.rgb(0xb24a38);

/// The frame arena.
pub var fa: std.mem.Allocator = undefined;

const oom = app.oom;

// ───────────────────────── strings ─────────────────────────
pub fn fmt(comptime format: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(fa, format, args) catch oom();
}

pub fn cat(parts: []const []const u8) []const u8 {
    return std.mem.concat(fa, u8, parts) catch oom();
}

pub fn rep(s: []const u8, n: i64) []const u8 {
    if (n <= 0) return "";
    const count: usize = @intCast(n);
    const out = fa.alloc(u8, s.len * count) catch oom();
    for (0..count) |i| @memcpy(out[i * s.len ..][0..s.len], s);
    return out;
}

pub fn spaces(n: i64) []const u8 {
    return rep(" ", n);
}

pub fn joinSep(parts: []const []const u8, sep: []const u8) []const u8 {
    return std.mem.join(fa, sep, parts) catch oom();
}

pub fn splitLines(s: []const u8) [][]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l| list.append(fa, l) catch oom();
    return list.items;
}

/// A string builder over the frame arena.
pub const Buf = struct {
    list: std.ArrayList(u8) = .empty,

    pub fn add(b: *Buf, parts: []const []const u8) void {
        for (parts) |p| b.list.appendSlice(fa, p) catch oom();
    }
    pub fn str(b: *const Buf) []const u8 {
        return b.list.items;
    }
};

/// A list of lines over the frame arena.
pub const Lines = struct {
    list: std.ArrayList([]const u8) = .empty,

    pub fn add(l: *Lines, lines: []const []const u8) void {
        l.list.appendSlice(fa, lines) catch oom();
    }
    pub fn items(l: *const Lines) [][]const u8 {
        return l.list.items;
    }
    pub fn join(l: *const Lines) []const u8 {
        return joinSep(l.list.items, "\n");
    }
};

pub fn trimRightNewlines(s: []const u8) []const u8 {
    return std.mem.trimEnd(u8, s, "\n");
}

// ───────────────────────── styling ─────────────────────────
pub fn sty() Style {
    return Style.init();
}

pub fn render(s: Style, text: []const u8) []const u8 {
    return s.render(fa, text) catch oom();
}

pub fn fg(c: Rgb, s: []const u8) []const u8 {
    return render(sty().foreground(c), s);
}

pub fn bold(c: Rgb, s: []const u8) []const u8 {
    return render(sty().foreground(c).bold(true), s);
}

/// Display width of a block: its widest line.
pub fn dw(s: []const u8) i64 {
    return @intCast(wd.width(s));
}

pub fn height(s: []const u8) i64 {
    return @intCast(wd.height(s));
}

fn size(n: i64) usize {
    return if (n < 0) 0 else @intCast(n);
}

pub fn joinHorizontal(pos: Pos, strs: []const []const u8) []const u8 {
    return style.joinHorizontal(fa, pos, strs) catch oom();
}

pub fn joinVertical(pos: Pos, strs: []const []const u8) []const u8 {
    return style.joinVertical(fa, pos, strs) catch oom();
}

pub fn placeHorizontal(w: i64, pos: Pos, s: []const u8) []const u8 {
    return style.placeHorizontal(fa, size(w), pos, s) catch oom();
}

/// Centres a block in a w×h box.
pub fn center(w: i64, h: i64, s: []const u8) []const u8 {
    return style.place(fa, size(w), size(h), .center, .center, s) catch oom();
}

/// ANSI-aware cut to w columns, ending in tail when something was cut.
pub fn truncate(s: []const u8, w: i64, tail: []const u8) []const u8 {
    return wd.truncate(fa, s, size(w), tail) catch oom();
}

/// Cuts plain text rune by rune until it and an ellipsis fit w columns.
pub fn truncW(s: []const u8, w: i64) []const u8 {
    if (w <= 0) return "";
    if (dw(s) <= w) return s;
    var end = s.len;
    while (end > 0 and dw(s[0..end]) + 1 > w) {
        end -= 1;
        while (end > 0 and s[end] & 0xC0 == 0x80) end -= 1;
    }
    return cat(&.{ s[0..end], "…" });
}

pub fn padTo(s: []const u8, w: i64) []const u8 {
    const d = dw(s);
    if (d < w) return cat(&.{ s, spaces(w - d) });
    return s;
}

pub fn padLines(s: []const u8, w: i64) []const u8 {
    const ls = splitLines(s);
    for (ls) |*l| l.* = padTo(l.*, w);
    return joinSep(ls, "\n");
}

pub fn clamp(v: i64, lo: i64, hi: i64) i64 {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

/// Pads s with spaces on the right to n runes (Go: %-*s).
pub fn leftAlign(s: []const u8, n: i64) []const u8 {
    const len: i64 = @intCast(std.unicode.utf8CountCodepoints(s) catch s.len);
    return cat(&.{ s, spaces(n - len) });
}

/// Pads s with spaces on the left to n runes (Go: %*s).
pub fn rightAlign(s: []const u8, n: i64) []const u8 {
    const len: i64 = @intCast(std.unicode.utf8CountCodepoints(s) catch s.len);
    return cat(&.{ spaces(n - len), s });
}

/// The byte slices of each rune of s.
pub fn runes(s: []const u8) [][]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const n = wd.decode(s, i).len;
        list.append(fa, s[i .. i + n]) catch oom();
        i += n;
    }
    return list.items;
}

/// A byte count in both units the partition UI needs: binary GiB (what the
/// layout math uses) and decimal GB (what the drive is sold as), so a 500 GB
/// drive never looks like it shrank.
pub fn humanSize(bytes: i64) []const u8 {
    if (bytes <= 0) return i18n.t("unknown size");
    const b: f64 = @floatFromInt(bytes);
    return fmt("{d:.1} GiB ({d:.0} GB)", .{ b / (1 << 30), b / 1e9 });
}

// ───────────────────────── glyphs / fallback ─────────────────────────
// Colours are reduced to what the terminal supports when drawing (term.zig).
// Glyphs need their own fallback: `ascii` swaps box drawing, blocks and
// markers to plain ASCII for dumb or non-UTF-8 consoles; `nerd` gates
// Private-Use icons.
pub const Glyphs = struct {
    check: []const u8 = "✓",
    pend: []const u8 = "·",
    cur_step: []const u8 = "▸ ",
    sel_cur: []const u8 = "▌ ",
    prompt: []const u8 = "❯ ",
    caret: []const u8 = "▏",
    mark: []const u8 = "▲",
    on: []const u8 = "● on ",
    off: []const u8 = "○ off",
    full: []const u8 = "█",
    empty: []const u8 = "░",
    ok_text: []const u8 = "✓",
    bad: []const u8 = "✗",
    spin: []const []const u8 = &.{ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" },
};

pub const ascii_glyphs: Glyphs = .{
    .check = "+",
    .pend = ".",
    .cur_step = "> ",
    .sel_cur = "> ",
    .prompt = "> ",
    .caret = "_",
    .mark = "^",
    .on = "[x]on ",
    .off = "[ ]off",
    .full = "#",
    .empty = "-",
    .ok_text = "OK",
    .bad = "x",
    .spin = &.{ "|", "/", "-", "\\" },
};

pub var ascii = false;
pub var nerd = true;
pub var g: Glyphs = .{};

pub fn initGlyphs() void {
    const t = app.getenv("TERM");
    ascii = app.getenv("VOID_ASCII").len > 0 or t.len == 0 or
        std.mem.eql(u8, t, "dumb") or std.mem.eql(u8, t, "vt100");
    // The Linux framebuffer console renders boxes and blocks but no PUA icons.
    nerd = !ascii and !std.mem.eql(u8, t, "linux");
    g = if (ascii) ascii_glyphs else .{};
}

pub fn ruleCh() []const u8 {
    return if (ascii) "-" else "─";
}

pub fn border() style.Border {
    return if (ascii) style.ascii_border else style.normal_border;
}

pub fn borderDouble() style.Border {
    return if (ascii) style.ascii_border else style.double_border;
}
