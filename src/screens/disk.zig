// disk.zig: the Where to install step: the strategy for the picked disk.
const model = @import("../model.zig");
const disks = @import("../disks.zig");
const list = @import("list.zig");
const L = list.For(.disk);
const Model = model.Model;

pub const icon = "\u{f0a0}";
pub const State = list.State;
pub const key = L.key;
pub const typing = L.typing;
pub const resize = L.resize;
pub const body = L.body;
pub const hints = L.hints;

/// The step list was built before any disk was chosen: swap in the picked
/// disk's strategies.
pub fn load(m: *Model) void {
    const c = model.diskStrategyChoices(disks.sysDiskLayout(m.disk_dev));
    L.loadItems(m, c.items, c.disabled);
}
