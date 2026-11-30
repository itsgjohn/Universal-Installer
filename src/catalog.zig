// catalog.zig: the font catalog's rows and parser (data/fonts.tsv).
const std = @import("std");
const app = @import("app.zig");
const strings = @import("strings.zig");

const lines = strings.lines;

/// One row of the font catalog (data/fonts.tsv, format in its header).
pub const Font = struct {
    family: []const u8,
    package: []const u8,
    kinds: []const []const u8, // the first is the screen group
    langs: []const []const u8,
    /// "sans", "serif" or "mono": the starting default; "keep": starts ticked.
    suggested: []const u8 = "",

    pub fn hasKind(f: Font, kind: []const u8) bool {
        return strings.has(f.kinds, kind);
    }

    /// Whether choosing locale (en_US.UTF-8, sr_RS@latin) pre-ticks the font:
    /// "ar" matches every ar_*, "zh_TW" only that one.
    pub fn forLocale(f: Font, locale: []const u8) bool {
        const base = strings.localeBase(locale);
        for (f.langs) |l| {
            if (std.mem.eql(u8, base, l)) return true;
            if (std.mem.startsWith(u8, base, l) and base.len > l.len and base[l.len] == '_') return true;
        }
        return false;
    }
};

const builtin_catalog = @embedFile("fonts.tsv");

/// The font catalog, parsed once at startup by loadFontCatalog (tests: Env.init).
pub var font_catalog: []const Font = &.{};

/// Reads the font catalog into font_catalog: app.paths.font_catalog, else
/// VOID_FONT_CATALOG, else the copy built into the installer. A path that is set
/// but cannot be read is an error, not a silent fallback: the backend would
/// otherwise get packages from a different list than the one asked for.
pub fn loadFontCatalog() error{FontCatalogUnreadable}!void {
    const path = fontCatalogPath();
    if (path.len == 0) {
        font_catalog = parseFontCatalog(builtin_catalog);
        return;
    }
    const text = app.readFile(path) orelse return error.FontCatalogUnreadable;
    font_catalog = parseFontCatalog(text);
}

/// The catalog file asked for, "" for the built-in copy.
pub fn fontCatalogPath() []const u8 {
    return if (app.paths.font_catalog.len > 0) app.paths.font_catalog else app.getenv("VOID_FONT_CATALOG");
}

/// Parses the catalog; rows with fewer than five columns are skipped.
pub fn parseFontCatalog(text: []const u8) []const Font {
    const list = struct {
        fn f(col: []const u8) []const []const u8 {
            var out: std.ArrayList([]const u8) = .empty;
            if (std.mem.eql(u8, col, "-")) return out.items;
            var it = std.mem.tokenizeScalar(u8, col, ',');
            while (it.next()) |w| app.append([]const u8, &out, std.mem.trim(u8, w, " "));
            return out.items;
        }
    }.f;
    var out: std.ArrayList(Font) = .empty;
    var rows = lines(text);
    while (rows.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0 or line[0] == '#') continue;
        var cols: [5][]const u8 = undefined;
        var n: usize = 0;
        var it = std.mem.splitScalar(u8, line, '\t');
        while (it.next()) |c| : (n += 1) {
            if (n < cols.len) cols[n] = std.mem.trim(u8, c, " ");
        }
        if (n < cols.len or cols[0].len == 0 or cols[1].len == 0) continue;
        const kinds = list(cols[2]);
        if (kinds.len == 0) continue;
        app.append(Font, &out, .{
            .family = app.keep(cols[0]),
            .package = app.keep(cols[1]),
            .kinds = kinds,
            .langs = list(cols[3]),
            .suggested = if (std.mem.eql(u8, cols[4], "-")) "" else cols[4],
        });
    }
    return out.items;
}
