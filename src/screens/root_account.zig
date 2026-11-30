// root_account.zig: the Root account step. The logic and body are in
// ../accounts.zig.
const model = @import("../model.zig");
const update = @import("../update.zig");
const accounts = @import("../accounts.zig");
const common = @import("common.zig");
const Model = model.Model;
const Cmd = update.Cmd;

pub const icon = "\u{f023}";
pub const load = accounts.loadRootAccount;
pub const body = accounts.rootAccountBody;
pub const hints = common.accountHints;

/// Typing the root password.
pub fn typing(m: *const Model) bool {
    return m.accounts.root_stage > 0;
}

pub fn key(m: *Model, k: []const u8) Cmd {
    accounts.rootAccountKey(m, k);
    return .none;
}
