// fonts.zig: the Fonts step. Its logic and body live in ../fonts.zig.
const ui = @import("../ui.zig");
const app = @import("../app.zig");
const i18n = @import("../i18n.zig");
const model = @import("../model.zig");
const update = @import("../update.zig");
const views = @import("../views.zig");
const fonts = @import("../fonts.zig");
const list = @import("list.zig");
const L = list.For(.fonts);
const Model = model.Model;
const Cmd = update.Cmd;

const keyHint = views.keyHint;

pub const icon = "\u{f031}";
pub const State = list.State;
pub const load = fonts.loadFonts;
pub const typing = L.typing;
pub const resize = L.resize;
pub const body = fonts.fontsBody;

pub fn key(m: *Model, k: []const u8) Cmd {
    fonts.fontsKey(m, k);
    return .none;
}

/// Must fit 80 columns; "/ search" is on the list's own status line.
pub fn hints(_: *const Model) []const []const u8 {
    return ui.fa.dupe([]const u8, &.{ keyHint("↑↓/jk", i18n.t("move")), keyHint("tab", i18n.t("keep")), keyHint("s/r/m", i18n.t("default")), keyHint("enter", i18n.t("next")), keyHint("esc", i18n.t("back")), keyHint("q", i18n.t("quit")) }) catch app.oom();
}
