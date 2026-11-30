// picker.zig: the filterable list used by every selection step.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const banner = @import("banner.zig");
const fuzzy = @import("fuzzy.zig");
const i18n = @import("i18n.zig");
const strings = @import("strings.zig");

const has = strings.has;

pub const Item = struct {
    key: []const u8,
    label: []const u8,
    hint: []const u8 = "",
    /// A group title row: shown in the list, never under the cursor, never
    /// matched by a search.
    header: bool = false,
};

/// Text shown at an item's right edge, like the main pick's tag.
pub const Tag = struct { key: []const u8, text: []const u8 };

pub const Result = ?usize; // the committed item's index in items

/// What a multi-select step keeps: the main pick and the extras beside it.
pub const Selection = struct {
    main: []const u8 = "",
    extras: []const []const u8 = &.{}, // never the main pick nor a pinned key
};

/// Multi-select settings (see Picker.setMulti): enter commits the main pick,
/// tab (and space outside a search) ticks extras to keep beside it.
pub const Multi = struct {
    sel: Selection = .{},
    /// Always kept, never unticked. The main pick is pinned too.
    pinned: []const []const u8 = &.{},
    main_tag: []const u8 = "", // shown beside the main pick
    hint: []const u8 = "", // replaces "/ filter" on the status line
    tags: []const Tag = &.{}, // extra per-item tags (several may share a key)
    /// Without a query, the main pick and the kept items float to the top;
    /// off, the list keeps its order (group headers).
    float_kept: bool = true,
    /// "+N" extras on the status line.
    count_extras: bool = true,
};

pub const Picker = struct {
    items: []const Item = &.{},
    matches: std.ArrayList(usize) = .empty,
    cursor: i64 = 0,
    offset: i64 = 0,
    height: i64 = 0,
    query: []const u8 = "",
    searching: bool = false,
    numbered: bool = false,
    /// Item keys that render dimmed and refuse to commit.
    disabled: []const []const u8 = &.{},

    multi: ?Multi = null, // null: a single pick
    /// Set by the last update when it tried to untick a pinned item.
    pinned_hit: bool = false,

    pub fn init(items: []const Item, numbered: bool) Picker {
        var p: Picker = .{ .items = items, .numbered = numbered, .height = 8 };
        p.refilter();
        return p;
    }

    /// Turns on multi-select with the selection made so far. Keys that are not
    /// in the list are dropped, and an extra that is main or pinned is not
    /// repeated.
    pub fn setMulti(p: *Picker, mu: Multi) void {
        var m = mu;
        if (p.indexOf(m.sel.main) == null) m.sel.main = "";
        p.multi = m;
        var list: std.ArrayList([]const u8) = .empty;
        for (mu.sel.extras) |e| {
            if (p.indexOf(e) == null or p.isPinned(e) or has(list.items, e)) continue;
            app.append([]const u8, &list, e);
        }
        p.multi.?.sel.extras = list.items;
        p.cursor = 0;
        p.offset = 0;
        p.refilter();
    }

    /// Replaces the pinned keys. A key that loses its pin stays ticked.
    pub fn setPinned(p: *Picker, pinned: []const []const u8) void {
        if (p.multi == null) return;
        const mu = &p.multi.?;
        const old = mu.pinned;
        mu.pinned = pinned;
        var extras: []const []const u8 = &.{};
        for (mu.sel.extras) |e| {
            if (!p.isPinned(e)) extras = with(app.arena, extras, e);
        }
        for (old) |o| {
            if (!p.isPinned(o)) extras = with(app.arena, extras, o);
        }
        mu.sel.extras = extras;
        p.refilter();
    }

    /// The selection so far (empty for a single pick).
    pub fn selection(p: Picker) Selection {
        return if (p.multi) |mu| mu.sel else .{};
    }

    /// Every kept key: the main pick, the pinned ones, then the extras.
    pub fn kept(p: Picker) []const []const u8 {
        const mu = p.multi orelse return &.{};
        var out: []const []const u8 = &.{};
        out = with(app.arena, out, mu.sel.main);
        for (mu.pinned) |k| out = with(app.arena, out, k);
        for (mu.sel.extras) |k| out = with(app.arena, out, k);
        return out;
    }

    fn indexOf(p: Picker, key: []const u8) ?usize {
        for (p.items, 0..) |it, i| if (std.mem.eql(u8, it.key, key)) return i;
        return null;
    }

    pub fn isDisabled(p: Picker, key: []const u8) bool {
        return has(p.disabled, key);
    }

    /// The main pick or a pinned key: kept, and never unticked.
    pub fn isPinned(p: Picker, key: []const u8) bool {
        const mu = p.multi orelse return false;
        return (mu.sel.main.len > 0 and std.mem.eql(u8, key, mu.sel.main)) or has(mu.pinned, key);
    }

    /// Pinned or a ticked extra: what the step keeps.
    pub fn isKept(p: Picker, key: []const u8) bool {
        const mu = p.multi orelse return false;
        return p.isPinned(key) or has(mu.sel.extras, key);
    }

    /// Ticks or unticks the item under the cursor. A pinned item does not
    /// toggle (pinned_hit says so). The cursor stays on its row.
    pub fn toggle(p: *Picker) void {
        if (p.multi == null or p.count() == 0 or p.isHeader(p.cursor)) return;
        const key = p.items[p.matches.items[@intCast(p.cursor)]].key;
        if (p.isDisabled(key)) return;
        if (p.isPinned(key)) {
            p.pinned_hit = true;
            return;
        }
        const sel = &p.multi.?.sel;
        sel.extras = if (has(sel.extras, key)) without(sel.extras, key) else with(app.arena, sel.extras, key);
        p.refilter();
    }

    fn count(p: Picker) i64 {
        return @intCast(p.matches.items.len);
    }

    pub fn refilter(p: *Picker) void {
        // A fresh list: copies of a picker must not share match storage.
        var list: std.ArrayList(usize) = .empty;
        const float = if (p.multi) |mu| mu.float_kept else false;
        if (p.query.len == 0 and float) {
            // The main pick, then the other kept ones in list order, then the rest.
            const main = p.multi.?.sel.main;
            if (p.indexOf(main)) |i| app.append(usize, &list, i);
            for (p.items, 0..) |it, i| {
                if (p.isKept(it.key) and !std.mem.eql(u8, it.key, main)) app.append(usize, &list, i);
            }
            for (p.items, 0..) |it, i| {
                if (!p.isKept(it.key)) app.append(usize, &list, i);
            }
        } else if (p.query.len == 0) {
            for (0..p.items.len) |i| app.append(usize, &list, i);
        } else {
            // Headers never match: search them out of the labels.
            const labels = app.arena.alloc([]const u8, p.items.len) catch app.oom();
            for (p.items, labels) |it, *l| l.* = if (it.header) "" else it.label;
            const found = fuzzy.find(app.arena, p.query, labels) catch app.oom();
            for (found) |m| {
                if (!p.items[m.index].header) app.append(usize, &list, m.index);
            }
        }
        p.matches = list;
        if (p.cursor >= p.count()) p.cursor = @max(0, p.count() - 1);
        p.snap(1);
        p.fixScroll();
    }

    fn isHeader(p: Picker, row: i64) bool {
        return row >= 0 and row < p.count() and p.items[p.matches.items[@intCast(row)]].header;
    }

    /// Moves the cursor off a header row, first in direction d.
    pub fn snap(p: *Picker, d: i64) void {
        if (!p.isHeader(p.cursor)) return;
        const start = p.cursor;
        while (p.isHeader(p.cursor) and p.cursor + d >= 0 and p.cursor + d < p.count()) p.cursor += d;
        if (!p.isHeader(p.cursor)) return;
        p.cursor = start;
        while (p.isHeader(p.cursor) and p.cursor - d >= 0 and p.cursor - d < p.count()) p.cursor -= d;
    }

    /// The row index among the selectable rows (headers left out).
    fn itemPos(p: Picker, row: i64) usize {
        var n: usize = 0;
        var r: i64 = 0;
        while (r < row) : (r += 1) n += @intFromBool(!p.isHeader(r));
        return n;
    }

    fn itemCount(p: Picker) usize {
        var n: usize = 0;
        for (p.matches.items) |i| n += @intFromBool(!p.items[i].header);
        return n;
    }

    /// The item under the cursor, null on an empty list.
    pub fn current(p: Picker) ?Item {
        if (p.count() == 0 or p.isHeader(p.cursor)) return null;
        return p.items[p.matches.items[@intCast(p.cursor)]];
    }

    /// Puts the cursor on key's row, when it is listed.
    pub fn moveTo(p: *Picker, key: []const u8) void {
        for (p.matches.items, 0..) |i, r| {
            if (std.mem.eql(u8, p.items[i].key, key) and !p.items[i].header) {
                p.cursor = @intCast(r);
                p.fixScroll();
                return;
            }
        }
    }

    pub fn move(p: *Picker, d: i64) void {
        if (p.count() == 0) return;
        p.cursor = ui.clamp(p.cursor + d, 0, p.count() - 1);
        p.snap(if (d < 0) -1 else 1);
        p.fixScroll();
    }

    pub fn fixScroll(p: *Picker) void {
        // The first item of a group brings its header into view.
        const top = if (p.isHeader(p.cursor - 1)) p.cursor - 1 else p.cursor;
        if (top < p.offset) p.offset = top;
        if (p.cursor >= p.offset + p.height) p.offset = p.cursor - p.height + 1;
        if (p.offset < 0) p.offset = 0;
    }

    /// In multi mode the committed item becomes the main pick and leaves the
    /// extras.
    fn commit(p: *Picker, row: i64) Result {
        if (row < 0 or row >= p.count() or p.isHeader(row)) return null;
        const idx = p.matches.items[@intCast(row)];
        const key = p.items[idx].key;
        if (p.isDisabled(key)) return null;
        if (p.multi) |*mu| {
            mu.sel.main = key;
            mu.sel.extras = without(mu.sel.extras, key);
        }
        return idx;
    }

    pub fn update(p: *Picker, key: []const u8) Result {
        const eql = struct {
            fn f(k: []const u8, want: []const u8) bool {
                return std.mem.eql(u8, k, want);
            }
        }.f;
        p.pinned_hit = false;
        if (p.searching) {
            if (eql(key, "esc")) {
                p.searching = false;
                p.query = "";
                p.refilter();
            } else if (eql(key, "enter")) {
                return p.commit(p.cursor);
            } else if (eql(key, "backspace")) {
                if (p.query.len > 0) {
                    p.query = p.query[0 .. p.query.len - 1];
                    p.refilter();
                }
            } else if (eql(key, "up") or eql(key, "ctrl+p")) {
                p.move(-1);
            } else if (eql(key, "down") or eql(key, "ctrl+n")) {
                p.move(1);
            } else if (eql(key, "tab")) {
                p.toggle();
            } else if (eql(key, "space")) {
                p.query = app.join(&.{ p.query, " " });
                p.refilter();
            } else if (isChar(key)) {
                p.query = app.join(&.{ p.query, key });
                p.refilter();
            }
            return null;
        }
        if (eql(key, "up") or eql(key, "k")) {
            p.move(-1);
        } else if (eql(key, "down") or eql(key, "j")) {
            p.move(1);
        } else if (eql(key, "pgup") or eql(key, "ctrl+u")) {
            p.move(-p.height);
        } else if (eql(key, "pgdown") or eql(key, "ctrl+d")) {
            p.move(p.height);
        } else if (eql(key, "home") or eql(key, "g")) {
            p.cursor = 0;
            p.snap(1);
            p.fixScroll();
        } else if (eql(key, "end") or eql(key, "G")) {
            p.cursor = @max(0, p.count() - 1);
            p.snap(-1);
            p.fixScroll();
        } else if (eql(key, "/")) {
            p.searching = true;
        } else if (eql(key, "tab") or eql(key, "space")) {
            p.toggle();
        } else if (eql(key, "enter")) {
            return p.commit(p.cursor);
        } else if (p.numbered and key.len == 1 and key[0] >= '1' and key[0] <= '9') {
            return p.commit(key[0] - '1');
        }
        return null;
    }

    /// The main pick's tag and any extra tags for key, joined.
    fn tagOf(p: Picker, key: []const u8) []const u8 {
        const mu = p.multi orelse return "";
        var parts: std.ArrayList([]const u8) = .empty;
        // Rendered every frame: the list lives in the frame arena.
        if (mu.sel.main.len > 0 and std.mem.eql(u8, key, mu.sel.main)) parts.append(ui.fa, mu.main_tag) catch app.oom();
        for (mu.tags) |tg| {
            if (std.mem.eql(u8, tg.key, key)) parts.append(ui.fa, tg.text) catch app.oom();
        }
        return ui.joinSep(parts.items, " · ");
    }

    pub fn view(p: Picker, w: i64, phase: i64) []const u8 {
        var b: ui.Buf = .{};
        const end = @min(p.count(), p.offset + p.height);
        if (p.count() == 0) b.add(&.{ui.fg(ui.c_sub, i18n.t("no matches"))});
        var vi = p.offset;
        while (vi < end) : (vi += 1) {
            const it = p.items[p.matches.items[@intCast(vi)]];
            if (it.header) {
                b.add(&.{ ui.bold(ui.c_sub, ui.truncW(it.label, w)), "\n" });
                continue;
            }
            const sel = vi == p.cursor;
            var num: []const u8 = "";
            if (p.numbered) num = if (vi < 9) ui.fmt("{d} ", .{@as(u64, @intCast(vi + 1))}) else "  ";
            // Multi-select adds a tick column after the cursor.
            var mark: []const u8 = "";
            if (p.multi != null) mark = if (p.isKept(it.key)) ui.cat(&.{ ui.fg(ui.c_green, ui.g.check), " " }) else "  ";
            const left = if (p.isDisabled(it.key))
                ui.cat(&.{ "  ", mark, ui.fg(ui.c_dim, num), ui.fg(ui.c_dim, it.label) })
            else if (sel)
                ui.cat(&.{ ui.bold(banner.gradStep(phase, banner.small_w), ui.g.sel_cur), mark, ui.fg(ui.c_dim, num), ui.bold(ui.c_text, it.label) })
            else
                ui.cat(&.{ "  ", mark, ui.fg(ui.c_dim, num), ui.fg(ui.c_sub, it.label) });
            const gut = 2 + ui.dw(mark) + ui.dw(num);
            var line = left;
            // The main pick's tag stands at the right edge, before any hint.
            const tag = p.tagOf(it.key);
            const tag_w = if (tag.len > 0) ui.dw(tag) + 2 else 0;
            var right: []const u8 = "";
            var right_w: i64 = 0;
            if (it.hint.len > 0) {
                const avail = w - gut - ui.dw(it.label) - 1 - tag_w;
                if (avail >= 6) {
                    const h = ui.truncW(it.hint, avail);
                    right = ui.fg(if (sel) ui.c_sub else ui.c_dim, h);
                    right_w = ui.dw(h);
                }
            }
            if (tag.len > 0 and w - gut - ui.dw(it.label) - right_w - tag_w >= 1) {
                right = if (right_w > 0) ui.cat(&.{ right, "  ", ui.fg(ui.c_brand, tag) }) else ui.fg(ui.c_brand, tag);
                right_w += if (right_w > 0) tag_w else ui.dw(tag);
            }
            if (right_w > 0) {
                var pad = w - gut - ui.dw(it.label) - right_w;
                if (pad < 1) pad = 1;
                line = ui.cat(&.{ left, ui.spaces(pad), right });
            }
            b.add(&.{ line, "\n" });
        }
        var i = end - p.offset;
        while (i < p.height) : (i += 1) b.add(&.{"\n"});
        const n = p.itemCount();
        var pos = ui.fmt("{d}/{d}", .{ if (n == 0) 0 else p.itemPos(p.cursor) + 1, n });
        if (p.multi) |mu| {
            if (mu.count_extras and mu.sel.extras.len > 0) pos = ui.fmt("{s} · +{d}", .{ pos, mu.sel.extras.len });
        }
        if (p.searching or p.query.len > 0) {
            b.add(&.{ "\n", ui.fg(ui.c_brand, ui.cat(&.{ "/", p.query, "▏" })), "  ", ui.fg(ui.c_dim, pos) });
        } else {
            const hint = if (p.multi != null and p.multi.?.hint.len > 0) p.multi.?.hint else i18n.t("/ filter");
            b.add(&.{ "\n", ui.fg(ui.c_dim, ui.truncW(ui.cat(&.{ pos, "   · ", hint }), w)) });
        }
        return b.str();
    }
};

/// list plus key, as a new list in a (copies of a picker must not share tick
/// storage); list itself when key is empty or already there.
pub fn with(a: std.mem.Allocator, list: []const []const u8, key: []const u8) []const []const u8 {
    if (key.len == 0 or has(list, key)) return list;
    const out = a.alloc([]const u8, list.len + 1) catch app.oom();
    @memcpy(out[0..list.len], list);
    out[list.len] = key;
    return out;
}

fn without(list: []const []const u8, key: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (list) |k| if (!std.mem.eql(u8, k, key)) app.append([]const u8, &out, k);
    return out.items;
}

/// Whether key is a single printable character (not a key name).
pub fn isChar(key: []const u8) bool {
    if (key.len == 0 or key[0] < 0x20) return false;
    const n = std.unicode.utf8ByteSequenceLength(key[0]) catch return false;
    return n == key.len;
}
