// locale.zig: the System locale step: a main language plus extras to keep.
const model = @import("../model.zig");
const lists = @import("../lists.zig");
const list = @import("list.zig");
const L = list.For(.locale);
const Model = model.Model;

pub const icon = "\u{f0ac}";
pub const State = list.State;
pub const key = L.key;
pub const typing = L.typing;
pub const resize = L.resize;
pub const body = L.body;
pub const hints = L.hints;

/// Keeps the keyboard's own country's locales in front.
pub fn load(m: *Model) void {
    L.loadItems(m, lists.promoteKbLocales(m.cur().items, m.picks.get(model.pickKey(.keyboard))), &.{});
}
