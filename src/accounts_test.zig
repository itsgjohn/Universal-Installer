const std = @import("std");
const t = std.testing;
const app = @import("app.zig");
const accounts = @import("accounts.zig");
const model = @import("model.zig");
const password = @import("password.zig");
const h = @import("testing.zig");
const install = @import("install.zig");

fn crypt(pw: []const u8, salt: []const u8) []const u8 {
    var out: password.Hash = undefined;
    return app.keep(password.sha512Crypt(pw, salt, &out));
}

test "account env exports the primary, root and extra users" {
    const e = h.Env.init();
    defer e.deinit();
    app.paths.runtime_dir = app.join(&.{ e.dir, "/run" });

    const admin_hash = crypt("admin password", "adminsalt");
    const root_hash = crypt("root password", "rootsalt");
    const alex_hash = crypt("alex password", "alexsalt");
    const jo_hash = crypt("jo password", "josalt");
    var m = h.withPicks(&.{ .{ "username", "owner" }, .{ "keyboard", "us" }, .{ "disk", "whole" } });
    m.pw_hash = admin_hash;
    m.accounts = .{
        .admin_full_name = "Owner Person",
        .root_mode = accounts.root_password,
        .root_hash = root_hash,
        .people = &.{
            .{ .name = "alex", .full_name = "Alex Person", .role = accounts.role_admin, .permissions = &.{ "devices", "virtualization" }, .password_hash = alex_hash, .limit_bytes = 4096 },
            .{ .name = "jo", .role = accounts.role_standard, .password_hash = jo_hash },
        },
        .default_home_limit = 8192,
    };

    const res = install.installEnvChecked(&m);
    try t.expectEqual(null, res.err);
    const want = [_]h.KV{
        .{ "VOID_USERNAME", "owner" },
        .{ "VOID_PASSWORD_HASH", admin_hash },
        .{ "VOID_FULLNAME", "Owner Person" },
        .{ "VOID_ROOT_MODE", accounts.root_password },
        .{ "VOID_ROOT_PASSWORD_HASH", root_hash },
        .{ "VOID_HOME_LIMIT_BYTES", "8192" },
    };
    for (want) |kv| try t.expectEqualStrings(kv[1], h.envValue(res.env, kv[0]).?);

    const path = h.envValue(res.env, "VOID_EXTRA_USERS_FILE").?;
    try t.expectEqualStrings(app.join(&.{ app.paths.runtime_dir, "/extra-users.tsv" }), path);
    const data = app.readFile(path).?;
    try t.expectEqualStrings(app.join(&.{
        "alex\tAlex Person\tadmin\tdevices,virtualization\t", alex_hash, "\t4096\n",
        "jo\t\tstandard\tdevices\t",                          jo_hash,   "\t0\n",
    }), data);
    const st = try std.Io.Dir.cwd().statFile(t.io, path, .{});
    try t.expectEqual(0o600, st.permissions.toMode() & 0o777);
}

test "account env locks root and omits optional values" {
    const e = h.Env.init();
    defer e.deinit();
    app.paths.runtime_dir = e.dir;

    var m = h.withPicks(&.{.{ "username", "owner" }});
    m.pw_hash = crypt("password", "ownersalt");
    m.accounts.root_mode = accounts.root_locked;
    const res = accounts.accountsEnv(&m);
    try t.expectEqual(null, res.err);
    try t.expectEqualStrings(accounts.root_locked, h.envValue(res.env, "VOID_ROOT_MODE").?);
    for ([_][]const u8{ "VOID_FULLNAME", "VOID_ROOT_PASSWORD_HASH", "VOID_EXTRA_USERS_FILE", "VOID_HOME_LIMIT_BYTES" }) |key| {
        try t.expectEqual(null, h.envValue(res.env, key));
    }
}

test "account names: bad, duplicate and reserved ones are rejected" {
    const e = h.Env.init();
    defer e.deinit();
    for ([_][]const u8{ "", "Nero", "9nero", "has space", "has.dot", "abcdefghijklmnopqrstuvwxyzabcdefg" }) |name| {
        try t.expect(accounts.validateAccountName(name, &.{}) != null);
    }
    for ([_][]const u8{ "root", "nobody", "nogroup", "daemon", "http", "systemd-network", "systemd-anything", "sddm" }) |name| {
        try t.expect(accounts.validateAccountName(name, &.{}) != null);
    }
    try t.expect(accounts.validateAccountName("nero", &.{ "owner", "nero" }) != null);
    for ([_][]const u8{ "nero", "_setup", "mary-jane", "person_2" }) |name| {
        try t.expectEqual(null, accounts.validateAccountName(name, &.{}));
    }
}

test "extra users TSV rejects duplicate and reserved names" {
    const e = h.Env.init();
    defer e.deinit();
    const hash = crypt("password", "testsalt");
    const cases = [_][]const accounts.Account{
        &.{.{ .name = "owner", .role = accounts.role_standard, .password_hash = hash }},
        &.{
            .{ .name = "alex", .role = accounts.role_standard, .password_hash = hash },
            .{ .name = "alex", .role = accounts.role_admin, .password_hash = hash },
        },
        &.{.{ .name = "root", .role = accounts.role_admin, .password_hash = hash }},
    };
    for (cases) |people| try t.expect(accounts.extraUsersTSV("owner", people) == .err);
}

// From password_test.go.
test "the administrator step commits a hash" {
    const e = h.Env.init();
    defer e.deinit();
    app.paths.runtime_dir = e.dir;
    const pw = "void-install-backend-pw";

    var m: h.Model = .{ .state = .wizard, .flow = model.steps() };
    m.idx = model.flowIndex(m.flow, "administrator").?;
    m.loadStep();
    const type_ = struct {
        fn f(mm: *h.Model, s: []const u8) void {
            for (0..s.len) |i| accounts.adminAccountKey(mm, s[i .. i + 1]);
        }
    }.f;

    accounts.adminAccountKey(&m, "enter"); // default username
    accounts.adminAccountKey(&m, "enter"); // optional full name
    type_(&m, pw);
    accounts.adminAccountKey(&m, "enter");
    try t.expectEqual(3, m.accounts.admin_field);
    type_(&m, pw ++ "x");
    accounts.adminAccountKey(&m, "enter");
    // A mismatch re-prompts with an error and no hash.
    try t.expectEqual(2, m.accounts.admin_field);
    try t.expectEqualStrings("", m.pw_hash);
    try t.expect(m.accounts.admin_err.len > 0);

    const at = m.idx;
    type_(&m, pw);
    accounts.adminAccountKey(&m, "enter");
    type_(&m, pw);
    accounts.adminAccountKey(&m, "enter");
    try t.expectEqualStrings("", m.accounts.admin_err);
    try t.expectEqualStrings("you", m.picks.get("username"));
    try t.expectEqualStrings("set", m.picks.get("password"));
    try t.expect(m.idx > at);
    try t.expect(m.pw_hash.len > 0);

    const hash = h.envValue(install.installEnv(&m), "VOID_PASSWORD_HASH").?;
    try t.expectEqualStrings(m.pw_hash, hash);
    var parts = std.mem.splitScalar(u8, hash, '$');
    _ = parts.next();
    _ = parts.next();
    const salt = parts.next().?;
    try t.expect(parts.next() != null and parts.next() == null);
    try t.expectEqualStrings(hash, crypt(pw, salt));
}
