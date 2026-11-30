// Every ported test file (one Zig test per Go test case).
test {
    _ = @import("accounts_test.zig");
    _ = @import("alongside_test.zig");
    _ = @import("arena_test.zig");
    _ = @import("backend_test.zig");
    _ = @import("done_test.zig");
    _ = @import("flow_test.zig");
    _ = @import("fonts_test.zig");
    _ = @import("layout_test.zig");
    _ = @import("navigation_test.zig");
    _ = @import("lists_test.zig");
    _ = @import("custom_test.zig");
    _ = @import("golden_test.zig");
    _ = @import("keyboard_test.zig");
    _ = @import("multi_test.zig");
    _ = @import("partition_test.zig");
    _ = @import("resize_test.zig");
    _ = @import("system_test.zig");
}
