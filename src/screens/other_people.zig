// other_people.zig: the Other people step. The logic and the list are in
// ../accounts.zig.
const ui = @import("../ui.zig");
const model = @import("../model.zig");
const update = @import("../update.zig");
const accounts = @import("../accounts.zig");
const common = @import("common.zig");
const Model = model.Model;
const Cmd = update.Cmd;

pub const icon = "\u{f0c0}";
pub const load = accounts.loadOtherPeople;
pub const hints = common.accountHints;

/// Filling in a new person.
pub fn typing(m: *const Model) bool {
    return m.accounts.people_adding;
}

pub fn key(m: *Model, k: []const u8) Cmd {
    accounts.otherPeopleKey(m, k);
    return .none;
}

pub fn body(m: *const Model, inner: i64) []const u8 {
    return ui.cat(&.{ common.descLines(m.cur().desc, inner), "\n", accounts.otherPeopleBody(m, inner) });
}
