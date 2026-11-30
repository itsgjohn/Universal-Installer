// timezone.zig: the Time zone step.
const list = @import("list.zig");
const L = list.For(.timezone);

pub const icon = "\u{f017}";
pub const State = list.State;
pub const load = L.load;
pub const key = L.key;
pub const typing = L.typing;
pub const resize = L.resize;
pub const body = L.body;
pub const hints = L.hints;
