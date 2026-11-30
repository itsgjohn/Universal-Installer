// accounts.zig: the administrator, root and other-people steps, and the account
// part of the backend environment.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const i18n = @import("i18n.zig");
const password = @import("password.zig");
const views = @import("views.zig");
const Model = @import("model.zig").Model;

const eql = std.mem.eql;

pub const role_admin = "admin";
pub const role_standard = "standard";
pub const root_locked = "locked";
pub const root_password = "password";
pub const max_home_limit_bytes: u64 = std.math.maxInt(i64);

const reserved_accounts = [_][]const u8{
    "root",     "nobody", "nogroup", "bin",     "daemon",
    "adm",      "mail",   "ftp",     "http",    "operator",
    "shutdown", "halt",   "sync",    "games",   "man",
    "lp",       "news",   "uucp",    "proxy",   "backup",
    "list",     "irc",    "gnats",   "dbus",    "polkitd",
    "avahi",    "cups",   "sddm",    "greeter",
};

pub const Account = struct {
    name: []const u8 = "",
    full_name: []const u8 = "",
    role: []const u8 = "",
    permissions: []const []const u8 = &.{},
    password_hash: []const u8 = "",
    limit_bytes: u64 = 0,
};

pub const State = struct {
    admin_name: []const u8 = "",
    admin_full_name: []const u8 = "",
    admin_password: []const u8 = "",
    admin_confirm: []const u8 = "",
    admin_field: i64 = 0,
    admin_err: []const u8 = "",

    root_mode: []const u8 = "",
    root_stage: u8 = 0,
    root_password: []const u8 = "",
    root_confirm: []const u8 = "",
    root_hash: []const u8 = "",
    root_err: []const u8 = "",

    people: []const Account = &.{},
    people_adding: bool = false,
    people_cursor: i64 = 0,
    person_field: i64 = 0,
    person_name: []const u8 = "",
    person_role: []const u8 = "",
    person_pass: []const u8 = "",
    person_confirm: []const u8 = "",
    person_err: []const u8 = "",

    default_home_limit: u64 = 0,
};

/// Lowercase, starting with a letter or "_", at most 32 characters.
fn nameShape(name: []const u8) bool {
    if (name.len == 0 or name.len > 32) return false;
    for (name, 0..) |c, i| {
        const first = std.ascii.isLower(c) or c == '_';
        if (first) continue;
        if (i == 0 or !(std.ascii.isDigit(c) or c == '-')) return false;
    }
    return true;
}

/// Why name cannot be used for an account, or null.
pub fn validateAccountName(name: []const u8, existing: []const []const u8) ?[]const u8 {
    if (!nameShape(name)) return i18n.t("lowercase; start with a letter or _; 32 characters at most");
    if (std.mem.startsWith(u8, name, "systemd-")) return i18n.t("that name is reserved by the system");
    for (reserved_accounts) |r| if (eql(u8, r, name)) return i18n.t("that name is reserved by the system");
    for (existing) |other| if (eql(u8, name, other)) return i18n.t("that account name is already in use");
    return null;
}

pub fn validateUniqueAccountName(m: *const Model, name: []const u8, include_administrator: bool) ?[]const u8 {
    if (validateAccountName(name, &.{})) |err| return err;
    const taken = i18n.t("that account name is already in use");
    if (include_administrator and eql(u8, name, m.accounts.admin_name)) return taken;
    for (m.accounts.people) |p| if (eql(u8, name, p.name)) return taken;
    return null;
}

pub fn validateAccountFullName(name: []const u8) ?[]const u8 {
    for (name) |c| {
        if (c == ':' or c < 0x20 or c == 0x7f) return i18n.t("full name contains an unsupported character");
    }
    return null;
}

pub fn loadAccountsStep(m: *Model, key: []const u8) void {
    const a = &m.accounts;
    if (eql(u8, key, "administrator")) {
        if (a.admin_name.len == 0) a.admin_name = def(m.picks.get("username"), "you");
        a.admin_password = "";
        a.admin_confirm = "";
        a.admin_field = 0;
        a.admin_err = "";
    } else if (eql(u8, key, "root-account")) {
        if (a.root_mode.len == 0) a.root_mode = root_locked;
        a.root_stage = 0;
        a.root_password = "";
        a.root_confirm = "";
        a.root_err = "";
    } else if (eql(u8, key, "other-people")) {
        a.people_adding = false;
        if (a.people.len == 0) {
            a.people_cursor = 1;
        } else {
            a.people_cursor = ui.clamp(a.people_cursor, 0, len(a.people) + 1);
        }
        m.resetPersonForm();
    }
}

/// v, or fallback when v is blank.
pub fn def(v: []const u8, fallback: []const u8) []const u8 {
    if (trim(v).len == 0) return fallback;
    return v;
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n\x0b\x0c");
}

fn len(people: []const Account) i64 {
    return @intCast(people.len);
}

pub fn resetPersonForm(m: *Model) void {
    const a = &m.accounts;
    a.person_field = 0;
    a.person_name = "";
    a.person_role = role_standard;
    a.person_pass = "";
    a.person_confirm = "";
    a.person_err = "";
}

/// Whether keys are going into a text field.
pub fn accountsTyping(m: *const Model) bool {
    const key = m.cur().key;
    if (eql(u8, key, "administrator")) return true;
    if (eql(u8, key, "root-account")) return m.accounts.root_stage > 0;
    if (eql(u8, key, "other-people")) return m.accounts.people_adding;
    return false;
}

fn isAny(k: []const u8, names: []const []const u8) bool {
    for (names) |n| if (eql(u8, k, n)) return true;
    return false;
}

/// A permanent hash of pw, or null with the message to show.
fn hash(pw: []const u8, err: *[]const u8) ?[]const u8 {
    const h = password.hashPassword(pw) catch |e| {
        err.* = app.print("could not hash the password: {s}", .{@errorName(e)});
        return null;
    };
    return app.keep(&h);
}

pub fn adminAccountKey(m: *Model, k: []const u8) void {
    const a = &m.accounts;
    if (eql(u8, k, "esc")) {
        m.back();
        return;
    }
    if (isAny(k, &.{ "tab", "down" })) {
        a.admin_field = ui.clamp(a.admin_field + 1, 0, 3);
        a.admin_err = "";
        return;
    }
    if (isAny(k, &.{ "shift+tab", "up" })) {
        a.admin_field = ui.clamp(a.admin_field - 1, 0, 3);
        a.admin_err = "";
        return;
    }
    if (eql(u8, k, "enter")) {
        switch (a.admin_field) {
            0 => {
                if (m.validateUniqueAccountName(a.admin_name, false)) |err| {
                    a.admin_err = err;
                    return;
                }
                a.admin_field = 1;
            },
            1 => {
                a.admin_full_name = trim(a.admin_full_name);
                if (validateAccountFullName(a.admin_full_name)) |err| {
                    a.admin_err = err;
                    return;
                }
                a.admin_field = 2;
            },
            2 => {
                if (a.admin_password.len == 0) {
                    if (m.pw_hash.len == 0) {
                        a.admin_err = i18n.t("password cannot be empty");
                        return;
                    }
                    m.commitAdministrator();
                    return;
                }
                a.admin_field = 3;
            },
            else => {
                if (!m.administratorValid()) return;
                if (a.admin_password.len == 0) {
                    a.admin_field = 2;
                    a.admin_err = i18n.t("password cannot be empty");
                    return;
                }
                if (!eql(u8, a.admin_confirm, a.admin_password)) {
                    a.admin_password = "";
                    a.admin_confirm = "";
                    a.admin_field = 2;
                    a.admin_err = i18n.t("did not match, try again");
                    return;
                }
                m.pw_hash = hash(a.admin_password, &a.admin_err) orelse {
                    a.admin_password = "";
                    a.admin_confirm = "";
                    a.admin_field = 2;
                    return;
                };
                m.commitAdministrator();
            },
        }
        a.admin_err = "";
        return;
    }
    a.admin_err = "";
    switch (a.admin_field) {
        0 => m.editInput(k, &a.admin_name),
        1 => m.editInput(k, &a.admin_full_name),
        2 => m.editInput(k, &a.admin_password),
        else => m.editInput(k, &a.admin_confirm),
    }
}

pub fn administratorValid(m: *Model) bool {
    const a = &m.accounts;
    a.admin_full_name = trim(a.admin_full_name);
    if (m.validateUniqueAccountName(a.admin_name, false)) |err| {
        a.admin_field = 0;
        a.admin_err = err;
        return false;
    }
    if (validateAccountFullName(a.admin_full_name)) |err| {
        a.admin_field = 1;
        a.admin_err = err;
        return false;
    }
    return true;
}

pub fn commitAdministrator(m: *Model) void {
    if (!m.administratorValid()) return;
    const a = &m.accounts;
    m.picks.put("username", a.admin_name);
    m.picks.put("password", "set");
    a.admin_password = "";
    a.admin_confirm = "";
    a.admin_err = "";
    m.advance();
}

pub fn rootAccountKey(m: *Model, k: []const u8) void {
    const a = &m.accounts;
    if (a.root_stage == 0) {
        if (eql(u8, k, "esc")) {
            m.back();
        } else if (isAny(k, &.{ "left", "right", "up", "down", "h", "j", "k", "l", "tab" })) {
            a.root_mode = if (eql(u8, a.root_mode, root_locked)) root_password else root_locked;
        } else if (eql(u8, k, "1")) {
            a.root_mode = root_locked;
        } else if (eql(u8, k, "2")) {
            a.root_mode = root_password;
        } else if (eql(u8, k, "enter")) {
            if (eql(u8, a.root_mode, root_locked)) {
                a.root_hash = "";
                m.advance();
            } else {
                a.root_stage = 1;
            }
        }
        return;
    }

    if (eql(u8, k, "esc")) {
        a.root_stage = 0;
        a.root_password = "";
        a.root_confirm = "";
        a.root_err = "";
    } else if (eql(u8, k, "enter")) {
        if (a.root_stage == 1) {
            if (a.root_password.len == 0) {
                if (a.root_hash.len > 0) {
                    m.advance();
                    return;
                }
                a.root_err = i18n.t("password cannot be empty");
                return;
            }
            a.root_stage = 2;
            a.root_err = "";
            return;
        }
        if (!eql(u8, a.root_confirm, a.root_password)) {
            a.root_password = "";
            a.root_confirm = "";
            a.root_stage = 1;
            a.root_err = i18n.t("did not match, try again");
            return;
        }
        a.root_hash = hash(a.root_password, &a.root_err) orelse {
            a.root_password = "";
            a.root_confirm = "";
            a.root_stage = 1;
            return;
        };
        a.root_password = "";
        a.root_confirm = "";
        a.root_err = "";
        a.root_stage = 0;
        m.advance();
    } else {
        a.root_err = "";
        if (a.root_stage == 1) {
            m.editInput(k, &a.root_password);
        } else {
            m.editInput(k, &a.root_confirm);
        }
    }
}

pub fn otherPeopleKey(m: *Model, k: []const u8) void {
    const a = &m.accounts;
    if (!a.people_adding) {
        const max = len(a.people) + 1;
        if (eql(u8, k, "esc")) {
            m.back();
        } else if (isAny(k, &.{ "up", "k" })) {
            a.people_cursor = ui.clamp(a.people_cursor - 1, 0, max);
        } else if (isAny(k, &.{ "down", "j", "tab" })) {
            a.people_cursor = ui.clamp(a.people_cursor + 1, 0, max);
        } else if (eql(u8, k, "a")) {
            a.people_adding = true;
            m.resetPersonForm();
        } else if (isAny(k, &.{ "d", "delete" })) {
            if (a.people_cursor < len(a.people)) {
                const at: usize = @intCast(a.people_cursor);
                a.people = std.mem.concat(app.arena, Account, &.{ a.people[0..at], a.people[at + 1 ..] }) catch app.oom();
                a.people_cursor = ui.clamp(a.people_cursor, 0, len(a.people) + 1);
            }
        } else if (eql(u8, k, "enter")) {
            if (a.people_cursor < len(a.people)) return;
            if (a.people_cursor == len(a.people)) {
                a.people_adding = true;
                m.resetPersonForm();
            } else {
                m.advance();
            }
        }
        return;
    }

    if (eql(u8, k, "esc")) {
        a.people_adding = false;
        m.resetPersonForm();
        return;
    }
    if (isAny(k, &.{ "tab", "down" })) {
        a.person_field = ui.clamp(a.person_field + 1, 0, 3);
        a.person_err = "";
        return;
    }
    if (isAny(k, &.{ "shift+tab", "up" })) {
        a.person_field = ui.clamp(a.person_field - 1, 0, 3);
        a.person_err = "";
        return;
    }
    if (isAny(k, &.{ "left", "right", "h", "l" })) {
        // As in the Go version, h and l never reach the text fields.
        if (a.person_field == 1) {
            a.person_role = if (eql(u8, a.person_role, role_admin)) role_standard else role_admin;
        }
        return;
    }
    if (eql(u8, k, "enter")) {
        switch (a.person_field) {
            0 => {
                if (m.validateUniqueAccountName(a.person_name, true)) |err| {
                    a.person_err = err;
                    return;
                }
                a.person_field = 1;
            },
            1 => a.person_field = 2,
            2 => {
                if (a.person_pass.len == 0) {
                    a.person_err = i18n.t("password cannot be empty");
                    return;
                }
                a.person_field = 3;
            },
            else => {
                if (m.validateUniqueAccountName(a.person_name, true)) |err| {
                    a.person_field = 0;
                    a.person_err = err;
                    return;
                }
                if (!eql(u8, a.person_role, role_admin) and !eql(u8, a.person_role, role_standard)) {
                    a.person_field = 1;
                    a.person_err = i18n.t("choose Administrator or Standard");
                    return;
                }
                if (a.person_pass.len == 0) {
                    a.person_field = 2;
                    a.person_err = i18n.t("password cannot be empty");
                    return;
                }
                if (!eql(u8, a.person_confirm, a.person_pass)) {
                    a.person_pass = "";
                    a.person_confirm = "";
                    a.person_field = 2;
                    a.person_err = i18n.t("did not match, try again");
                    return;
                }
                const h = hash(a.person_pass, &a.person_err) orelse {
                    a.person_pass = "";
                    a.person_confirm = "";
                    a.person_field = 2;
                    return;
                };
                const person: Account = .{
                    .name = a.person_name,
                    .role = a.person_role,
                    .permissions = &.{"devices"},
                    .password_hash = h,
                    .limit_bytes = a.default_home_limit,
                };
                a.people = std.mem.concat(app.arena, Account, &.{ a.people, &.{person} }) catch app.oom();
                a.people_adding = false;
                a.people_cursor = len(a.people);
                m.resetPersonForm();
            },
        }
        a.person_err = "";
        return;
    }

    a.person_err = "";
    switch (a.person_field) {
        0 => m.editInput(k, &a.person_name),
        2 => m.editInput(k, &a.person_pass),
        3 => m.editInput(k, &a.person_confirm),
        else => {},
    }
}

// ───────────────────────── views ─────────────────────────

fn accountField(label: []const u8, value: []const u8, placeholder: []const u8, secret: bool, selected: bool) []const u8 {
    const marker = if (selected) "▸ " else "  ";
    const entry = if (selected)
        views.inputBox(value, placeholder, secret)
    else if (value.len == 0 and placeholder.len > 0)
        ui.fg(ui.c_dim, placeholder)
    else
        ui.fg(ui.c_text, if (secret) ui.rep("•", @intCast(value.len)) else value);
    return ui.cat(&.{ ui.fg(ui.c_sub, ui.cat(&.{ marker, label, "  " })), entry });
}

fn strengthLine(pw: []const u8) []const u8 {
    return ui.cat(&.{ ui.fg(ui.c_sub, i18n.t("strength: ")), views.strength(pw) });
}

fn warning(msg: []const u8) []const u8 {
    return ui.fg(ui.c_red, ui.cat(&.{ "⚠ ", msg }));
}

pub fn administratorBody(m: *const Model, inner: i64) []const u8 {
    const a = m.accounts;
    var hint: []const u8 = "";
    if (m.pw_hash.len > 0 and a.admin_password.len == 0) hint = i18n.t("leave blank to keep the current password");
    var lines: ui.Lines = .{};
    lines.add(&.{
        ui.render(ui.sty().foreground(ui.c_sub).width(@intCast(inner)), i18n.t("This person can install apps and manage other accounts, like archinstall's sudo user.")),
        "",
        accountField(i18n.t("Username"), a.admin_name, "you", false, a.admin_field == 0),
        accountField(i18n.t("Full name (optional)"), a.admin_full_name, i18n.t("Your name"), false, a.admin_field == 1),
        accountField(i18n.t("Password"), a.admin_password, hint, true, a.admin_field == 2),
        accountField(i18n.t("Confirm password"), a.admin_confirm, "", true, a.admin_field == 3),
    });
    if (a.admin_password.len > 0) lines.add(&.{strengthLine(a.admin_password)});
    if (a.admin_err.len > 0) lines.add(&.{warning(a.admin_err)});
    lines.add(&.{ui.fg(ui.c_dim, i18n.t("tab or ↑/↓ moves · enter continues · esc back"))});
    return lines.join();
}

fn rootChoice(m: *const Model, mode: []const u8, title: []const u8, hint: []const u8) []const u8 {
    const on = eql(u8, m.accounts.root_mode, mode);
    const marker = if (on) "▸ " else "  ";
    const styled = if (on) ui.bold(ui.c_brand, title) else ui.fg(ui.c_text, title);
    return ui.cat(&.{ marker, styled, "\n", ui.fg(ui.c_sub, ui.cat(&.{ "    ", hint })) });
}

pub fn rootAccountBody(m: *const Model, _: i64) []const u8 {
    const a = m.accounts;
    if (a.root_stage > 0) {
        var label = i18n.t("Root password");
        var value = a.root_password;
        var placeholder: []const u8 = "";
        if (a.root_hash.len > 0 and value.len == 0) placeholder = i18n.t("leave blank to keep the current password");
        if (a.root_stage == 2) {
            label = i18n.t("Confirm root password");
            value = a.root_confirm;
            placeholder = "";
        }
        var body: ui.Buf = .{};
        body.add(&.{accountField(label, value, placeholder, true, true)});
        if (a.root_stage == 1 and a.root_password.len > 0) body.add(&.{ "\n", strengthLine(a.root_password) });
        if (a.root_err.len > 0) body.add(&.{ "\n", warning(a.root_err) });
        body.add(&.{ "\n", ui.fg(ui.c_dim, i18n.t("enter to continue · esc cancel")) });
        return body.str();
    }
    return ui.joinSep(&.{
        rootChoice(m, root_locked, i18n.t("Lock root — recommended"), i18n.t("Administrators use sudo for system changes.")),
        "",
        rootChoice(m, root_password, i18n.t("Set a separate root password"), i18n.t("Use a password different from the administrator's.")),
        "",
        ui.fg(ui.c_dim, i18n.t("↑/↓ or 1/2 chooses · enter continues · esc back")),
    }, "\n");
}

pub fn roleLabel(role: []const u8) []const u8 {
    if (eql(u8, role, role_admin)) return i18n.t("Administrator");
    return i18n.t("Standard");
}

pub fn otherPeopleBody(m: *const Model, _: i64) []const u8 {
    const a = m.accounts;
    var lines: ui.Lines = .{};
    if (a.people_adding) {
        var role = roleLabel(a.person_role);
        if (a.person_field == 1) role = ui.cat(&.{ "‹ ", ui.bold(ui.c_brand, role), " ›" });
        const marker = if (a.person_field == 1) "▸ " else "  ";
        lines.add(&.{
            accountField(i18n.t("Username"), a.person_name, i18n.t("account name"), false, a.person_field == 0),
            ui.cat(&.{ ui.fg(ui.c_sub, ui.cat(&.{ marker, i18n.t("Role"), "  " })), role }),
            accountField(i18n.t("Password"), a.person_pass, "", true, a.person_field == 2),
            accountField(i18n.t("Confirm password"), a.person_confirm, "", true, a.person_field == 3),
        });
        if (a.person_pass.len > 0) lines.add(&.{strengthLine(a.person_pass)});
        if (a.person_err.len > 0) lines.add(&.{warning(a.person_err)});
        lines.add(&.{ui.fg(ui.c_dim, i18n.t("tab or ↑/↓ moves · ←/→ changes role · esc cancels"))});
        return lines.join();
    }

    if (a.people.len == 0) lines.add(&.{ ui.fg(ui.c_sub, i18n.t("No other people added.")), "" });
    for (a.people, 0..) |p, i| {
        const marker = if (a.people_cursor == @as(i64, @intCast(i))) "▸ " else "  ";
        lines.add(&.{ui.cat(&.{ marker, ui.fg(ui.c_text, p.name), ui.fg(ui.c_sub, ui.cat(&.{ "  ", roleLabel(p.role) })) })});
    }
    const add_marker = if (a.people_cursor == len(a.people)) "▸ " else "  ";
    const done_marker = if (a.people_cursor == len(a.people) + 1) "▸ " else "  ";
    lines.add(&.{
        ui.cat(&.{ add_marker, ui.fg(ui.c_brand, i18n.t("Add another person")) }),
        ui.cat(&.{ done_marker, ui.fg(ui.c_text, i18n.t("Continue without adding more")) }),
        "",
        ui.fg(ui.c_dim, i18n.t("enter selects · a adds · d removes · esc back")),
    });
    return lines.join();
}

// ───────────────────────── backend handoff ─────────────────────────

fn isCryptChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '.' or c == '/';
}

fn allCrypt(s: []const u8) bool {
    for (s) |c| if (!isCryptChar(c)) return false;
    return true;
}

/// A SHA-512 crypt hash: $6$[rounds=N$]salt(1-16)$hash(86).
pub fn accountHashValid(h: []const u8) bool {
    if (!std.mem.startsWith(u8, h, "$6$")) return false;
    var rest = h[3..];
    if (std.mem.startsWith(u8, rest, "rounds=")) {
        const end = std.mem.indexOfScalar(u8, rest, '$') orelse return false;
        const digits = rest["rounds=".len..end];
        if (digits.len == 0) return false;
        for (digits) |c| if (!std.ascii.isDigit(c)) return false;
        rest = rest[end + 1 ..];
    }
    const end = std.mem.indexOfScalar(u8, rest, '$') orelse return false;
    const salt = rest[0..end];
    const digest = rest[end + 1 ..];
    return salt.len >= 1 and salt.len <= 16 and allCrypt(salt) and digest.len == 86 and allCrypt(digest);
}

/// env, plus err when the plan could not be completed.
pub const Env = struct { env: []const []const u8 = &.{}, err: ?[]const u8 = null };

fn fail(comptime format: []const u8, args: anytype) Env {
    return .{ .err = app.print(format, args) };
}

pub fn accountsEnv(m: *const Model) Env {
    const username = m.picks.get("username");
    if (validateAccountName(username, &.{})) |err| return fail("administrator account: {s}", .{err});
    if (!accountHashValid(m.pw_hash)) return .{ .err = i18n.t("administrator password is not set") };
    const full_name = trim(m.accounts.admin_full_name);
    if (validateAccountFullName(full_name)) |err| return fail("administrator account: {s}", .{err});

    var env: std.ArrayList([]const u8) = .empty;
    if (full_name.len > 0) app.append([]const u8, &env, app.join(&.{ "VOID_FULLNAME=", full_name }));
    const mode = if (m.accounts.root_mode.len == 0) root_locked else m.accounts.root_mode;
    if (eql(u8, mode, root_locked)) {
        app.append([]const u8, &env, "VOID_ROOT_MODE=" ++ root_locked);
    } else if (eql(u8, mode, root_password)) {
        if (!accountHashValid(m.accounts.root_hash)) return .{ .err = i18n.t("root password is not set") };
        app.append([]const u8, &env, "VOID_ROOT_MODE=" ++ root_password);
        app.append([]const u8, &env, app.join(&.{ "VOID_ROOT_PASSWORD_HASH=", m.accounts.root_hash }));
    } else {
        return fail("invalid root account mode \"{s}\"", .{mode});
    }
    if (m.accounts.default_home_limit > 0) {
        app.append([]const u8, &env, app.print("VOID_HOME_LIMIT_BYTES={d}", .{m.accounts.default_home_limit}));
    }
    if (m.accounts.people.len == 0) {
        std.Io.Dir.cwd().deleteFile(app.io, extraUsersPath()) catch {};
        return .{ .env = env.items };
    }

    const data = switch (extraUsersTSV(username, m.accounts.people)) {
        .ok => |d| d,
        .err => |e| return .{ .err = e },
    };
    const path = writeExtraUsersTSV(data) catch |e| return fail("writing other accounts: {s}", .{@errorName(e)});
    app.append([]const u8, &env, app.join(&.{ "VOID_EXTRA_USERS_FILE=", path }));
    return .{ .env = env.items };
}

pub fn accountReviewName(username: []const u8, full_name: []const u8) []const u8 {
    if (trim(full_name).len == 0) return username;
    return ui.fmt("{s} ({s})", .{ username, full_name });
}

pub fn rootReviewLabel(mode: []const u8) []const u8 {
    if (eql(u8, mode, root_password)) return i18n.t("separate password");
    return i18n.t("locked (recommended)");
}

pub const Tsv = union(enum) { ok: []const u8, err: []const u8 };

fn tsvFail(comptime format: []const u8, args: anytype) Tsv {
    return .{ .err = app.print(format, args) };
}

/// One line per extra account:
/// name, full name, role, permissions, password hash, home limit.
pub fn extraUsersTSV(administrator: []const u8, people: []const Account) Tsv {
    var out: std.ArrayList(u8) = .empty;
    for (people, 0..) |p, i| {
        if (validateAccountName(p.name, &.{})) |err| return tsvFail("account \"{s}\": {s}", .{ p.name, err });
        var repeated = eql(u8, p.name, administrator);
        for (people[0..i]) |earlier| repeated = repeated or eql(u8, p.name, earlier.name);
        if (repeated) return tsvFail("account \"{s}\": {s}", .{ p.name, i18n.t("that account name is already in use") });
        if (validateAccountFullName(p.full_name)) |err| return tsvFail("account \"{s}\": {s}", .{ p.name, err });
        if (!eql(u8, p.role, role_admin) and !eql(u8, p.role, role_standard)) {
            return tsvFail("account \"{s}\" has invalid role \"{s}\"", .{ p.name, p.role });
        }
        if (!accountHashValid(p.password_hash)) return tsvFail("account \"{s}\" has no password", .{p.name});
        const permissions: []const []const u8 = if (p.permissions.len == 0) &.{"devices"} else p.permissions;
        for (permissions, 0..) |perm, j| {
            if (eql(u8, perm, "admin")) {
                if (!eql(u8, p.role, role_admin)) {
                    return tsvFail("standard account \"{s}\" cannot request admin permission", .{p.name});
                }
            } else if (!isAny(perm, &.{ "devices", "audio", "virtualization", "containers" })) {
                return tsvFail("account \"{s}\" has unknown permission \"{s}\"", .{ p.name, perm });
            }
            if (isAny(perm, permissions[0..j])) return tsvFail("account \"{s}\" repeats permission \"{s}\"", .{ p.name, perm });
        }
        if (p.limit_bytes > max_home_limit_bytes) return tsvFail("account \"{s}\" home limit is too large", .{p.name});
        const joined = std.mem.join(app.arena, ",", permissions) catch app.oom();
        const line = app.print("{s}\t{s}\t{s}\t{s}\t{s}\t{d}\n", .{ p.name, p.full_name, p.role, joined, p.password_hash, p.limit_bytes });
        out.appendSlice(app.arena, line) catch app.oom();
    }
    return .{ .ok = out.items };
}

fn extraUsersPath() []const u8 {
    return app.join(&.{ app.paths.runtime_dir, "/extra-users.tsv" });
}

/// Writes the plan privately (0700 directory, 0600 file) and atomically.
fn writeExtraUsersTSV(data: []const u8) ![]const u8 {
    const io = app.io;
    const cwd = std.Io.Dir.cwd();
    const dir = app.paths.runtime_dir;
    if (cwd.statFile(io, dir, .{ .follow_symlinks = false })) |st| {
        if (st.kind != .directory) return error.RuntimePathIsNotADirectory;
    } else |err| switch (err) {
        error.FileNotFound => try cwd.createDirPath(io, dir),
        else => return err,
    }
    try cwd.setFilePermissions(io, dir, .fromMode(0o700), .{});

    var random: [8]u8 = undefined;
    io.random(&random);
    const tmp = app.print("{s}/.extra-users-{x}", .{ dir, std.mem.readInt(u64, &random, .little) });
    const file = try cwd.createFile(io, tmp, .{ .exclusive = true, .permissions = .fromMode(0o600) });
    errdefer cwd.deleteFile(io, tmp) catch {};
    {
        defer file.close(io);
        try file.setPermissions(io, .fromMode(0o600));
        try file.writeStreamingAll(io, data);
    }
    const path = extraUsersPath();
    try cwd.rename(tmp, cwd, path, io);
    return path;
}
