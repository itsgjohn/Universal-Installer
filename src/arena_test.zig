// Redrawing a screen must not grow the permanent arena: main.zig draws on every
// tick, so a per-frame allocation in app.arena leaks for as long as the
// installer runs. Rendered text belongs in the frame arena (ui.fa).
const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const ui = @import("ui.zig");
const model = @import("model.zig");
const snapshot = @import("snapshot.zig");
const h = @import("testing.zig");
const views = @import("views.zig");

/// Wraps an allocator and counts the bytes asked of it.
const Counting = struct {
    child: std.mem.Allocator,
    bytes: usize = 0,

    fn allocator(c: *Counting) std.mem.Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(p: *anyopaque, len: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(p));
        c.bytes += len;
        return c.child.rawAlloc(len, a, ra);
    }
    fn resize(p: *anyopaque, mem: []u8, a: std.mem.Alignment, len: usize, ra: usize) bool {
        const c: *Counting = @ptrCast(@alignCast(p));
        if (len > mem.len) c.bytes += len - mem.len;
        return c.child.rawResize(mem, a, len, ra);
    }
    fn remap(p: *anyopaque, mem: []u8, a: std.mem.Alignment, len: usize, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(p));
        if (len > mem.len) c.bytes += len - mem.len;
        return c.child.rawRemap(mem, a, len, ra);
    }
    fn free(p: *anyopaque, mem: []u8, a: std.mem.Alignment, ra: usize) void {
        const c: *Counting = @ptrCast(@alignCast(p));
        c.child.rawFree(mem, a, ra);
    }
};

/// A machine that answers nothing, so no probe depends on this one.
fn quietMachine(_: []const []const u8) app.Output {
    return .{ .ok = false, .stdout = "" };
}

/// Bytes app.arena gained over 20 redraws of m, or null for none. The first
/// frame is not counted: it may fill one-time caches.
fn redrawGrowth(m: *const model.Model, counter: *Counting, frames: *std.heap.ArenaAllocator) ?usize {
    _ = views.view(m);
    _ = frames.reset(.retain_capacity);
    const before = counter.bytes;
    for (0..20) |_| {
        _ = views.view(m);
        _ = frames.reset(.retain_capacity);
    }
    const grown = counter.bytes - before;
    return if (grown > 0) grown else null;
}

test "redrawing any screen does not grow the permanent arena" {
    const e = h.Env.init();
    defer e.deinit();
    const real = app.runner;
    app.runner = quietMachine;
    defer app.runner = real;
    var frames = std.heap.ArenaAllocator.init(t.allocator);
    defer frames.deinit();
    ui.fa = frames.allocator();
    var counter: Counting = .{ .child = app.arena };
    app.arena = counter.allocator();
    defer app.arena = counter.child;

    var leaks: usize = 0;
    // The screens around the wizard.
    for ([_]model.State{ .welcome, .install, .done, .failed }) |state| {
        var m = snapshot.mk("whole");
        m.state = state;
        if (redrawGrowth(&m, &counter, &frames)) |grown| {
            std.debug.print("{s}: app.arena grew {d} bytes over 20 redraws\n", .{ @tagName(state), grown });
            leaks += 1;
        }
    }
    for ([_][]const u8{ "whole", "alongside", "custom" }) |strategy| {
        var m = snapshot.mk(strategy);
        // Extra layouts and locales take Review's longer paths.
        m.picks.putSel("keyboard", .{ .main = m.picks.get("keyboard"), .extras = &.{ "de", "fr" } });
        m.picks.putSel("locale", .{ .main = m.picks.get("locale"), .extras = &.{"de_DE.UTF-8"} });
        if (std.mem.eql(u8, strategy, "custom")) m.custom = .{ .disk = m.disk_dev, .parts = snapshot.snapshotParts() };
        for (0..m.flow.len) |i| {
            if (!m.stepActive(i)) continue;
            m.idx = i;
            m.loadStep();
            m.enter_pos = 1;
            if (redrawGrowth(&m, &counter, &frames)) |grown| {
                std.debug.print("{s}/{s}: app.arena grew {d} bytes over 20 redraws\n", .{ strategy, m.flow[i].key, grown });
                leaks += 1;
            }
        }
    }
    try t.expectEqual(0, leaks);
}
