// administrator.zig: the Administrator account step. The logic and body are
// in ../accounts.zig.
const model = @import("../model.zig");
const update = @import("../update.zig");
const accounts = @import("../accounts.zig");
const common = @import("common.zig");
const Model = model.Model;
const Cmd = update.Cmd;

pub const icon = "\u{f007}";
pub const load = accounts.loadAdministrator;
pub const body = accounts.administratorBody;
pub const hints = common.accountHints;

/// Every key goes into one of the fields.
pub fn typing(_: *const Model) bool {
    return true;
}

pub fn key(m: *Model, k: []const u8) Cmd {
    accounts.adminAccountKey(m, k);
    return .none;
}
