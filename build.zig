// Build: zig build --cache-dir /tmp/zig-cache --prefix /tmp/zig-out
// Tests: zig build test --cache-dir /tmp/zig-cache
//
// The default target is a static x86_64 Linux binary for a baseline CPU, so the
// same file runs on any x86_64 Void machine (no libc is linked).
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .default_target = .{
        .cpu_arch = .x86_64,
        .os_tag = .linux,
        .abi = .musl,
        .cpu_model = .baseline,
    } });
    // Debug by default; release builds: -Doptimize=ReleaseSafe.
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The font catalog ships inside the binary (app.paths.font_catalog or
    // VOID_FONT_CATALOG override it).
    mod.addAnonymousImport("fonts.tsv", .{ .root_source_file = b.path("data/fonts.tsv") });

    const exe = b.addExecutable(.{ .name = "void-installer", .root_module = mod });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run the installer").dependOn(&run_cmd.step);

    const tests = b.addTest(.{ .root_module = mod });
    const run_tests = b.addRunArtifact(tests);
    // Tests read testdata/ relative to the package root.
    run_tests.setCwd(b.path("."));
    b.step("test", "Run all tests").dependOn(&run_tests.step);
}
