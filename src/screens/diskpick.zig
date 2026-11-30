// diskpick.zig: the Target disk step.
const model = @import("../model.zig");
const update = @import("../update.zig");
const disks = @import("../disks.zig");
const list = @import("list.zig");
const L = list.For(.diskpick);
const Model = model.Model;
const Cmd = update.Cmd;

pub const icon = "\u{f0a0}";
pub const State = list.State;
pub const load = L.load;
pub const typing = L.typing;
pub const resize = L.resize;
pub const hints = L.hints;

pub fn key(m: *Model, k: []const u8) Cmd {
    const item = L.commit(m, k) orelse return .none;
    m.disk_dev = item.key;
    m.disk_total = disks.sysDiskSize(m.disk_dev);
    m.disk_bytes = disks.sysDiskBytes(m.disk_dev);
    m.advance();
    return .none;
}

/// The list, with a warning when no installable disk was found.
pub fn body(m: *const Model, inner: i64) []const u8 {
    return L.bodyWith(m, inner, m.cur().desc, m.disk_hint);
}
