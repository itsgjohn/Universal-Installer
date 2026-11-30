// strings.zig: small text helpers for the files that read command output and
// system files. Lists returned here live in the permanent arena.
const std = @import("std");
const app = @import("app.zig");

pub const contains = struct {
    fn f(s: []const u8, needle: []const u8) bool {
        return std.mem.indexOf(u8, s, needle) != null;
    }
}.f;

/// Whether list holds s.
pub fn has(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

/// A locale's language and territory: "sr_RS" for "sr_RS.UTF-8@latin".
pub fn localeBase(locale: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, locale, ".@") orelse locale.len;
    return locale[0..end];
}

pub const whitespace = " \t\r\n\x0b\x0c";

pub fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, whitespace);
}

/// The whitespace-separated words of s (Go: strings.Fields).
pub fn fields(s: []const u8) []const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, s, whitespace);
    while (it.next()) |f| app.append([]const u8, &list, f);
    return list.items;
}

pub fn lines(s: []const u8) std.mem.SplitIterator(u8, .scalar) {
    return std.mem.splitScalar(u8, s, '\n');
}

pub fn lower(s: []const u8) []const u8 {
    const out = app.arena.alloc(u8, s.len) catch app.oom();
    return std.ascii.lowerString(out, s);
}

pub fn upper(s: []const u8) []const u8 {
    const out = app.arena.alloc(u8, s.len) catch app.oom();
    return std.ascii.upperString(out, s);
}

/// A decimal integer, or null (no "_" separators, unlike std.fmt.parseInt).
pub fn parseInt(comptime T: type, s: []const u8) ?T {
    if (std.mem.indexOfScalar(u8, s, '_') != null) return null;
    return std.fmt.parseInt(T, s, 10) catch null;
}

pub fn parseI64(s: []const u8) i64 {
    return parseInt(i64, s) orelse 0;
}

pub fn listWords(out: []const u8) []const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = lines(out);
    while (it.next()) |l| {
        const s = trim(l);
        if (s.len > 0) app.append([]const u8, &list, s);
    }
    return list.items;
}
