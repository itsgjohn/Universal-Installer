// keyboard.zig: the Keyboard layout step: a main layout plus extras.
const model = @import("../model.zig");
const update = @import("../update.zig");
const xkb = @import("../xkb.zig");
const list = @import("list.zig");
const L = list.For(.keyboard);
const Model = model.Model;
const Cmd = update.Cmd;

pub const icon = "\u{f11c}";
pub const State = list.State;
pub const load = L.load;
pub const typing = L.typing;
pub const resize = L.resize;
pub const body = L.body;
pub const hints = L.hints;

pub fn key(m: *Model, k: []const u8) Cmd {
    if (L.commit(m, k) == null) return .none;
    // Applies the main layout and moves on. The graphical session instead
    // relaunches cage under it; the extras ride along in the relaunch file.
    const main = m.picks.get(model.pickKey(.keyboard));
    if (xkb.keymapRelaunch(main, m.picks.extras(model.pickKey(.keyboard)), m.xkbOptions())) return .quit;
    xkb.applyKeymap(main);
    m.advance();
    return .none;
}
