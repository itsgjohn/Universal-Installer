// style.zig: the subset of lipgloss (v2.0.2) the screens use, ported so the
// output matches it byte for byte: styles (colours, bold, faint, padding,
// width with word wrap, height, alignment, borders), join and place.
//
// Every function returns a newly allocated string owned by the caller.
// Screens render into a per-frame arena, so they never free piecemeal.
//
// Not ported (unused by the screens): margins, max width/height, italic,
// underline, reverse, blink, strikethrough, hyperlinks, inline mode, border
// gradients, custom whitespace, per-side borders. Width-wrapping assumes
// plain input; lipgloss would also re-open styles across wrapped lines.
const std = @import("std");
const wd = @import("width.zig");
const Allocator = std.mem.Allocator;

pub const Rgb = [3]u8;

pub fn rgb(hex: u24) Rgb {
    return .{ @truncate(hex >> 16), @truncate(hex >> 8), @truncate(hex) };
}

/// A position along an axis. For vertical use, `left` is top and `right` is
/// bottom (lipgloss uses the same numbers for both).
pub const Pos = enum {
    left,
    center,
    right,

    pub const top: Pos = .left;
    pub const bottom: Pos = .right;

    /// Go's int(math.Round(n * pos)) for pos 0, 0.5 and 1. Round goes half
    /// away from zero, so the centre split of an odd n is its larger half.
    fn split(p: Pos, n: usize) usize {
        return switch (p) {
            .left => 0,
            .center => (n + 1) / 2,
            .right => n,
        };
    }
};

pub const Border = struct {
    top: []const u8,
    bottom: []const u8,
    left: []const u8,
    right: []const u8,
    top_left: []const u8,
    top_right: []const u8,
    bottom_left: []const u8,
    bottom_right: []const u8,
};

pub const normal_border: Border = .{ .top = "─", .bottom = "─", .left = "│", .right = "│", .top_left = "┌", .top_right = "┐", .bottom_left = "└", .bottom_right = "┘" };
pub const double_border: Border = .{ .top = "═", .bottom = "═", .left = "║", .right = "║", .top_left = "╔", .top_right = "╗", .bottom_left = "╚", .bottom_right = "╝" };
pub const ascii_border: Border = .{ .top = "-", .bottom = "-", .left = "|", .right = "|", .top_left = "+", .top_right = "+", .bottom_left = "+", .bottom_right = "+" };

/// An SGR attribute list as lipgloss builds it (ansi.Style): empty means "no
/// styling", and styled text is "ESC[<attrs>m" + text + "ESC[m".
const Sgr = struct {
    buf: [64]u8 = undefined,
    len: usize = 0,

    fn add(s: *Sgr, comptime fmt: []const u8, args: anytype) void {
        if (s.len > 0) {
            s.buf[s.len] = ';';
            s.len += 1;
        }
        const out = std.fmt.bufPrint(s.buf[s.len..], fmt, args) catch unreachable;
        s.len += out.len;
    }

    fn color(s: *Sgr, base: u8, c: Rgb) void {
        s.add("{d};2;{d};{d};{d}", .{ base, c[0], c[1], c[2] });
    }

    fn styled(s: *const Sgr, out: *std.ArrayList(u8), gpa: Allocator, text: []const u8) !void {
        if (s.len == 0) return out.appendSlice(gpa, text);
        try out.appendSlice(gpa, "\x1b[");
        try out.appendSlice(gpa, s.buf[0..s.len]);
        try out.append(gpa, 'm');
        try out.appendSlice(gpa, text);
        try out.appendSlice(gpa, "\x1b[m");
    }
};

fn appendSpaces(out: *std.ArrayList(u8), gpa: Allocator, n: usize) !void {
    try out.appendNTimes(gpa, ' ', n);
}

fn styledSpaces(out: *std.ArrayList(u8), gpa: Allocator, sgr: *const Sgr, n: usize) !void {
    if (sgr.len == 0) return appendSpaces(out, gpa, n);
    var tmp: [256]u8 = undefined;
    if (n <= tmp.len) {
        @memset(tmp[0..n], ' ');
        return sgr.styled(out, gpa, tmp[0..n]);
    }
    const sp = try gpa.alloc(u8, n);
    defer gpa.free(sp);
    @memset(sp, ' ');
    try sgr.styled(out, gpa, sp);
}

fn replaceAlloc(gpa: Allocator, s: []const u8, needle: []const u8, repl: []const u8) ![]u8 {
    const n = std.mem.replacementSize(u8, s, needle, repl);
    const out = try gpa.alloc(u8, n);
    _ = std.mem.replace(u8, s, needle, repl, out);
    return out;
}

/// A style, built by chaining: Style.init().foreground(c).bold().render(...).
pub const Style = struct {
    fg_color: ?Rgb = null,
    bg_color: ?Rgb = null,
    is_bold: bool = false,
    is_faint: bool = false,
    w: usize = 0,
    h: usize = 0,
    align_h: Pos = .left,
    pad_top: usize = 0,
    pad_right: usize = 0,
    pad_bottom: usize = 0,
    pad_left: usize = 0,
    brd: ?Border = null,
    brd_fg: ?Rgb = null,
    /// lipgloss returns the text untouched (apart from tabs) when no
    /// property was ever set, even one set to zero.
    any: bool = false,

    pub fn init() Style {
        return .{};
    }
    pub fn foreground(s: Style, c: Rgb) Style {
        var r = s;
        r.fg_color = c;
        r.any = true;
        return r;
    }
    pub fn background(s: Style, c: Rgb) Style {
        var r = s;
        r.bg_color = c;
        r.any = true;
        return r;
    }
    pub fn bold(s: Style, on: bool) Style {
        var r = s;
        r.is_bold = on;
        r.any = true;
        return r;
    }
    pub fn faint(s: Style, on: bool) Style {
        var r = s;
        r.is_faint = on;
        r.any = true;
        return r;
    }
    pub fn width(s: Style, n: usize) Style {
        var r = s;
        r.w = n;
        r.any = true;
        return r;
    }
    pub fn height(s: Style, n: usize) Style {
        var r = s;
        r.h = n;
        r.any = true;
        return r;
    }
    pub fn alignH(s: Style, p: Pos) Style {
        var r = s;
        r.align_h = p;
        r.any = true;
        return r;
    }
    /// Padding(vertical, horizontal), as lipgloss's two-argument form.
    pub fn padding(s: Style, v: usize, hz: usize) Style {
        var r = s;
        r.pad_top = v;
        r.pad_bottom = v;
        r.pad_left = hz;
        r.pad_right = hz;
        r.any = true;
        return r;
    }
    pub fn border(s: Style, b: Border) Style {
        var r = s;
        r.brd = b;
        r.any = true;
        return r;
    }
    pub fn borderFg(s: Style, c: Rgb) Style {
        var r = s;
        r.brd_fg = c;
        r.any = true;
        return r;
    }

    fn borderSizes(s: Style) struct { h: usize, v: usize } {
        const b = s.brd orelse return .{ .h = 0, .v = 0 };
        return .{ .h = maxRuneWidth(b.left) + maxRuneWidth(b.right), .v = 2 };
    }

    /// Renders text with this style (Go: Style.Render).
    pub fn render(s: Style, gpa: Allocator, text: []const u8) ![]u8 {
        const detabbed = try replaceAlloc(gpa, text, "\t", "    ");
        if (!s.any) return detabbed;
        var str = detabbed;
        defer gpa.free(str);
        {
            const t = try replaceAlloc(gpa, str, "\r\n", "\n");
            gpa.free(str);
            str = t;
        }

        var te: Sgr = .{};
        if (s.is_bold) te.add("1", .{});
        if (s.is_faint) te.add("2", .{});
        if (s.fg_color) |c| te.color(38, c);
        if (s.bg_color) |c| te.color(48, c);
        var ws: Sgr = .{}; // whitespace (padding, alignment) gets only the background
        if (s.bg_color) |c| ws.color(48, c);

        const bs = s.borderSizes();
        const width_i: isize = @as(isize, @intCast(s.w)) - @as(isize, @intCast(bs.h));
        const height_i: isize = @as(isize, @intCast(s.h)) - @as(isize, @intCast(bs.v));

        // Word wrap.
        if (width_i > 0) {
            const at = width_i - @as(isize, @intCast(s.pad_left + s.pad_right));
            const wrapped = try wd.wrap(gpa, str, if (at < 1) 0 else @intCast(at));
            gpa.free(str);
            str = wrapped;
        }

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);

        // Core text, line by line.
        {
            var it = std.mem.splitScalar(u8, str, '\n');
            var first = true;
            while (it.next()) |line| {
                if (!first) try out.append(gpa, '\n');
                first = false;
                try te.styled(&out, gpa, line);
            }
            try swap(gpa, &str, &out);
        }

        // Padding.
        if (s.pad_left > 0 or s.pad_right > 0) {
            var it = std.mem.splitScalar(u8, str, '\n');
            var first = true;
            while (it.next()) |line| {
                if (!first) try out.append(gpa, '\n');
                first = false;
                if (s.pad_left > 0) try styledSpaces(&out, gpa, &ws, s.pad_left);
                try out.appendSlice(gpa, line);
                if (s.pad_right > 0) try styledSpaces(&out, gpa, &ws, s.pad_right);
            }
            try swap(gpa, &str, &out);
        }
        if (s.pad_top > 0 or s.pad_bottom > 0) {
            try out.appendNTimes(gpa, '\n', s.pad_top);
            try out.appendSlice(gpa, str);
            try out.appendNTimes(gpa, '\n', s.pad_bottom);
            try swap(gpa, &str, &out);
        }

        // Height (top alignment: lipgloss's default).
        if (height_i > 0) {
            const lines: isize = @intCast(wd.height(str));
            if (height_i > lines) {
                try out.appendSlice(gpa, str);
                try out.appendNTimes(gpa, '\n', @intCast(height_i - lines));
                try swap(gpa, &str, &out);
            }
        }

        // Horizontal alignment, which also pads short lines to equal width.
        if (std.mem.indexOfScalar(u8, str, '\n') != null or width_i != 0) {
            const widest = wd.width(str);
            var it = std.mem.splitScalar(u8, str, '\n');
            var first = true;
            while (it.next()) |line| {
                if (!first) try out.append(gpa, '\n');
                first = false;
                const lw = wd.stringWidth(line);
                var short: usize = widest - lw;
                const total: isize = @intCast(short + lw);
                if (width_i > total) short += @intCast(width_i - total);
                if (short == 0) {
                    try out.appendSlice(gpa, line);
                    continue;
                }
                switch (s.align_h) {
                    .right => {
                        try styledSpaces(&out, gpa, &ws, short);
                        try out.appendSlice(gpa, line);
                    },
                    .center => {
                        const left = short / 2;
                        try styledSpaces(&out, gpa, &ws, left);
                        try out.appendSlice(gpa, line);
                        try styledSpaces(&out, gpa, &ws, short - left);
                    },
                    .left => {
                        try out.appendSlice(gpa, line);
                        try styledSpaces(&out, gpa, &ws, short);
                    },
                }
            }
            try swap(gpa, &str, &out);
        }

        if (s.brd) |b| {
            try s.applyBorder(gpa, b, str, &out);
            try swap(gpa, &str, &out);
        }

        const result = str;
        str = try gpa.alloc(u8, 0); // the deferred free now frees this
        return result;
    }

    fn applyBorder(s: Style, gpa: Allocator, b: Border, str: []const u8, out: *std.ArrayList(u8)) !void {
        var sgr: Sgr = .{};
        if (s.brd_fg) |c| sgr.color(38, c);
        const w = wd.width(str) + maxRuneWidth(b.left) + maxRuneWidth(b.right);

        try horizontalEdge(out, gpa, &sgr, firstRune(b.top_left), b.top, firstRune(b.top_right), w);
        try out.append(gpa, '\n');
        var it = std.mem.splitScalar(u8, str, '\n');
        var li: usize = 0;
        var ri: usize = 0;
        var first = true;
        while (it.next()) |line| {
            if (!first) try out.append(gpa, '\n');
            first = false;
            try sgr.styled(out, gpa, nthRune(b.left, &li));
            try out.appendSlice(gpa, line);
            try sgr.styled(out, gpa, nthRune(b.right, &ri));
        }
        try out.append(gpa, '\n');
        try horizontalEdge(out, gpa, &sgr, firstRune(b.bottom_left), b.bottom, firstRune(b.bottom_right), w);
    }
};

fn swap(gpa: Allocator, str: *[]u8, out: *std.ArrayList(u8)) !void {
    gpa.free(str.*);
    str.* = try out.toOwnedSlice(gpa);
}

fn firstRune(s: []const u8) []const u8 {
    if (s.len == 0) return s;
    return s[0..wd.decode(s, 0).len];
}

/// The rune at byte offset idx.*, then advances idx.* cyclically.
fn nthRune(s: []const u8, idx: *usize) []const u8 {
    if (idx.* >= s.len) idx.* = 0;
    const n = wd.decode(s, idx.*).len;
    const r = s[idx.* .. idx.* + n];
    idx.* += n;
    if (idx.* >= s.len) idx.* = 0;
    return r;
}

fn maxRuneWidth(s: []const u8) usize {
    var max: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const d = wd.decode(s, i);
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(d.cp, &buf) catch 1;
        max = @max(max, wd.stringWidth(buf[0..n]));
        i += d.len;
    }
    return max;
}

fn horizontalEdge(out: *std.ArrayList(u8), gpa: Allocator, sgr: *const Sgr, left: []const u8, middle_in: []const u8, right: []const u8, w: usize) !void {
    var edge: std.ArrayList(u8) = .empty;
    defer edge.deinit(gpa);
    const middle = if (middle_in.len == 0) " " else middle_in;
    try edge.appendSlice(gpa, left);
    const lw = wd.stringWidth(left);
    const rw = wd.stringWidth(right);
    var i: usize = 0;
    var j: usize = 0;
    while (i + lw + rw < w) {
        const n = wd.decode(middle, j).len;
        const r = middle[j .. j + n];
        try edge.appendSlice(gpa, r);
        i += wd.stringWidth(r);
        j += n;
        if (j >= middle.len) j = 0;
    }
    try edge.appendSlice(gpa, right);
    try sgr.styled(out, gpa, edge.items);
}

fn splitLines(gpa: Allocator, s: []const u8) !std.ArrayList([]const u8) {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l| try lines.append(gpa, l);
    return lines;
}

/// Joins blocks side by side, aligning shorter ones vertically by `pos`
/// (Go: lipgloss.JoinHorizontal).
pub fn joinHorizontal(gpa: Allocator, pos: Pos, strs: []const []const u8) ![]u8 {
    if (strs.len == 0) return gpa.dupe(u8, "");
    if (strs.len == 1) return gpa.dupe(u8, strs[0]);
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const blocks = try arena.alloc([]const []const u8, strs.len);
    const widths = try arena.alloc(usize, strs.len);
    var max_h: usize = 0;
    for (strs, 0..) |s, i| {
        const detab = try replaceAlloc(arena, s, "\t", "    ");
        const lines = try splitLines(arena, detab);
        blocks[i] = lines.items;
        widths[i] = wd.width(detab);
        max_h = @max(max_h, lines.items.len);
    }
    for (blocks) |*blk| {
        if (blk.len >= max_h) continue;
        const n = max_h - blk.len;
        const padded = try arena.alloc([]const u8, max_h);
        @memset(padded, "");
        // Go: split = round(n*pos); `split` empty lines go above.
        const above = switch (pos) {
            .left => 0,
            .right => n,
            .center => Pos.center.split(n),
        };
        @memcpy(padded[above .. above + blk.len], blk.*);
        blk.* = padded;
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (0..max_h) |row| {
        for (blocks, 0..) |blk, j| {
            try out.appendSlice(gpa, blk[row]);
            try appendSpaces(&out, gpa, widths[j] -| wd.stringWidth(blk[row]));
        }
        if (row < max_h - 1) try out.append(gpa, '\n');
    }
    return out.toOwnedSlice(gpa);
}

/// Stacks blocks, aligning narrower lines horizontally by `pos`
/// (Go: lipgloss.JoinVertical).
pub fn joinVertical(gpa: Allocator, pos: Pos, strs: []const []const u8) ![]u8 {
    if (strs.len == 0) return gpa.dupe(u8, "");
    if (strs.len == 1) return gpa.dupe(u8, strs[0]);
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var max_w: usize = 0;
    const detabbed = try arena.alloc([]const u8, strs.len);
    for (strs, 0..) |s, i| {
        detabbed[i] = try replaceAlloc(arena, s, "\t", "    ");
        max_w = @max(max_w, wd.width(detabbed[i]));
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (detabbed, 0..) |s, i| {
        var it = std.mem.splitScalar(u8, s, '\n');
        while (it.next()) |line| {
            const w = max_w - wd.stringWidth(line);
            switch (pos) {
                .left => {
                    try out.appendSlice(gpa, line);
                    try appendSpaces(&out, gpa, w);
                },
                .right => {
                    try appendSpaces(&out, gpa, w);
                    try out.appendSlice(gpa, line);
                },
                .center => {
                    const left = Pos.center.split(w);
                    try appendSpaces(&out, gpa, left);
                    try out.appendSlice(gpa, line);
                    try appendSpaces(&out, gpa, w - left);
                },
            }
            if (!(i == strs.len - 1 and it.peek() == null)) try out.append(gpa, '\n');
        }
    }
    return out.toOwnedSlice(gpa);
}

/// Places a block in a row `width` wide (Go: lipgloss.PlaceHorizontal).
pub fn placeHorizontal(gpa: Allocator, width: usize, pos: Pos, s_in: []const u8) ![]u8 {
    const s = try replaceAlloc(gpa, s_in, "\t", "    ");
    defer gpa.free(s);
    const content_w = wd.width(s);
    if (width <= content_w) return gpa.dupe(u8, s_in);
    const gap = width - content_w;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var it = std.mem.splitScalar(u8, s, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try out.append(gpa, '\n');
        first = false;
        const total = gap + (content_w - wd.stringWidth(line));
        switch (pos) {
            .left => {
                try out.appendSlice(gpa, line);
                try appendSpaces(&out, gpa, total);
            },
            .right => {
                try appendSpaces(&out, gpa, total);
                try out.appendSlice(gpa, line);
            },
            .center => {
                const right = Pos.center.split(total);
                try appendSpaces(&out, gpa, total - right);
                try out.appendSlice(gpa, line);
                try appendSpaces(&out, gpa, right);
            },
        }
    }
    return out.toOwnedSlice(gpa);
}

/// Places a block in a column `height` tall (Go: lipgloss.PlaceVertical).
pub fn placeVertical(gpa: Allocator, height: usize, pos: Pos, s: []const u8) ![]u8 {
    const content_h = wd.height(s);
    if (height <= content_h) return gpa.dupe(u8, s);
    const gap = height - content_h;
    const w = blk: {
        const d = try replaceAlloc(gpa, s, "\t", "    ");
        defer gpa.free(d);
        break :blk wd.width(d);
    };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const above: usize, const below: usize = switch (pos) {
        .left => .{ 0, gap },
        .right => .{ gap, 0 },
        .center => .{ gap - Pos.center.split(gap), Pos.center.split(gap) },
    };
    for (0..above) |_| {
        try appendSpaces(&out, gpa, w);
        try out.append(gpa, '\n');
    }
    try out.appendSlice(gpa, s);
    for (0..below) |_| {
        try out.append(gpa, '\n');
        try appendSpaces(&out, gpa, w);
    }
    return out.toOwnedSlice(gpa);
}

/// Places a block in a width x height area (Go: lipgloss.Place).
pub fn place(gpa: Allocator, width: usize, height: usize, h: Pos, v: Pos, s: []const u8) ![]u8 {
    const row = try placeHorizontal(gpa, width, h, s);
    defer gpa.free(row);
    return placeVertical(gpa, height, v, row);
}

// ───────────────────────── tests against Go's output ─────────────────────────

/// Reads testdata/golden/style.txt: records "=== name len\n<bytes>\n".
const Golden = struct {
    data: []u8,
    map: std.StringHashMapUnmanaged([]const u8) = .empty,

    fn load(gpa: Allocator) !Golden {
        var g: Golden = .{ .data = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "testdata/golden/style.txt", gpa, .unlimited) };
        errdefer gpa.free(g.data);
        var i: usize = 0;
        while (i < g.data.len) {
            const nl = std.mem.indexOfScalarPos(u8, g.data, i, '\n').?;
            const hdr = g.data[i + 4 .. nl]; // after "=== "
            const sp = std.mem.lastIndexOfScalar(u8, hdr, ' ').?;
            const n = try std.fmt.parseInt(usize, hdr[sp + 1 ..], 10);
            try g.map.put(gpa, hdr[0..sp], g.data[nl + 1 .. nl + 1 + n]);
            i = nl + 1 + n + 1;
        }
        return g;
    }
    fn deinit(g: *Golden, gpa: Allocator) void {
        g.map.deinit(gpa);
        gpa.free(g.data);
    }
    fn expect(g: *const Golden, name: []const u8, got: []u8) !void {
        defer std.testing.allocator.free(got);
        const want = g.map.get(name) orelse {
            std.debug.print("no golden record {s}\n", .{name});
            return error.MissingGolden;
        };
        if (!std.mem.eql(u8, want, got)) {
            std.debug.print("golden {s}:\nwant {f}\ngot  {f}\n", .{ name, std.zig.fmtString(want), std.zig.fmtString(got) });
            return error.GoldenMismatch;
        }
    }
};

const cBg = rgb(0x060607);
const cText = rgb(0xeae2d5);
const cSub = rgb(0x8c857a);
const cDim = rgb(0x3a3630);
const cBrand = rgb(0xc75d2b);
const cGreen = rgb(0x88a57d);
const cRed = rgb(0xb24a38);

fn fgs(c: Rgb, s: []const u8) ![]u8 {
    return Style.init().foreground(c).render(std.testing.allocator, s);
}

test "style matches lipgloss" {
    const a = std.testing.allocator;
    var g = try Golden.load(a);
    defer g.deinit(a);
    const S = Style.init;
    const para = "This person can install apps and manage other accounts, like archinstall's sudo user.";

    try g.expect("plain", try S().render(a, "hello\tworld"));
    try g.expect("fg", try fgs(cText, "hello"));
    try g.expect("fg_empty", try fgs(cText, ""));
    try g.expect("fg_multiline", try fgs(cSub, "one\ntwo words\n"));
    try g.expect("bold", try S().foreground(cBrand).bold(true).render(a, "Yes"));
    try g.expect("faint", try S().foreground(cGreen).faint(true).render(a, "███"));
    try g.expect("bold_faint_bg", try S().background(cBrand).foreground(cBg).bold(true).faint(true).render(a, "x"));
    try g.expect("button_on", try S().padding(0, 3).background(cBrand).foreground(cBg).bold(true).render(a, "Yes"));
    try g.expect("button_off", try S().padding(0, 3).render(a, "No"));
    try g.expect("pad_multi", try S().padding(1, 2).render(a, "a\nlonger line"));
    try g.expect("pad_fg", try S().foreground(cText).padding(1, 3).render(a, "ab\nc"));
    try g.expect("width_wrap", try S().foreground(cSub).width(30).render(a, para));
    try g.expect("width_wrap_narrow", try S().foreground(cRed).width(12).render(a, "⚠ supercalifragilistic expialidocious word-with-dash x"));
    try g.expect("width_wrap_nl", try S().width(10).render(a, "ab  cd\n\nefgh ij  "));
    try g.expect("width_pad", try S().width(20).padding(0, 2).render(a, "short words here and there"));
    try g.expect("border_normal", try S().border(normal_border).borderFg(cSub).padding(1, 3).render(a, "card\nwider line"));
    {
        const inner = try fgs(cSub, "reboot now");
        defer a.free(inner);
        const txt = try std.mem.concat(a, u8, &.{ "Void installed\nok\n", inner });
        defer a.free(txt);
        try g.expect("border_double_center", try S().border(double_border).borderFg(cGreen).padding(1, 3).alignH(.center).render(a, txt));
    }
    try g.expect("border_ascii", try S().border(ascii_border).borderFg(cDim).padding(0, 1).render(a, "x\nyy"));
    try g.expect("border_nofg", try S().border(normal_border).render(a, "é中文"));
    {
        const p1 = try fgs(cText, "a");
        defer a.free(p1);
        const p2 = try S().foreground(cBrand).bold(true).render(a, "bc");
        defer a.free(p2);
        const txt = try std.mem.concat(a, u8, &.{ p1, " ", p2 });
        defer a.free(txt);
        try g.expect("border_styled_inner", try S().border(normal_border).borderFg(cRed).padding(1, 3).render(a, txt));
    }
    try g.expect("height", try S().height(4).render(a, "a\nb"));
    try g.expect("width_height_align", try S().width(9).height(3).alignH(.right).render(a, "ab"));
    try g.expect("align_center_odd", try S().alignH(.center).render(a, "a\nbcde\nfg"));
    try g.expect("align_center_width", try S().width(8).alignH(.center).foreground(cText).render(a, "abc"));

    const xx = try fgs(cBrand, "xx");
    defer a.free(xx);
    const b2 = try std.mem.concat(a, u8, &.{ xx, "\n中" });
    defer a.free(b2);
    const blocks = [_][]const u8{ "a\nbb\nccc", b2, "", "  \nq" };
    const sub = try fgs(cSub, "cde");
    defer a.free(sub);
    const ph = try std.mem.concat(a, u8, &.{ "ab\n", sub, "\nf" });
    defer a.free(ph);
    inline for (.{ "left", "center", "right" }) |pn| {
        const p = @field(Pos, pn);
        try g.expect("joinv_" ++ pn, try joinVertical(a, p, &blocks));
        try g.expect("joinh_" ++ pn, try joinHorizontal(a, p, &blocks));
        try g.expect("joinv1_" ++ pn, try joinVertical(a, p, &.{"x"}));
        try g.expect("placeh_" ++ pn, try placeHorizontal(a, 11, p, ph));
        try g.expect("placeh_even_" ++ pn, try placeHorizontal(a, 10, p, "abc"));
        try g.expect("placeh_toosmall_" ++ pn, try placeHorizontal(a, 2, p, "abc"));
        try g.expect("placev_" ++ pn, try placeVertical(a, 6, p, "ab\nc"));
        try g.expect("placev_odd_" ++ pn, try placeVertical(a, 5, p, "ab\nc"));
        try g.expect("place_" ++ pn, try place(a, 7, 5, p, p, "ab\nc"));
    }
    {
        const box = try S().border(normal_border).render(a, "x");
        defer a.free(box);
        try g.expect("joinh_top_pad", try joinHorizontal(a, Pos.top, &.{ "▸ step\n· two", "  ", box }));
    }
}

const width_cases = [_][]const u8{
    "",                               "abc",
    "─┌┐└┘│═╔╗╚╝║",
    "✓·▸▌❯▏▲●○█░⚠✗",
    "",
    "中文字",
    "é",
    "e\u{301}x",
    "👍",
    "👍🏽",
    "👨‍👩‍👧",
    "⚠️",
    "🇩🇪",
    "\x1b[38;2;1;2;3mhi\x1b[m there", "a\nlonger\nb",
    "\x1b[1;38;2;199;93;43mYes\x1b[m 中",
    "tab\there",
    "ﬁ",
    "\u{200b}z",
};

const wrap_cases = [_][]const u8{
    "This person can install apps and manage other accounts, like archinstall's sudo user.",
    "⚠ supercalifragilistic expialidocious",
    "word-with-dash and   spaces  ",
    "line one\nline two is longer\n\nend",
    "中文字符测试 mixed text",
    "trailing      ",
};

test "width, truncate and wrap match x/ansi" {
    const a = std.testing.allocator;
    var g = try Golden.load(a);
    defer g.deinit(a);
    var name: [32]u8 = undefined;
    for (width_cases, 0..) |s, i| {
        try g.expect(try std.fmt.bufPrint(&name, "width_{d}", .{i}), try std.fmt.allocPrint(a, "{d} {d}", .{ wd.width(s), wd.height(s) }));
        for ([_]usize{ 0, 1, 3, 5, 8 }) |n| {
            try g.expect(try std.fmt.bufPrint(&name, "trunc_{d}_{d}", .{ i, n }), try wd.truncate(a, s, n, "…"));
            try g.expect(try std.fmt.bufPrint(&name, "truncnt_{d}_{d}", .{ i, n }), try wd.truncate(a, s, n, ""));
        }
    }
    for (wrap_cases, 0..) |s, i| {
        for ([_]usize{ 1, 4, 7, 12, 25 }) |n| {
            try g.expect(try std.fmt.bufPrint(&name, "wrap_{d}_{d}", .{ i, n }), try wd.wrap(a, s, n));
        }
    }
}
