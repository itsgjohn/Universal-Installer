// screen.zig: the wizard's steps by id, and the dispatch to each step's own
// file in screens/. A screen file exposes any of these; the ones it leaves out
// fall back to the defaults below:
//
//   load(m)            entering the step (default: nothing)
//   key(m, k) Cmd      one key, after the global ones (required)
//   typing(m) bool     keys go into a text field: ? q esc are not global
//   body(m, inner)     the card below the title (required)
//   hints(m)           the footer's key hints (required)
//   active(m) bool     whether the flow visits the step (default: true)
//   railValue(m, s)    the value beside a done step on the rail
//                      (default: the step's pick)
//   resize(m)          the grid changed size (default: nothing)
//   icon               nerd-font glyph on the rail (required)
//   keep_bottom        the card ends in Yes/No buttons, so clamping keeps
//                      its bottom (default: false)
//   State              the step's own fields, kept at m.screens.<id> (see
//                      States; default: none)
const std = @import("std");
const model = @import("model.zig");
const update = @import("update.zig");
const Model = model.Model;
const Step = model.Step;
const Cmd = update.Cmd;

pub const StepId = enum {
    keyboard,
    switch_key,
    locale,
    fonts,
    timezone,
    network,
    hardware,
    diskpick,
    disk,
    partitions,
    custom,
    hostname,
    administrator,
    root_account,
    other_people,
    encryption,
    review,
};

/// The file that implements step id.
fn Screen(comptime id: StepId) type {
    return switch (id) {
        .keyboard => @import("screens/keyboard.zig"),
        .switch_key => @import("screens/switch_key.zig"),
        .locale => @import("screens/locale.zig"),
        .fonts => @import("screens/fonts.zig"),
        .timezone => @import("screens/timezone.zig"),
        .network => @import("screens/network.zig"),
        .hardware => @import("screens/hardware.zig"),
        .diskpick => @import("screens/diskpick.zig"),
        .disk => @import("screens/disk.zig"),
        .partitions => @import("screens/partitions.zig"),
        .custom => @import("screens/custom.zig"),
        .hostname => @import("screens/hostname.zig"),
        .administrator => @import("screens/administrator.zig"),
        .root_account => @import("screens/root_account.zig"),
        .other_people => @import("screens/other_people.zig"),
        .encryption => @import("screens/encryption.zig"),
        .review => @import("screens/review.zig"),
    };
}

/// A screen's own fields: its file's `State`, or an empty struct.
pub fn StateOf(comptime id: StepId) type {
    const S = Screen(id);
    return if (@hasDecl(S, "State")) S.State else struct {};
}

/// Every screen's own fields, one per step id and named after it, so a screen
/// reads only its own: `m.screens.encryption.stage`. Built from StepId, so a
/// new step needs no line here. Each field starts at its State's defaults.
pub const States = blk: {
    const names = @typeInfo(StepId).@"enum".field_names;
    var types: [names.len]type = undefined;
    var attrs: [names.len]std.builtin.Type.Struct.FieldAttributes = undefined;
    for (names, &types, &attrs) |name, *T, *a| {
        T.* = StateOf(@field(StepId, name));
        const start: T.* = .{};
        a.* = .{ .default_value_ptr = &start };
    }
    break :blk @Struct(.auto, null, names, &types, &attrs);
};

pub fn load(m: *Model) void {
    switch (m.cur().id) {
        inline else => |id| if (@hasDecl(Screen(id), "load")) Screen(id).load(m),
    }
}

pub fn key(m: *Model, k: []const u8) Cmd {
    return switch (m.cur().id) {
        inline else => |id| Screen(id).key(m, k),
    };
}

pub fn typing(m: *const Model) bool {
    return switch (m.cur().id) {
        inline else => |id| if (@hasDecl(Screen(id), "typing")) Screen(id).typing(m) else false,
    };
}

pub fn body(m: *const Model, inner: i64) []const u8 {
    return switch (m.cur().id) {
        inline else => |id| Screen(id).body(m, inner),
    };
}

pub fn hints(m: *const Model) []const []const u8 {
    return switch (m.cur().id) {
        inline else => |id| Screen(id).hints(m),
    };
}

pub fn resize(m: *Model) void {
    switch (m.cur().id) {
        inline else => |id| if (@hasDecl(Screen(id), "resize")) Screen(id).resize(m),
    }
}

/// Whether the flow visits step s.
pub fn active(m: *const Model, s: Step) bool {
    return switch (s.id) {
        inline else => |id| if (@hasDecl(Screen(id), "active")) Screen(id).active(m) else true,
    };
}

/// The value the rail shows beside done step s; "" for none.
pub fn railValue(m: *const Model, s: Step) []const u8 {
    return switch (s.id) {
        inline else => |id| if (@hasDecl(Screen(id), "railValue")) Screen(id).railValue(m) else m.picks.get(s.key),
    };
}

pub fn icon(id: StepId) []const u8 {
    return switch (id) {
        inline else => |i| Screen(i).icon,
    };
}

pub fn keepBottom(id: StepId) bool {
    return switch (id) {
        inline else => |i| @hasDecl(Screen(i), "keep_bottom") and Screen(i).keep_bottom,
    };
}
