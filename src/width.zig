// width.zig: display width of terminal strings, and the two string helpers
// from charmbracelet/x/ansi that the screens use (Truncate and Wrap).
//
// Widths must match Go's ansi.StringWidth exactly, or centred frames shift by
// a column. Go measures a grapheme cluster as the width of its first
// codepoint (2 if U+FE0F follows it); the per-codepoint widths come from a
// table generated from Go itself (dev/gen-width-table.sh). ANSI escape
// sequences and control bytes have no width.
//
// Grapheme clusters are found with a simplified version of UAX #29 that covers
// what a terminal UI meets: combining marks, variation selectors, emoji
// modifiers, ZWJ sequences and flag pairs.
const std = @import("std");
const table = @import("width_table.zig");
const Allocator = std.mem.Allocator;

fn inRanges(ranges: []const table.Range, cp: u21) bool {
    var lo: usize = 0;
    var hi: usize = ranges.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (cp < ranges[mid].lo) {
            hi = mid;
        } else if (cp > ranges[mid].hi) {
            lo = mid + 1;
        } else return true;
    }
    return false;
}

/// Width of one codepoint on its own (0, 1 or 2).
pub fn runeWidth(cp: u21) u2 {
    if (inRanges(&table.width0, cp)) return 0;
    if (inRanges(&table.width2, cp)) return 2;
    return 1;
}

pub const Decoded = struct { cp: u21, len: u3 };

/// Decodes one UTF-8 codepoint at s[i]. Invalid input decodes as U+FFFD with
/// length 1, as Go does.
pub fn decode(s: []const u8, i: usize) Decoded {
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return .{ .cp = 0xFFFD, .len = 1 };
    if (i + n > s.len) return .{ .cp = 0xFFFD, .len = 1 };
    const cp = std.unicode.utf8Decode(s[i..][0..n]) catch return .{ .cp = 0xFFFD, .len = 1 };
    return .{ .cp = cp, .len = n };
}

fn isRegionalIndicator(cp: u21) bool {
    return cp >= 0x1F1E6 and cp <= 0x1F1FF;
}

// Zero-width codepoints that UAX #29 treats as controls (a cluster of their
// own) rather than as marks that extend the previous cluster.
fn isZeroWidthControl(cp: u21) bool {
    return cp < 0x20 or (cp >= 0x7F and cp <= 0x9F) or cp == 0xAD or cp == 0x200B or
        cp == 0x200E or cp == 0x200F or (cp >= 0x2028 and cp <= 0x202E) or
        (cp >= 0x2060 and cp <= 0x206F) or cp == 0xFEFF or (cp >= 0xFFF0 and cp <= 0xFFFB);
}

fn extends(cp: u21) bool {
    if (cp == 0x200D) return true; // ZWJ
    if (cp >= 0x1F3FB and cp <= 0x1F3FF) return true; // emoji skin tones
    return runeWidth(cp) == 0 and !isZeroWidthControl(cp);
}

pub const Cluster = struct { len: usize, width: u2 };

/// The grapheme cluster starting at s[i] and its display width.
pub fn cluster(s: []const u8, i: usize) Cluster {
    const first = decode(s, i);
    var j = i + first.len;
    var prev = first.cp;
    var ri_pair = isRegionalIndicator(first.cp);
    var w = runeWidth(first.cp);
    if (first.cp < 0x80 or isZeroWidthControl(first.cp)) return .{ .len = first.len, .width = if (first.cp < 0x20) 0 else w };
    while (j < s.len) {
        const d = decode(s, j);
        if (j == i + first.len and d.cp == 0xFE0F and w != 2) w = 2;
        if (prev == 0x200D and d.cp >= 0x80) {
            // ZWJ joins the next pictograph into this cluster.
        } else if (ri_pair and isRegionalIndicator(d.cp)) {
            ri_pair = false;
        } else if (!extends(d.cp)) break;
        prev = d.cp;
        j += d.len;
    }
    return .{ .len = j - i, .width = w };
}

/// Length of the escape sequence starting at s[i] (s[i] == ESC): CSI
/// (ESC [ ... final), OSC/DCS/APC/PM/SOS (ended by BEL or ESC \), or a
/// two-byte escape.
pub fn escapeLen(s: []const u8, i: usize) usize {
    if (i + 1 >= s.len) return 1;
    const kind = s[i + 1];
    var j = i + 2;
    switch (kind) {
        '[' => {
            while (j < s.len) : (j += 1) {
                if (s[j] >= 0x40 and s[j] <= 0x7E) return j + 1 - i;
            }
            return s.len - i;
        },
        ']', 'P', '_', '^', 'X' => {
            while (j < s.len) : (j += 1) {
                if (s[j] == 0x07) return j + 1 - i;
                if (s[j] == 0x1B and j + 1 < s.len and s[j + 1] == '\\') return j + 2 - i;
            }
            return s.len - i;
        },
        else => return 2,
    }
}

/// Display width of one line (Go: ansi.StringWidth).
pub fn stringWidth(s: []const u8) usize {
    var w: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const b = s[i];
        if (b == 0x1B) {
            i += escapeLen(s, i);
        } else if (b >= 0x80) {
            const c = cluster(s, i);
            w += c.width;
            i += c.len;
        } else {
            if (b >= 0x20 and b < 0x7F) w += 1;
            i += 1;
        }
    }
    return w;
}

/// Width of the widest line (Go: lipgloss.Width).
pub fn width(s: []const u8) usize {
    var max: usize = 0;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |line| max = @max(max, stringWidth(line));
    return max;
}

/// Number of lines (Go: lipgloss.Height).
pub fn height(s: []const u8) usize {
    return std.mem.count(u8, s, "\n") + 1;
}

/// Cuts s to at most `length` columns, ending in `tail` when something was
/// cut. Escape sequences after the cut are kept, as Go keeps them.
/// (Go: ansi.Truncate.)
pub fn truncate(gpa: Allocator, s: []const u8, length: usize, tail: []const u8) ![]u8 {
    if (stringWidth(s) <= length) return gpa.dupe(u8, s);
    const tw = stringWidth(tail);
    if (tw > length) return gpa.dupe(u8, "");
    const limit = length - tw;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var cur: usize = 0;
    var ignoring = false;
    var i: usize = 0;
    while (i < s.len) {
        const b = s[i];
        if (b == 0x1B) {
            const n = escapeLen(s, i);
            try out.appendSlice(gpa, s[i .. i + n]);
            i += n;
        } else if (b >= 0x80) {
            const c = cluster(s, i);
            const bytes = s[i .. i + c.len];
            i += c.len;
            cur += c.width;
            if (ignoring) continue;
            if (cur > limit) {
                ignoring = true;
                try out.appendSlice(gpa, tail);
                continue;
            }
            try out.appendSlice(gpa, bytes);
        } else if (b >= 0x20 and b < 0x7F) {
            if (cur >= limit and !ignoring) {
                ignoring = true;
                try out.appendSlice(gpa, tail);
            }
            i += 1;
            if (ignoring) continue;
            cur += 1;
            try out.append(gpa, b);
        } else {
            i += 1;
            if (!ignoring) try out.append(gpa, b);
        }
    }
    return out.toOwnedSlice(gpa);
}

fn isSpace(cp: u21) bool {
    return switch (cp) {
        '\t', '\n', 0x0B, 0x0C, '\r', ' ', 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 => true,
        0x2000...0x200A => true,
        else => false,
    };
}

/// Word-wraps s at `limit` columns, breaking long words, keeping escape
/// sequences in place. A port of ansi.Wrap with no extra breakpoints.
pub fn wrap(gpa: Allocator, s: []const u8, limit: usize) ![]u8 {
    if (limit < 1) return gpa.dupe(u8, s);
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(gpa);
    var word: std.ArrayList(u8) = .empty;
    defer word.deinit(gpa);
    var space: std.ArrayList(u8) = .empty;
    defer space.deinit(gpa);
    var space_w: usize = 0;
    var cur_w: usize = 0;
    var word_len: usize = 0;

    const W = struct {
        buf: *std.ArrayList(u8),
        word: *std.ArrayList(u8),
        space: *std.ArrayList(u8),
        space_w: *usize,
        cur_w: *usize,
        word_len: *usize,
        gpa: Allocator,
        fn addSpace(w: @This()) !void {
            if (w.space_w.* == 0 and w.space.items.len == 0) return;
            w.cur_w.* += w.space_w.*;
            try w.buf.appendSlice(w.gpa, w.space.items);
            w.space.clearRetainingCapacity();
            w.space_w.* = 0;
        }
        fn addWord(w: @This()) !void {
            if (w.word.items.len == 0) return;
            try w.addSpace();
            w.cur_w.* += w.word_len.*;
            try w.buf.appendSlice(w.gpa, w.word.items);
            w.word.clearRetainingCapacity();
            w.word_len.* = 0;
        }
        fn addNewline(w: @This()) !void {
            try w.buf.append(w.gpa, '\n');
            w.cur_w.* = 0;
            w.space.clearRetainingCapacity();
            w.space_w.* = 0;
        }
        // At a newline or the end: keep trailing spaces only if they fit.
        fn flushSpaceAtBreak(w: @This(), limit_: usize) !void {
            if (w.word_len.* == 0) {
                if (w.cur_w.* + w.space_w.* > limit_) {
                    w.cur_w.* = 0;
                } else {
                    try w.buf.appendSlice(w.gpa, w.space.items);
                }
                w.space.clearRetainingCapacity();
                w.space_w.* = 0;
            }
        }
    };
    const st: W = .{ .buf = &buf, .word = &word, .space = &space, .space_w = &space_w, .cur_w = &cur_w, .word_len = &word_len, .gpa = gpa };

    var i: usize = 0;
    while (i < s.len) {
        const b = s[i];
        if (b == 0x1B) {
            const n = escapeLen(s, i);
            try word.appendSlice(gpa, s[i .. i + n]);
            i += n;
            continue;
        }
        if (b >= 0x80) {
            const c = cluster(s, i);
            const bytes = s[i .. i + c.len];
            const cp = decode(s, i).cp;
            i += c.len;
            if (cp != 0xFFFD and isSpace(cp) and cp != 0xA0) {
                try st.addWord();
                try space.appendSlice(gpa, bytes);
                space_w += c.width;
            } else {
                if (word_len + c.width > limit) try st.addWord();
                try word.appendSlice(gpa, bytes);
                word_len += c.width;
                if (cur_w + word_len + space_w > limit) try st.addNewline();
                if (word_len == limit) try st.addWord();
            }
            continue;
        }
        i += 1;
        if (b == '\n') {
            try st.flushSpaceAtBreak(limit);
            try st.addWord();
            try st.addNewline();
        } else if (isSpace(b)) {
            try st.addWord();
            try space.append(gpa, b);
            space_w += 1;
        } else if (b == '-') {
            try st.addSpace();
            if (cur_w + word_len >= limit) {
                try word.append(gpa, b);
                word_len += 1;
            } else {
                try st.addWord();
                try buf.append(gpa, b);
                cur_w += 1;
            }
        } else if (b == 0x7F) {
            try word.append(gpa, b);
        } else {
            if (cur_w == limit) try st.addNewline();
            try word.append(gpa, b);
            word_len += 1;
            if (word_len == limit) try st.addWord();
            if (cur_w + word_len + space_w > limit) try st.addNewline();
        }
    }
    try st.flushSpaceAtBreak(limit);
    try st.addWord();
    return buf.toOwnedSlice(gpa);
}

test "width table matches Go for every codepoint" {
    const data = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "testdata/golden/widths.txt", std.testing.allocator, .unlimited);
    defer std.testing.allocator.free(data);
    var lines = std.mem.tokenizeScalar(u8, data, '\n');
    var checked: usize = 0;
    while (lines.next()) |line| {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        const lo = try std.fmt.parseInt(u21, f.next().?, 16);
        const hi = try std.fmt.parseInt(u21, f.next().?, 16);
        const w = try std.fmt.parseInt(i8, f.next().?, 10);
        if (w < 0) continue; // surrogates: not valid codepoints
        var cp = lo;
        while (true) : (cp += 1) {
            try std.testing.expectEqual(@as(u2, @intCast(w)), runeWidth(cp));
            checked += 1;
            if (cp == hi) break;
        }
    }
    try std.testing.expect(checked > 1_000_000);
}

test "cluster widths" {
    const t = std.testing;
    try t.expectEqual(@as(usize, 2), stringWidth("👍🏽"));
    try t.expectEqual(@as(usize, 2), stringWidth("👨‍👩‍👧"));
    try t.expectEqual(@as(usize, 2), stringWidth("🇩🇪"));
    try t.expectEqual(@as(usize, 4), stringWidth("🇩🇪🇫🇷"));
    try t.expectEqual(@as(usize, 2), stringWidth("⚠️"));
    try t.expectEqual(@as(usize, 1), stringWidth("⚠"));
    try t.expectEqual(@as(usize, 2), stringWidth("e\u{301}x"));
    try t.expectEqual(@as(usize, 1), stringWidth("\u{F007}"));
}
