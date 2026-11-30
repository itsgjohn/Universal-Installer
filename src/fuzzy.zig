// fuzzy.zig: fuzzy filtering for the pickers. Port of sahilm/fuzzy v0.1.1
// (MIT), so search results come out in the same order as in the Go version.
//
// Scoring: bonuses for a match on the first character, after a separator, on
// a camelCase hump, and next to the previous match; penalties for leading and
// unmatched characters. Positions are byte offsets, as in Go.
//
// Ordering: Go sorts with sort.Stable and a Less that is `>=`, which is not a
// strict ordering, so ties come out in an order only that exact algorithm
// produces. goStable below is a line-for-line port of it.
//
// Case folding covers ASCII, Latin-1, Latin Extended-A, Greek and Cyrillic,
// plus the special folds Go knows for k/K (Kelvin sign) and s/S (long s).
const std = @import("std");
const decode = @import("width.zig").decode;
const Allocator = std.mem.Allocator;

pub const Match = struct { index: usize, score: i64 };

const first_char_bonus = 10;
const separator_bonus = 20;
const camel_bonus = 20;
const adjacent_bonus = 5;
const leading_penalty = -5;
const max_leading_penalty = -15;

fn isSeparator(r: u21) bool {
    return switch (r) {
        '/', '-', '_', ' ', '.', '\\' => true,
        else => false,
    };
}

/// Lower-case form of r, for the scripts listed above; r itself otherwise.
fn lower(r: u21) u21 {
    return switch (r) {
        'A'...'Z' => r + 32,
        0xC0...0xD6, 0xD8...0xDE => r + 32,
        0x178 => 0xFF,
        0x100...0x137, 0x14A...0x177 => r | 1,
        0x139...0x148, 0x179...0x17E => if (r & 1 == 1) r + 1 else r,
        0x17F => 's',
        0x212A => 'k',
        0xB5 => 0x3BC,
        0x391...0x3A1, 0x3A3...0x3A9 => r + 32,
        0x3C2 => 0x3C3,
        0x410...0x42F => r + 32,
        0x400...0x40F => r + 80,
        0x1E9E => 0xDF,
        else => r,
    };
}

fn isUpper(r: u21) bool {
    return switch (r) {
        0x17F, 0xB5, 0x3C2 => false, // fold targets, but lower case themselves
        else => lower(r) != r,
    };
}

fn isLower(r: u21) bool {
    return switch (r) {
        'a'...'z', 0xB5, 0xDF...0xF6, 0xF8...0xFF, 0x17F, 0x3AC...0x3CE, 0x430...0x45F => true,
        0x100...0x137, 0x14A...0x177 => r & 1 == 1,
        0x139...0x148, 0x179...0x17E => r & 1 == 0,
        0x138, 0x149 => true,
        else => false,
    };
}

fn equalFold(tr: u21, sr: u21) bool {
    if (tr == sr) return true;
    const hi = @max(tr, sr);
    const lo = @min(tr, sr);
    if (hi < 0x80) return lo >= 'A' and lo <= 'Z' and hi == lo + 32;
    return lower(tr) == lower(sr);
}

/// Finds the items matching pattern, best first (Go: fuzzy.FindFrom).
pub fn find(gpa: Allocator, pattern: []const u8, items: []const []const u8) ![]Match {
    var matches: std.ArrayList(Match) = .empty;
    errdefer matches.deinit(gpa);
    if (pattern.len == 0) return matches.toOwnedSlice(gpa);

    var runes: std.ArrayList(u21) = .empty;
    defer runes.deinit(gpa);
    var pi: usize = 0;
    while (pi < pattern.len) {
        const d = decode(pattern, pi);
        try runes.append(gpa, d.cp);
        pi += d.len;
    }

    for (items, 0..) |str, idx| {
        var total: i64 = 0;
        var matched: usize = 0; // len(MatchedIndexes)
        var last_match: usize = 0; // MatchedIndexes[len-1]
        var score: i64 = 0;
        var pat: usize = 0;
        var best: i64 = -1;
        var matched_index: i64 = -1;
        var adj: i64 = 0;
        var last: u21 = 0;
        var last_index: usize = 0;
        var nextc: u21 = 0;
        var next_size: usize = 0;
        if (str.len > 0) {
            const d = decode(str, 0);
            nextc = d.cp;
            next_size = d.len;
        }
        var j: usize = 0;
        while (j < str.len) {
            const cand = nextc;
            const cand_size = next_size;
            if (equalFold(cand, runes.items[pat])) {
                score = 0;
                if (j == 0) score += first_char_bonus;
                if (isLower(last) and isUpper(cand)) score += camel_bonus;
                if (j != 0 and isSeparator(last)) score += separator_bonus;
                if (matched > 0) {
                    const bonus: i64 = if (last_match == last_index) adj * 2 + adjacent_bonus else 0;
                    score += bonus;
                    adj += bonus;
                }
                if (score > best) {
                    best = score;
                    matched_index = @intCast(j);
                }
            }
            const nextp: u21 = if (pat < runes.items.len - 1) runes.items[pat + 1] else 0;
            if (j + cand_size < str.len) {
                const d = decode(str, j + cand_size);
                nextc = d.cp;
                next_size = d.len;
            } else {
                nextc = 0;
                next_size = 0;
            }
            if (equalFold(nextp, nextc) or nextc == 0) {
                if (matched_index > -1) {
                    if (matched == 0) best += @max(matched_index * leading_penalty, max_leading_penalty);
                    total += best;
                    matched += 1;
                    last_match = @intCast(matched_index);
                    score = 0;
                    best = -1;
                    pat += 1;
                }
            }
            last_index = j;
            last = cand;
            j += cand_size;
        }
        total += @as(i64, @intCast(matched)) - @as(i64, @intCast(str.len));
        if (matched == runes.items.len) try matches.append(gpa, .{ .index = idx, .score = total });
    }
    goStable(matches.items);
    return matches.toOwnedSlice(gpa);
}

// ── Go's sort.Stable, with fuzzy's Less (a.score >= b.score) ──

fn less(d: []Match, i: usize, j: usize) bool {
    return d[i].score >= d[j].score;
}

fn swap(d: []Match, i: usize, j: usize) void {
    std.mem.swap(Match, &d[i], &d[j]);
}

fn insertionSort(d: []Match, a: usize, b: usize) void {
    var i = a + 1;
    while (i < b) : (i += 1) {
        var j = i;
        while (j > a and less(d, j, j - 1)) : (j -= 1) swap(d, j, j - 1);
    }
}

fn swapRange(d: []Match, a: usize, b: usize, n: usize) void {
    for (0..n) |i| swap(d, a + i, b + i);
}

fn rotate(d: []Match, a: usize, m: usize, b: usize) void {
    var i = m - a;
    var j = b - m;
    while (i != j) {
        if (i > j) {
            swapRange(d, m - i, m, j);
            i -= j;
        } else {
            swapRange(d, m - i, m + j - i, i);
            j -= i;
        }
    }
    swapRange(d, m - i, m, i);
}

fn symMerge(d: []Match, a: usize, m: usize, b: usize) void {
    if (m - a == 1) {
        var i = m;
        var j = b;
        while (i < j) {
            const h = (i + j) >> 1;
            if (less(d, h, a)) i = h + 1 else j = h;
        }
        var k = a;
        while (k + 1 < i) : (k += 1) swap(d, k, k + 1);
        return;
    }
    if (b - m == 1) {
        var i = a;
        var j = m;
        while (i < j) {
            const h = (i + j) >> 1;
            if (!less(d, m, h)) i = h + 1 else j = h;
        }
        var k = m;
        while (k > i) : (k -= 1) swap(d, k, k - 1);
        return;
    }
    const mid = (a + b) >> 1;
    const n = mid + m;
    var start: usize = undefined;
    var r: usize = undefined;
    if (m > mid) {
        start = n - b;
        r = mid;
    } else {
        start = a;
        r = m;
    }
    const p = n - 1;
    while (start < r) {
        const c = (start + r) >> 1;
        if (!less(d, p - c, c)) start = c + 1 else r = c;
    }
    const end = n - start;
    if (start < m and m < end) rotate(d, start, m, end);
    if (a < start and start < mid) symMerge(d, a, start, mid);
    if (mid < end and end < b) symMerge(d, mid, end, b);
}

fn goStable(d: []Match) void {
    const n = d.len;
    var block: usize = 20;
    var a: usize = 0;
    var b: usize = block;
    while (b <= n) {
        insertionSort(d, a, b);
        a = b;
        b += block;
    }
    insertionSort(d, a, n);
    while (block < n) {
        a = 0;
        b = 2 * block;
        while (b <= n) {
            symMerge(d, a, a + block, b);
            a = b;
            b += 2 * block;
        }
        const m = a + block;
        if (m < n) symMerge(d, a, m, n);
        block *= 2;
    }
}

test "fuzzy matches sahilm/fuzzy" {
    const t = std.testing;
    const a = t.allocator;
    const data = try std.Io.Dir.cwd().readFileAlloc(t.io, "testdata/golden/fuzzy.txt", a, .unlimited);
    defer a.free(data);
    var items: std.ArrayList([]const u8) = .empty;
    defer items.deinit(a);
    var lines = std.mem.tokenizeScalar(u8, data, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "data ")) {
            var it = std.mem.splitScalar(u8, line[5..], '|');
            while (it.next()) |s| try items.append(a, s);
        }
    }
    try t.expect(items.items.len > 40);
    var queries: usize = 0;
    lines = std.mem.tokenizeScalar(u8, data, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "q ")) continue;
        var f = std.mem.tokenizeScalar(u8, line[2..], ' ');
        const q = f.next().?;
        const got = try find(a, q, items.items);
        defer a.free(got);
        var n: usize = 0;
        while (f.next()) |pair| : (n += 1) {
            const colon = std.mem.indexOfScalar(u8, pair, ':').?;
            const want = Match{ .index = try std.fmt.parseInt(usize, pair[0..colon], 10), .score = try std.fmt.parseInt(i64, pair[colon + 1 ..], 10) };
            if (n >= got.len or got[n].index != want.index or got[n].score != want.score) {
                std.debug.print("query {s}: result {d} want {any}, got {any}\n", .{ q, n, want, if (n < got.len) got[n] else null });
                return error.TestUnexpectedResult;
            }
        }
        try t.expectEqual(n, got.len);
        queries += 1;
    }
    try t.expectEqual(@as(usize, 20), queries);
}
