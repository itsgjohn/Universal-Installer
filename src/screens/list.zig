// list.zig: what the list steps share (keyboard, switch key, locale, time zone,
// target disk, strategy; fonts and custom use the picker part). Each of them
// keeps its own picker in `State` and takes the helpers bound to it from
// `For(id)`, adding only what is its own.
const ui = @import("../ui.zig");
const i18n = @import("../i18n.zig");
const model = @import("../model.zig");
const update = @import("../update.zig");
const views = @import("../views.zig");
const screen = @import("../screen.zig");
const common = @import("common.zig");
const Model = model.Model;
const Item = model.Item;
const Picker = model.Picker;
const StepId = screen.StepId;
const Cmd = update.Cmd;

const keyHint = views.keyHint;

/// A list step's own fields: its picker.
pub const State = struct { pick: Picker = .{} };

/// The list helpers for step id, working on its picker.
pub fn For(comptime id: StepId) type {
    return struct {
        pub fn pick(m: *Model) *Picker {
            return &@field(m.screens, @tagName(id)).pick;
        }

        pub fn view(m: *const Model) *const Picker {
            return &@field(m.screens, @tagName(id)).pick;
        }

        /// Fills the picker with the step's own items.
        pub fn load(m: *Model) void {
            loadItems(m, m.cur().items, &.{});
        }

        /// Fills the picker with items; the disabled keys are dimmed and refuse
        /// to commit. A multi-select step gets its main pick and extras back.
        pub fn loadItems(m: *Model, items: []const Item, disabled: []const []const u8) void {
            const s = m.cur();
            const p = pick(m);
            p.* = Picker.init(items, s.numbered);
            p.disabled = disabled;
            p.height = views.listRows(m);
            const mu = s.multi orelse return;
            p.setMulti(.{ .sel = m.picks.sel(s.key), .main_tag = mu.tag, .hint = mu.hint });
        }

        /// Sends k to the picker. On a pick, stores it under the step's key and
        /// returns the item; the caller moves on.
        pub fn commit(m: *Model, k: []const u8) ?Item {
            const p = pick(m);
            const sel = p.update(k) orelse return null;
            // Commit from the picker's own list, never the step's items: a
            // screen can swap other items into the picker (the disk's
            // strategies), and committing the static list once stored "whole"
            // for a displayed "alongside".
            const item = p.items[sel];
            m.picks.putSel(m.cur().key, if (p.multi) |mu| mu.sel else .{ .main = item.key });
            return item;
        }

        /// Commits a pick and moves to the next step.
        pub fn key(m: *Model, k: []const u8) Cmd {
            if (commit(m, k) != null) m.advance();
            return .none;
        }

        pub fn typing(m: *const Model) bool {
            return view(m).searching;
        }

        pub fn resize(m: *Model) void {
            pick(m).height = views.listRows(m);
        }

        /// The step's description lines, then the list.
        pub fn body(m: *const Model, inner: i64) []const u8 {
            return bodyWith(m, inner, m.cur().desc, "");
        }

        /// lines, an optional warning box, then the list.
        pub fn bodyWith(m: *const Model, inner: i64, lines: []const []const u8, warning: []const u8) []const u8 {
            var c: ui.Buf = .{};
            c.add(&.{common.descLines(lines, inner)});
            if (warning.len > 0) {
                const style = ui.sty().foreground(ui.c_yell).width(@intCast(@max(inner, 0)));
                c.add(&.{ "\n", ui.render(style, ui.cat(&.{ "⚠ ", warning })), "\n" });
            }
            c.add(&.{ "\n", view(m).view(inner, m.phase) });
            return c.str();
        }

        pub fn hints(m: *const Model) []const []const u8 {
            const p = view(m);
            const help = keyHint("?", i18n.t("help"));
            const back = keyHint("esc", i18n.t("back"));
            const quit = keyHint("q", i18n.t("quit"));
            var parts: ui.Lines = .{};
            if (p.multi != null) {
                // "/ search" is on the list's own status line; this must fit 80
                // columns.
                parts.add(&.{ keyHint("↑↓/jk", i18n.t("move")), keyHint("tab", i18n.t("keep")), keyHint("enter", i18n.t("main")), help, back, quit });
            } else {
                parts.add(&.{ keyHint("↑↓/jk", i18n.t("move")), keyHint("/", i18n.t("filter")) });
                if (p.numbered) parts.add(&.{keyHint("1-9", i18n.t("quick"))});
                parts.add(&.{ keyHint("enter", i18n.t("select")), help, back, quit });
            }
            return parts.items();
        }
    };
}
