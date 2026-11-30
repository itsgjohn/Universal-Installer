// views.zig: sizing and the screens (the disk layout and network bodies are in
// part_view.zig, account and custom-partition bodies beside their logic).
//
// A live-ISO user cannot resize their terminal: on the console the grid is
// framebuffer pixels over the console font, on the kiosk path output pixels over
// foot's cell. So every screen is built to a budget and then clamped to it.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const i18n = @import("i18n.zig");
const banner = @import("banner.zig");
const accounts = @import("accounts.zig");
const install = @import("install.zig");
const model = @import("model.zig");
const hardware = @import("hardware.zig");
const net = @import("net.zig");
const custom = @import("custom.zig");
const fonts = @import("fonts.zig");
const layout = @import("layout.zig");
const part_view = @import("part_view.zig");
const Model = model.Model;

const eql = std.mem.eql;
const def = accounts.def;
const product = ui.product_name;
const tagline = "for the sake of power & beauty";

fn u(n: i64) usize {
    return if (n < 0) 0 else @intCast(n);
}

fn uint(n: i64) u64 {
    return @intCast(@max(n, 0));
}

// ───────────────────────── sizing ─────────────────────────

/// How much chrome the grid can afford. view() renders at the richest level that
/// fits and degrades only as far as it must.
pub const FitLevel = struct {
    no_tagline: bool = false,
    small_header: bool = false, // one-line wordmark instead of the block banner
    tight_card: bool = false, // no vertical card padding, spacer rows or hints
    no_rail: bool = false, // drop the step rail and give the width to the card
    rail_rows: i64 = 0, // 0 lists every step, else a window around the current
    review_drop: i64 = 0, // Review lines left out, farthest from the cursor first
};

/// Richest first, height only. The rail costs columns, not rows, so it is not in
/// this chain (see railFits).
const fit_levels = [_]FitLevel{
    .{},
    .{ .no_tagline = true },
    .{ .no_tagline = true, .small_header = true },
    .{ .no_tagline = true, .small_header = true, .tight_card = true },
};

const rail_w = 22; // inner 18 + padding 2 + border 2

/// The rail, its gutter, and a card wide enough for the widest review row
/// (48 cells) with its own chrome.
pub fn railFits(m: *const Model) bool {
    return m.w >= rail_w + 2 + 48 + 6;
}

/// The card's content width.
pub fn innerW(m: *const Model) i64 {
    var chrome: i64 = 6; // card border (2) + horizontal padding (4)
    if (!m.fit.no_rail) chrome += rail_w + 2;
    return ui.clamp(m.w - chrome, 24, 72);
}

/// Sizes a picker to the rows left for it.
pub fn listRows(m: *const Model) i64 {
    var chrome: i64 = 14; // header 6 + footer 2 + card 4 + title 2
    if (m.fit.small_header) {
        chrome -= 4;
    } else if (m.fit.no_tagline) {
        chrome -= 1;
    }
    if (m.fit.tight_card) chrome -= 2;
    return ui.clamp(m.h - chrome, 3, 16);
}

pub const Box = struct { w: i64, h: i64 };

/// A rendered block's widest line and line count.
pub fn frameBox(s: []const u8) Box {
    const ls = ui.splitLines(ui.trimRightNewlines(s));
    var w: i64 = 0;
    for (ls) |l| w = @max(w, ui.dw(l));
    return .{ .w = w, .h = @intCast(ls.len) };
}

/// Forces a block inside w×h (h 0 = any). Lines are truncated ANSI-aware, rows
/// past the budget are dropped: from the top when keep_bottom, so a confirm
/// screen keeps its buttons.
pub fn fitBlock(s: []const u8, w: i64, h: i64, keep_bottom: bool) []const u8 {
    var ls = ui.splitLines(s);
    for (ls) |*l| if (ui.dw(l.*) > w) {
        l.* = ui.truncate(l.*, w, "");
    };
    if (h > 0 and ls.len > u(h)) {
        ls = if (keep_bottom) ls[ls.len - u(h) ..] else ls[0..u(h)];
    }
    return ui.joinSep(ls, "\n");
}

/// Pads every line to w and truncates those past it, so a card built from this
/// is exactly w wide.
pub fn boxLines(s: []const u8, w: i64) []const u8 {
    const ls = ui.splitLines(s);
    for (ls) |*l| {
        if (ui.dw(l.*) > w) l.* = ui.truncate(l.*, w, "");
        l.* = ui.padTo(l.*, w);
    }
    return ui.joinSep(ls, "\n");
}

// ───────────────────────── frames ─────────────────────────

/// The whole screen for the current state.
pub fn view(m: *const Model) []const u8 {
    if (m.w == 0) return "";
    if (m.w < model.min_term_w or m.h < model.min_term_h) {
        // Name the real levers: on a live console there is no window to resize.
        const msg = ui.joinVertical(.center, &.{
            ui.bold(ui.c_yell, i18n.t("This screen is too small for the installer")),
            "",
            ui.fg(ui.c_text, i18n.tf(product ++ " needs at least {d} × {d}; this console is {d} × {d}.", .{ model.min_term_w, model.min_term_h, uint(m.w), uint(m.h) })),
            "",
            ui.fg(ui.c_sub, i18n.t("On a terminal: make the window bigger.")),
            ui.fg(ui.c_sub, i18n.t("On the console: switch to a smaller font, e.g.")),
            ui.fg(ui.c_blue, "setfont ter-v16n"),
        });
        return fitBlock(ui.center(m.w, m.h, msg), m.w, m.h, false);
    }
    if (m.help) {
        const foot = ui.placeHorizontal(m.w, .center, ui.cat(&.{
            keyHint("?", i18n.t("close")), ui.fg(ui.c_dim, "    "), keyHint("esc", i18n.t("close")),
        }));
        return frameWithFooter(m, helpBody(m), ui.cat(&.{ "\n", foot }));
    }
    return fittedFrame(m);
}

fn build(m: *const Model) []const u8 {
    switch (m.state) {
        .intro => return ui.center(m.w, m.h, viewIntro(m)),
        .transition => {
            const a = frameLines(ui.center(m.w, m.h, viewIntro(m)), m.h);
            const b = frameLines(welcomeFrame(m), m.h);
            const off = u(ui.clamp(@intFromFloat(m.trans_pos * @as(f64, @floatFromInt(m.h))), 0, m.h));
            const all = std.mem.concat(ui.fa, []const u8, &.{ a, b }) catch app.oom();
            return ui.joinSep(all[off .. off + u(m.h)], "\n");
        },
        .welcome => return welcomeFrame(m),
        .install, .done, .failed => return frameWithFooter(m, viewCentered(m), ""),
        .none, .wizard => return frameWizard(m),
    }
}

/// Renders at the richest chrome level that fits: the tagline goes first, then
/// the block banner, then spacer rows and hints, then rail rows. This keeps an
/// 80-column boot console usable.
pub fn fittedFrame(real: *const Model) []const u8 {
    var m = real.*; // the chosen fit level is not part of the model's state
    const no_rail = !railFits(&m);
    var frame: []const u8 = "";
    for (fit_levels, 0..) |level, i| {
        m.fit = level;
        m.fit.no_rail = no_rail;
        frame = build(&m);
        const box = frameBox(frame);
        if ((box.w <= m.w and box.h <= m.h) or i == fit_levels.len - 1) break;
    }
    // The rail can outgrow a short grid on its own: scroll it around the current
    // step before clamping cuts the card's title off.
    const h = frameBox(frame).h;
    if (!no_rail and h > m.h) {
        m.fit.rail_rows = @max(activeTotal(&m) - (h - m.h), 3);
        frame = build(&m);
    }
    // Review can outgrow it too: leave out rows away from the cursor, which
    // clamping would cut whether the cursor is on them or not.
    const over = frameBox(frame).h - m.h;
    if (over > 0 and onReview(&m)) {
        m.fit.review_drop = over;
        frame = build(&m);
    }
    // Last resort: a frame larger than the terminal wraps and shears the layout.
    return fitBlock(frame, m.w, m.h, onConfirmScreen(&m));
}

fn frameLines(s: []const u8, h: i64) []const []const u8 {
    var ls: ui.Lines = .{};
    ls.add(ui.splitLines(s));
    while (ls.items().len < u(h)) ls.add(&.{""});
    return ls.items()[0..u(h)];
}

/// Whether the body ends in Yes/No buttons, which decides which end of an
/// over-tall card survives clamping.
pub fn onConfirmScreen(m: *const Model) bool {
    return m.idx < m.flow.len and m.flow[m.idx].kind == .confirm;
}

fn onReview(m: *const Model) bool {
    return m.state == .wizard and m.idx < m.flow.len and eql(u8, m.flow[m.idx].key, "review");
}

pub fn frameWizard(m: *const Model) []const u8 {
    return frameWithFooter(m, viewWizard(m), footer(m));
}

fn centeredHints(m: *const Model, hints: []const []const u8) []const u8 {
    return ui.placeHorizontal(m.w, .center, ui.joinSep(hints, ui.fg(ui.c_dim, "    ")));
}

pub fn frameWithFooter(m: *const Model, body_in: []const u8, footer_in: []const u8) []const u8 {
    var hdr = header(m);
    var foot = footer_in;
    if (foot.len == 0) {
        switch (m.state) {
            .install => {
                var msg = ui.fg(ui.c_dim, i18n.t("installing…  ·  ctrl+c to abort"));
                if (m.abort_armed and app.nowMs() - m.abort_at_ms <= model.abort_window_ms) {
                    msg = ui.bold(ui.c_red, i18n.t("press ctrl+c again to abort -- leaves a half-written disk"));
                }
                foot = ui.placeHorizontal(m.w, .center, msg);
            },
            .done => foot = centeredHints(m, &.{
                keyHint("↑↓", i18n.t("choose")),
                keyHint("enter", i18n.t("confirm")),
                keyHint("q", i18n.t("quit")),
            }),
            .failed => foot = centeredHints(m, &.{ keyHint("r", i18n.t("retry")), keyHint("q", i18n.t("quit")) }),
            else => {},
        }
    }
    // Width is clamped here. Height is not: fittedFrame measures the natural
    // height to pick a chrome level.
    hdr = fitBlock(hdr, m.w, 0, false);
    foot = fitBlock(foot, m.w, 0, false);
    const body = fitBlock(body_in, m.w, 0, false);
    const body_h = @max(m.h - ui.height(hdr) - ui.height(foot), 1);
    const mid = ui.center(m.w, body_h, body);
    return ui.joinVertical(.left, &.{ hdr, mid, foot });
}

/// The wordmark block; one line on a short grid.
pub fn header(m: *const Model) []const u8 {
    if (m.fit.small_header) {
        var b = banner.wordmark(false);
        if (m.state == .wizard) b = ui.cat(&.{ b, "  ", headerProgress(m) });
        return ui.placeHorizontal(m.w, .center, fitBlock(b, m.w, 1, false));
    }
    var b = ui.joinVertical(.center, banner.smallBanner(m.phase));
    if (!m.fit.no_tagline) b = ui.joinVertical(.center, &.{ b, ui.fg(ui.c_sub, i18n.t(tagline)) });
    if (m.state == .wizard) b = ui.joinVertical(.center, &.{ b, headerProgress(m) });
    return ui.cat(&.{ ui.placeHorizontal(m.w, .center, fitBlock(b, m.w, 0, false)), "\n" });
}

fn meter(filled: i64, width: i64) []const u8 {
    return ui.cat(&.{
        ui.fg(ui.c_brand, ui.rep(ui.g.full, filled)),
        ui.fg(ui.c_dim, ui.rep(ui.g.empty, width - filled)),
    });
}

pub fn headerProgress(m: *const Model) []const u8 {
    const total = activeTotal(m);
    const cur = activePos(m);
    const w = 28;
    const filled = ui.clamp(@divTrunc((cur + 1) * w, total), 0, w);
    return ui.cat(&.{ meter(filled, w), ui.fg(ui.c_dim, ui.fmt("  {d}/{d}", .{ uint(cur + 1), uint(total) })) });
}

pub fn welcomeFrame(m: *const Model) []const u8 {
    const logo = ui.joinVertical(.center, banner.faintBig(m.phase));
    const text = ui.cat(&.{
        ui.bold(ui.c_brand, i18n.t("Thank you for installing " ++ product)),
        "\n\n",
        ui.fg(ui.c_text, i18n.t("There is no try-before-you-install demo. You are running")),
        "\n",
        ui.fg(ui.c_text, i18n.t("the live " ++ product ++ " image now, and this installer turns it into")),
        "\n",
        ui.fg(ui.c_text, i18n.t("an installed system in a single pass. Nothing is written")),
        "\n",
        ui.fg(ui.c_text, i18n.t("until you confirm on the review screen (or in cfdisk).")),
    });
    const card = ui.render(ui.sty().border(ui.border()).borderFg(ui.c_blue).padding(1, 3), text);
    const block = ui.joinVertical(.center, &.{ logo, "", "", card });
    const foot = ui.placeHorizontal(m.w, .center, ui.cat(&.{
        keyHint("enter", i18n.t("continue")), ui.fg(ui.c_dim, "      "), keyHint("q", i18n.t("quit")),
    }));
    return ui.joinVertical(.left, &.{ ui.center(m.w, m.h - 2, block), ui.cat(&.{ "\n", foot }) });
}

pub fn viewIntro(m: *const Model) []const u8 {
    const logo = ui.joinVertical(.center, banner.bigBanner(m.intro_pos, m.phase));
    const tag = if (m.intro_pos > 0.45) ui.fg(ui.c_sub, i18n.t(tagline)) else "";
    const bw = 34;
    const fill = ui.clamp(@intFromFloat(m.intro_pos * bw), 0, bw);
    var status = ui.fg(ui.c_sub, ui.cat(&.{ i18n.t("preparing installer"), ui.rep(".", @mod(@divTrunc(m.frame, 4), 4)) }));
    if (m.intro_pos > 0.995) status = ui.fg(ui.c_green, i18n.t("ready"));
    return ui.joinVertical(.center, &.{ logo, "", tag, "", "", meter(fill, bw), "", status });
}

pub fn viewWizard(m: *const Model) []const u8 {
    const s = m.cur();
    const inner = innerW(m);

    var c: ui.Buf = .{};
    c.add(&.{ ui.bold(ui.c_brand, s.title), "\n\n" });
    if (s.kind == .confirm and eql(u8, s.key, "review")) {
        // A tight grid drops the hint.
        const hint = if (m.fit.tight_card)
            ""
        else
            ui.cat(&.{ "\n", ui.fg(ui.c_dim, i18n.t("↑↓ pick a row · enter edits it while No is selected")) });
        c.add(&.{ reviewBody(m, inner), "\n\n", confirmButtons(m), hint });
    } else switch (s.kind) {
        .partition => c.add(&.{part_view.partBody(m, inner)}),
        .custom_part => c.add(&.{custom.customBody(m, inner)}),
        .info => c.add(&.{infoBody(m, inner)}),
        .net => c.add(&.{part_view.netBody(m, inner)}),
        .administrator => c.add(&.{accounts.administratorBody(m, inner)}),
        .root_account => c.add(&.{accounts.rootAccountBody(m, inner)}),
        .fonts => c.add(&.{fonts.fontsBody(m, inner)}),
        .other_people => {
            for (s.desc) |d| c.add(&.{ ui.fg(ui.c_sub, ui.truncW(d, inner)), "\n" });
            c.add(&.{ "\n", accounts.otherPeopleBody(m, inner) });
        },
        .select, .input, .confirm => {
            var lines = s.desc;
            if (eql(u8, s.key, model.switch_key)) {
                lines = std.mem.concat(ui.fa, []const u8, &.{ &.{i18n.tf("Layouts: {s}", .{xkbNames(m)})}, s.desc }) catch app.oom();
            }
            for (lines) |d| c.add(&.{ ui.fg(ui.c_sub, ui.truncW(d, inner)), "\n" });
            if (eql(u8, s.key, "diskpick") and m.disk_hint.len > 0) {
                const style = ui.sty().foreground(ui.c_yell).width(u(inner));
                c.add(&.{ "\n", ui.render(style, ui.cat(&.{ "⚠ ", m.disk_hint })), "\n" });
            }
            c.add(&.{"\n"});
            if (s.kind == .select) {
                c.add(&.{m.pick.view(inner, m.phase)});
            } else if (s.kind == .input) {
                c.add(&.{ inputBox(m.input, s.placeholder, s.password), "\n" });
                if (m.input_err.len > 0) {
                    c.add(&.{ ui.fg(ui.c_red, ui.cat(&.{ "⚠ ", m.input_err })), "\n" });
                } else {
                    c.add(&.{ ui.fg(ui.c_dim, i18n.t("enter to accept")), "\n" });
                }
            } else if (eql(u8, s.key, "encryption") and m.enc_stage > 0) {
                const label = if (m.enc_stage == 2) i18n.t("Confirm passphrase:") else i18n.t("Set a LUKS passphrase:");
                c.add(&.{ ui.fg(ui.c_text, label), "\n", inputBox(m.input, "", true), "\n" });
                if (m.enc_err.len > 0) c.add(&.{ ui.fg(ui.c_red, ui.cat(&.{ "⚠ ", m.enc_err })), "\n" });
                c.add(&.{ui.fg(ui.c_dim, i18n.t("enter to continue · esc cancel"))});
            } else {
                c.add(&.{confirmButtons(m)});
            }
        },
    }

    // boxLines, not padLines: one long row must not widen the card past the grid.
    const lines = ui.splitLines(boxLines(c.str(), inner));
    const count: f64 = @floatFromInt(lines.len);
    const show = ui.clamp(@intFromFloat(m.enter_pos * count + 0.5), 0, @intCast(lines.len));
    for (lines[u(show)..]) |*l| l.* = ui.spaces(inner);
    const pad: usize = if (m.fit.tight_card) 0 else 1;
    const card = ui.render(ui.sty().border(ui.border()).borderFg(ui.c_blue).padding(pad, 2), ui.joinSep(lines, "\n"));
    if (m.fit.no_rail) return card;
    return ui.joinHorizontal(.top, &.{ rail(m), "  ", card });
}

/// The keyboard's XKB layouts as "de, us (dvorak)".
fn xkbNames(m: *const Model) []const u8 {
    const xs = m.xkbLayouts(ui.fa);
    const names = ui.fa.alloc([]const u8, xs.len) catch app.oom();
    for (xs, names) |x, *n| n.* = if (x.variant.len > 0) ui.fmt("{s} ({s})", .{ x.layout, x.variant }) else x.layout;
    return ui.joinSep(names, ", ");
}

pub fn labelStyled(sel: bool, s: []const u8, w: i64) []const u8 {
    const cut = ui.truncW(s, w);
    return ui.padTo(if (sel) ui.bold(ui.c_text, cut) else ui.fg(ui.c_sub, cut), w);
}

pub fn strength(s: []const u8) []const u8 {
    var classes = [_]bool{ false, false, false, false };
    for (s) |c| {
        const class: usize = if (std.ascii.isLower(c)) 0 else if (std.ascii.isUpper(c)) 1 else if (std.ascii.isDigit(c)) 2 else 3;
        classes[class] = true;
    }
    var n: usize = 0;
    for (classes) |b| n += @intFromBool(b);
    if (s.len >= 12 and n >= 3) return ui.fg(ui.c_green, i18n.t("strong"));
    if (s.len >= 8 and n >= 2) return ui.fg(ui.c_yell, i18n.t("ok"));
    return ui.fg(ui.c_red, i18n.t("weak"));
}

pub fn infoBody(m: *const Model, _: i64) []const u8 {
    const label = struct {
        fn f(k: []const u8, v: []const u8) []const u8 {
            return ui.cat(&.{ ui.fg(ui.c_sub, k), v });
        }
    }.f;
    var lines: ui.Lines = .{};
    if (!m.hw_ok) {
        lines.add(&.{
            ui.bold(ui.c_yell, i18n.t("⚠  Could not fully classify this hardware")),
            "",
            ui.fg(ui.c_text, i18n.t("That is fine. " ++ product ++ " runs on any x86_64 UEFI machine and")),
            ui.fg(ui.c_text, i18n.t("loads open kernel drivers (amdgpu, i915, nouveau) for")),
            ui.fg(ui.c_text, i18n.t("unknown GPUs. You can tune drivers after install.")),
            "",
            label(i18n.t("Firmware "), fwCell(m)),
            label("GPU      ", ui.fg(ui.c_text, def(m.hw_gpu, i18n.t("unclassified")))),
        });
    } else {
        const unknown = i18n.t("unknown");
        lines.add(&.{
            ui.bold(ui.c_brand, i18n.t("Detected hardware")),
            "",
            label("CPU      ", ui.fg(ui.c_text, def(m.hw_cpu, unknown))),
            label("GPU      ", ui.fg(ui.c_text, def(m.hw_gpu, unknown))),
            label(i18n.t("Memory   "), ui.fg(ui.c_text, def(m.hw_mem, unknown))),
            label(i18n.t("Firmware "), fwCell(m)),
            label(i18n.t("Disk     "), ui.fg(ui.c_text, def(m.hw_disk, m.disk_dev))),
        });
    }
    const gate = hwGateLines(m);
    if (gate.len > 0) {
        lines.add(&.{""});
        lines.add(gate);
    }
    const hint = if (biosBlocked(m))
        i18n.t("resolve the above in firmware, then reboot · esc to go back")
    else
        i18n.t("enter to continue, esc to go back");
    lines.add(&.{ "", ui.fg(ui.c_dim, hint) });
    return lines.join();
}

/// A BIOS boot shows as the hard stop it is.
pub fn fwCell(m: *const Model) []const u8 {
    return ui.fg(if (m.hw_bios) ui.c_red else ui.c_green, m.hw_fw);
}

pub fn biosBlocked(m: *const Model) bool {
    return m.hw_bios;
}

/// Firmware constraints: BIOS boot blocks the install, Secure Boot is a note.
pub fn hwGateLines(m: *const Model) []const []const u8 {
    var out: ui.Lines = .{};
    if (m.hw_bios) {
        out.add(&.{
            ui.bold(ui.c_red, i18n.t("⚠ Booted in BIOS / legacy mode -- " ++ product ++ " installs UEFI-only.")),
            ui.fg(ui.c_text, i18n.t("  Reboot, enter firmware setup, disable CSM / Legacy boot and")),
            ui.fg(ui.c_text, i18n.t("  enable UEFI boot mode, then start the installer again.")),
        });
    }
    if (m.hw_secure_boot) out.add(secureBootNote());
    return out.items();
}

/// The non-blocking heads-up while Secure Boot is on.
fn secureBootNote() []const []const u8 {
    var out: ui.Lines = .{};
    out.add(&.{
        ui.fg(ui.c_yell, i18n.t("Note: Secure Boot is enabled.")),
        ui.fg(ui.c_dim, i18n.t("  If the system does not boot, disable it in firmware setup.")),
    });
    return out.items();
}

pub fn helpBody(_: *const Model) []const u8 {
    const row = struct {
        fn f(k: []const u8, v: []const u8) []const u8 {
            return ui.cat(&.{ ui.fg(ui.c_sub, k), ui.fg(ui.c_text, v) });
        }
    }.f;
    return ui.joinSep(&.{
        ui.bold(ui.c_brand, i18n.t("Keys")),
        "",
        row(i18n.t("move       "), "↑↓ / j k"),
        row(i18n.t("filter     "), i18n.t("/  then type   (long lists)")),
        row(i18n.t("quick pick "), i18n.t("1-9   (numbered menus)")),
        row(i18n.t("adjust     "), i18n.t("←/→ · shift = ±big   (sliders)")),
        row(i18n.t("toggle     "), i18n.t("space / enter   (on/off rows)")),
        row(i18n.t("partitions "), i18n.t("←/→ size · space toggle · tab done")),
        ui.cat(&.{ row(i18n.t("confirm    "), "enter        "), row(i18n.t("back "), "esc") }),
        row(i18n.t("quit       "), "q  /  ctrl+c"),
        "",
        ui.fg(ui.c_dim, i18n.t("Only cfdisk writes before the final Review step.")),
    }, "\n");
}

/// Nerd-font icons per step (only when ui.nerd).
fn stepIcon(key: []const u8) []const u8 {
    const icons = [_][2][]const u8{
        .{ "keyboard", "\u{f11c}" },      .{ model.switch_key, "\u{f11c}" },
        .{ "locale", "\u{f0ac}" },        .{ "fonts", "\u{f031}" },
        .{ "timezone", "\u{f017}" },      .{ "network", "\u{f1eb}" },
        .{ "hardware", "\u{f2db}" },      .{ "diskpick", "\u{f0a0}" },
        .{ "disk", "\u{f0a0}" },          .{ "partitions", "\u{f1c0}" },
        .{ "custom", "\u{f1c0}" },        .{ "hostname", "\u{f109}" },
        .{ "administrator", "\u{f007}" }, .{ "root-account", "\u{f023}" },
        .{ "other-people", "\u{f0c0}" },  .{ "encryption", "\u{f132}" },
        .{ "review", "\u{f022}" },
    };
    for (icons) |kv| if (eql(u8, kv[0], key)) return kv[1];
    return "";
}

pub fn activeTotal(m: *const Model) i64 {
    var n: i64 = 0;
    for (0..m.flow.len) |i| {
        if (m.stepActive(i)) n += 1;
    }
    return n;
}

/// The current step's 0-based index among active steps.
pub fn activePos(m: *const Model) i64 {
    var n: i64 = 0;
    for (0..m.idx) |i| {
        if (m.stepActive(i)) n += 1;
    }
    return n;
}

pub fn rail(m: *const Model) []const u8 {
    const inner = 18;
    var steps: ui.Lines = .{};
    var cur: i64 = 0;
    var n: i64 = 0;
    for (m.flow, 0..) |s, i| {
        if (!m.stepActive(i)) continue;
        n += 1;
        if (i <= m.idx) cur = n - 1;
        const icon: []const u8 = if (ui.nerd) stepIcon(s.key) else "";
        const color = if (i < m.idx) ui.c_green else if (i == m.idx and (m.state == .wizard or m.state == .transition)) ui.c_brand else ui.c_dim;
        const fallback = if (i < m.idx)
            ui.cat(&.{ ui.g.check, " " })
        else if (eql(u8, &color, &ui.c_brand))
            ui.g.cur_step
        else
            ui.cat(&.{ ui.g.pend, " " });
        const mark = if (icon.len > 0) ui.fg(color, ui.cat(&.{ icon, " " })) else ui.fg(color, fallback);
        const name = if (s.label.len > 0) s.label else s.key;
        if (i < m.idx) {
            var l = ui.cat(&.{ mark, ui.fg(ui.c_text, name) });
            var v = m.picks.get(s.key);
            // The switch key's value is an XKB option name: not worth the room.
            if (v.len > 0 and !eql(u8, s.key, model.switch_key)) {
                if (s.kind == .confirm) {
                    v = if (eql(u8, v, "1")) i18n.t("yes") else if (eql(u8, v, "0")) i18n.t("no") else "";
                }
                l = ui.cat(&.{ l, " ", ui.fg(ui.c_dim, ui.truncW(v, 14 - @as(i64, @intCast(s.key.len)))) });
            }
            steps.add(&.{l});
        } else if (eql(u8, &color, &ui.c_brand)) {
            steps.add(&.{ui.cat(&.{ mark, ui.bold(ui.c_brand, name) })});
        } else {
            steps.add(&.{ui.cat(&.{ mark, ui.fg(ui.c_dim, name) })});
        }
    }
    var lines: ui.Lines = .{};
    lines.add(&.{ ui.fg(ui.c_sub, i18n.t("install steps")), "" });
    lines.add(windowRail(steps.items(), cur, m.fit.rail_rows));
    return ui.render(ui.sty().border(ui.border()).borderFg(ui.c_dim).padding(0, 1), ui.padLines(lines.join(), inner));
}

/// Keeps at most rows step lines around the current one; the first or last
/// visible row becomes a count of the steps cut off at that end.
pub fn windowRail(steps: []const []const u8, cur: i64, rows: i64) []const []const u8 {
    const n: i64 = @intCast(steps.len);
    if (rows <= 0 or n <= rows) return steps;
    const start = ui.clamp(cur - @divTrunc(rows, 2), 0, n - rows);
    const out = ui.fa.dupe([]const u8, steps[u(start)..u(start + rows)]) catch app.oom();
    if (start > 0) out[0] = ui.fg(ui.c_dim, i18n.tf("↑ {d} more", .{uint(start + 1)}));
    const end = start + rows;
    if (end < n) out[out.len - 1] = ui.fg(ui.c_dim, i18n.tf("↓ {d} more", .{uint(n - end + 1)}));
    return out;
}

pub fn inputBox(value: []const u8, placeholder: []const u8, secret: bool) []const u8 {
    const shown = if (secret) ui.rep("•", @intCast(value.len)) else value;
    const caret = ui.fg(ui.c_brand, ui.g.caret);
    const prompt = ui.fg(ui.c_brand, ui.g.prompt);
    if (value.len == 0 and placeholder.len > 0) return ui.cat(&.{ prompt, ui.fg(ui.c_dim, placeholder), caret });
    return ui.cat(&.{ prompt, ui.fg(ui.c_text, shown), caret });
}

pub fn confirmButtons(m: *const Model) []const u8 {
    const plain = ui.sty().padding(0, 3);
    const on = plain.background(ui.c_brand).foreground(ui.c_bg).bold(true);
    const off = plain.foreground(ui.c_sub);
    const yes = ui.render(if (m.yes) on else off, i18n.t("Yes"));
    const no = ui.render(if (m.yes) off else on, i18n.t("No"));
    const buttons = ui.joinHorizontal(.top, &.{ yes, "  ", no });
    if (m.fit.tight_card) return ui.cat(&.{ buttons, "\n", ui.fg(ui.c_dim, i18n.t("←/→ · enter")) });
    return ui.cat(&.{ buttons, "\n\n", ui.fg(ui.c_dim, i18n.t("←/→ or y/n · enter")) });
}

/// "us + de, fr": the main layout and the extras.
fn keyboardReview(m: *const Model) []const u8 {
    const main = def(m.picks.get("keyboard"), model.default_keymap);
    const extras = m.picks.extras("keyboard");
    if (extras.len == 0) return main;
    return ui.cat(&.{ main, " + ", ui.joinSep(extras, ", ") });
}

/// The name of the switch-key option opt.
fn switchKeyLabel(opt: []const u8) []const u8 {
    for (model.switchKeys(ui.fa)) |k| if (eql(u8, k.key, opt)) return k.label;
    return opt;
}

/// "de_DE.UTF-8 + en_GB.UTF-8 · others removed".
fn languagesReview(m: *const Model) []const u8 {
    const main = def(m.picks.get("locale"), model.default_locale);
    const extras = m.picks.extras("locale");
    const kept = if (extras.len == 0) main else ui.cat(&.{ main, " + ", ui.joinSep(extras, ", ") });
    return i18n.tf("{s} · others removed", .{kept});
}

/// The steps Review's rows edit, in the order the rows are shown.
const review_order = [_][]const u8{
    "keyboard",      model.switch_key, "locale",       "fonts",      "timezone",
    "network",       "hardware",       "diskpick",     "disk",       "hostname",
    "administrator", "root-account",   "other-people", "encryption", "partitions",
    "custom",
};

/// The rows Review's cursor can reach: those whose step is in the flow and
/// active.
pub fn reviewTargets(m: *const Model) []const []const u8 {
    var out: ui.Lines = .{};
    for (review_order) |key| {
        const i = model.flowIndex(m.flow, key) orelse continue;
        if (m.stepActive(i)) out.add(&.{key});
    }
    return out.items();
}

/// The step under Review's cursor.
pub fn reviewSelected(m: *const Model) ?[]const u8 {
    const keys = reviewTargets(m);
    for (keys) |key| if (eql(u8, key, m.review_sel)) return key;
    return if (keys.len > 0) keys[0] else null;
}

/// Review's lines, noting where the cursor is and which lines a short grid can
/// do without.
const ReviewLines = struct {
    lines: ui.Lines = .{},
    spare: std.ArrayList(usize) = .empty,
    selected: []const u8,
    cursor: ?usize = null,

    fn add(r: *ReviewLines, ls: []const []const u8) void {
        r.lines.add(ls);
    }

    /// An indented line that edits no step.
    fn info(r: *ReviewLines, text: []const u8) void {
        r.add(&.{ui.cat(&.{ "  ", text })});
    }

    /// The line that edits step, marked when the cursor is on it. A kept line
    /// stays on every grid.
    fn row(r: *ReviewLines, step: []const u8, text: []const u8, keep: bool) void {
        const at_cursor = r.cursor == null and eql(u8, step, r.selected);
        const i = r.lines.items().len;
        if (at_cursor) {
            r.cursor = i;
        } else if (!keep) {
            r.spare.append(ui.fa, i) catch app.oom();
        }
        const mark = if (at_cursor) ui.bold(ui.c_brand, ui.g.prompt) else "  ";
        r.add(&.{ui.cat(&.{ mark, text })});
    }

    /// The lines without the `drop` spare ones farthest from the cursor.
    fn without(r: *ReviewLines, drop: i64) []const []const u8 {
        const all = r.lines.items();
        if (drop <= 0) return all;
        const Far = struct {
            fn first(cur: usize, a: usize, b: usize) bool {
                const da = @max(a, cur) - @min(a, cur);
                const db = @max(b, cur) - @min(b, cur);
                return if (da == db) a < b else da > db;
            }
        };
        std.mem.sort(usize, r.spare.items, r.cursor orelse 0, Far.first);
        const gone = r.spare.items[0..@min(u(drop), r.spare.items.len)];
        var out: ui.Lines = .{};
        for (all, 0..) |l, i| {
            if (std.mem.indexOfScalar(usize, gone, i) == null) out.add(&.{l});
        }
        return out.items();
    }
};

pub fn reviewBody(m: *const Model, w: i64) []const u8 {
    const row = struct {
        fn f(k: []const u8, v: []const u8, width: i64) []const u8 {
            return ui.cat(&.{ ui.fg(ui.c_sub, ui.leftAlign(k, 11)), ui.fg(ui.c_text, ui.truncW(v, width - 14)) });
        }
    }.f;
    const field = struct {
        fn f(label: []const u8, value: []const u8) []const u8 {
            return ui.cat(&.{ ui.fg(ui.c_sub, label), value });
        }
    }.f;
    const note = struct {
        fn f(text: []const u8) []const u8 {
            return ui.fg(ui.c_yell, ui.cat(&.{ "             ", text }));
        }
    }.f;

    const strat = m.picks.get("disk");
    const along = eql(u8, strat, "alongside");
    const is_custom = eql(u8, strat, "custom");
    const create_esp = eql(u8, m.probe_verdict, "create-esp");
    const swap = if (m.swap_g == 0) i18n.t("none") else ui.fmt("{d}G", .{uint(m.swap_g)});
    var esp = ui.fmt("{d}G", .{uint(m.esp_g)});
    var boot_kind: []const u8 = "ESP";
    if (along) {
        boot_kind = "boot";
        const mode = layout.espMode(m);
        const kind = if (eql(u8, mode, "shared")) "XBOOTLDR" else if (eql(u8, mode, "dedicated")) i18n.t("dedicated ESP") else "boot";
        esp = ui.fmt("{d}G {s}", .{ model.alongside_boot_gib, kind });
    }
    // The destructive strategies are red and bold so the wipe is undeniable
    // before the user moves to Yes; alongside is green.
    const strat_cell = if (eql(u8, strat, "whole"))
        ui.bold(ui.c_red, i18n.t("ERASE whole disk"))
    else if (along and create_esp)
        ui.fg(ui.c_green, i18n.t("install into free space (new ESP)"))
    else if (along)
        ui.fg(ui.c_green, i18n.t("alongside (keep existing OS)"))
    else if (is_custom)
        ui.bold(ui.c_red, i18n.t("custom partitions (root is erased)"))
    else
        ui.bold(ui.c_red, i18n.t("unset (refused)"));
    const target = if (is_custom)
        i18n.tf("⚠ this writes to partitions on {s}", .{m.disk_dev})
    else
        i18n.tf("⚠ this writes the layout below to {s}", .{m.disk_dev});

    var lines: ReviewLines = .{ .selected = reviewSelected(m) orelse "" };
    lines.spare.append(ui.fa, 0) catch app.oom(); // the heading repeats the title
    lines.add(&.{
        ui.bold(ui.c_brand, i18n.t("Review, then confirm to install")),
        "",
        ui.fg(ui.c_red, target),
        "",
    });
    lines.row("keyboard", row(i18n.t("keyboard"), keyboardReview(m), w), false);
    const opt = m.xkbOptions();
    if (opt.len > 0) lines.row(model.switch_key, row(i18n.t("switch key"), switchKeyLabel(opt), w), false);
    lines.row("locale", row(i18n.t("languages"), languagesReview(m), w), false);
    lines.row("fonts", row(i18n.t("fonts"), fonts.fontsReview(m), w), false);
    lines.row("timezone", row(i18n.t("time zone"), m.picks.get("timezone"), w), false);
    const network = if (eql(u8, m.picks.get("network"), "offline"))
        i18n.t("offline image")
    else if (m.net_online)
        i18n.t("connected")
    else
        i18n.t("not connected");
    lines.row("network", row(i18n.t("network"), network, w), false);
    lines.row("hardware", row(i18n.t("firmware"), "UEFI", w), false);
    // The target and what happens to it stay on every grid.
    lines.row("diskpick", row(i18n.t("disk"), m.disk_dev, w), true);
    lines.row("disk", field(ui.leftAlign(i18n.t("strategy"), 11), strat_cell), true);
    lines.row("hostname", row(i18n.t("hostname"), m.picks.get("hostname"), w), false);
    lines.row("administrator", row(i18n.t("admin"), accounts.accountReviewName(m.picks.get("username"), m.accounts.admin_full_name), w), false);
    lines.row("root-account", row(i18n.t("root"), accounts.rootReviewLabel(m.accounts.root_mode), w), false);
    for (m.accounts.people) |p| {
        const who = ui.cat(&.{ accounts.accountReviewName(p.name, p.full_name), " · ", accounts.roleLabel(p.role) });
        lines.row("other-people", row(i18n.t("person"), who, w), false);
    }
    if (m.accounts.people.len == 0) lines.row("other-people", row(i18n.t("people"), i18n.t("none"), w), false);
    lines.row("encryption", row(i18n.t("encryption"), m.picks.get("encryption"), w), false);
    lines.add(&.{""});
    if (is_custom) {
        for (custom.customReviewLines(m, w - 2)) |l| lines.row("custom", l, false);
    } else {
        const layout_line = i18n.tf("{s} {s} · root {d}G · swap {s}", .{ boot_kind, esp, layout.availRoot(m) - m.swap_g, swap });
        lines.row("partitions", field(i18n.t("layout     "), ui.fg(ui.c_text, layout_line)), false);
    }
    lines.spare.append(ui.fa, lines.lines.items().len) catch app.oom();
    lines.info(field(i18n.t("subvols    "), ui.fg(ui.c_text, "deploy/<id> @var @home")));
    if (m.kept.len > 0 and !is_custom) {
        lines.info(field(i18n.t("kept       "), ui.fg(ui.c_yell, i18n.tf("{d} existing partition(s)", .{m.kept.len}))));
    }
    const boot = i18n.t("boot       ");
    if (along and create_esp) {
        lines.info(field(boot, ui.fg(ui.c_text, i18n.t("new 2 GiB EFI partition + root created in the free space; existing partitions are untouched"))));
    } else if (along) {
        const existing = if (eql(u8, m.esp_kind, "windows"))
            "Windows"
        else if (eql(u8, m.esp_kind, "void"))
            product
        else if (eql(u8, m.esp_kind, "linux"))
            "Linux"
        else
            i18n.t("existing OS");
        if (eql(u8, layout.espMode(m), "dedicated")) {
            const text = i18n.tf("dedicated " ++ product ++ " ESP; existing {s} ESP is untouched", .{existing});
            lines.info(field(boot, ui.fg(ui.c_text, text)));
        } else {
            const shared = i18n.tf("shared existing ESP ({s}, backed up first)", .{m.esp_kind});
            if (eql(u8, m.existing_boot, "none")) {
                lines.info(field(boot, ui.fg(ui.c_text, shared)));
                lines.add(&.{note(i18n.t("existing system stays available through the firmware menu only (no chainload entry found)"))});
            } else {
                const text = i18n.tf("{s} + {s} (existing) entry in the boot menu", .{ shared, existing });
                lines.info(field(boot, ui.fg(ui.c_text, text)));
            }
            if (m.esp_count > 1) {
                lines.add(&.{note(i18n.tf("{d} EFI partitions found; " ++ product ++ " shares the {s} ESP", .{ uint(m.esp_count), m.esp_kind }))});
            }
        }
    }
    if (m.reclaim.len > 0 and along) {
        const text = i18n.tf("{d} leftover partition(s) ({d}G) from a failed prior install", .{ m.reclaim.len, uint(m.reclaim_g) });
        lines.info(field(i18n.t("reclaim    "), ui.fg(ui.c_red, text)));
    }
    // A destructive step blocks the install behind the typed ERASE; the wording
    // says exactly what is destroyed.
    if (eql(u8, strat, "whole") and layout.diskPopulated(m)) {
        const names = ui.fa.alloc([]const u8, m.existing.len) catch app.oom();
        for (m.existing, names) |p, *name| name.* = p.dev;
        const list = ui.truncW(ui.joinSep(names, ", "), w - 30);
        lines.add(&.{ "", ui.bold(ui.c_red, i18n.tf("⚠ ERASING {d} existing partition(s): {s}", .{ m.existing.len, list })) });
        lines.add(eraseAckLines(m));
    } else if (along and m.reclaim.len > 0) {
        const text = i18n.tf("⚠ reclaiming {d} leftover partition(s) ({d}G) from a failed prior install", .{ m.reclaim.len, uint(m.reclaim_g) });
        lines.add(&.{ "", ui.bold(ui.c_red, text) });
        lines.add(eraseAckLines(m));
    } else if (is_custom and custom.customBlockReason(m).len == 0) {
        lines.add(&.{ "", ui.bold(ui.c_red, i18n.tf("⚠ ERASING root partition {s}", .{m.custom.root})) });
        if (m.custom.format_efi) {
            lines.add(&.{ui.bold(ui.c_red, i18n.tf("⚠ ERASING EFI partition {s} (other bootloaders on it are lost)", .{m.custom.efi}))});
        }
        lines.add(eraseAckLines(m));
    }
    // BitLocker: booting a locked Windows through our menu asks for its key.
    if (along and m.bitlocker) {
        lines.add(&.{
            "",
            ui.fg(ui.c_yell, i18n.t("⚠ BitLocker: booting Windows via the " ++ product ++ " menu demands the recovery key")),
            ui.fg(ui.c_dim, i18n.t("  until you suspend it in Windows (or boot Windows via the firmware menu).")),
        });
    }
    if (m.hw_secure_boot) {
        lines.add(&.{""});
        lines.add(secureBootNote());
    }
    const blocked = layout.reviewBlockReason(m);
    if (blocked.len > 0) lines.add(&.{ "", ui.bold(ui.c_red, ui.cat(&.{ "⚠ ", blocked })) });
    // On a short grid the spacer rows go first: losing the bottom would cost the
    // confirm buttons. Then go the rows away from the cursor.
    if (m.fit.tight_card) {
        var kept: ui.Lines = .{};
        for (lines.without(m.fit.review_drop)) |l| {
            if (std.mem.trim(u8, l, " \t\r\n").len > 0) kept.add(&.{l});
        }
        return kept.join();
    }
    return ui.joinSep(lines.without(m.fit.review_drop), "\n");
}

/// The typed-ERASE prompt: an input box at wipe_stage 1, otherwise a hint.
pub fn eraseAckLines(m: *const Model) []const []const u8 {
    var out: ui.Lines = .{};
    if (m.wipe_stage == 1) {
        out.add(&.{
            "",
            ui.fg(ui.c_yell, i18n.t("type ERASE then press enter to confirm  ·  esc cancels")),
            inputBox(m.erase_input, "ERASE", false),
        });
    } else {
        out.add(&.{ui.fg(ui.c_dim, i18n.t("switch to Yes and press enter; you will be asked to type ERASE"))});
    }
    return out.items();
}

/// Sample backend output for the snapshot preview; a real install streams the
/// backend's own.
pub fn stepLog(m: *const Model, i: usize) []const []const u8 {
    if (i >= install.stages.len) return &.{};
    return app.arena.dupe([]const u8, &.{
        app.print("[{s}] placeholder: VOID_DISK={s}", .{ install.stages[i], m.disk_dev }),
        app.print("[{s}] placeholder: nothing written", .{install.stages[i]}),
    }) catch app.oom();
}

pub fn viewCentered(m: *const Model) []const u8 {
    if (m.state == .done) return viewDone(m);
    if (m.state == .failed) return viewFailed(m);
    // Wide enough for real log lines; long lines truncate.
    const iw = ui.clamp(m.w - 12, 56, 100);
    const bw = ui.clamp(iw - 10, 30, 70);
    const log_rows = ui.clamp(m.h - 21, 3, 14);

    const fill = ui.clamp(@intFromFloat(m.progress * @as(f64, @floatFromInt(bw))), 0, bw);
    const percent = ui.rightAlign(ui.fmt("{d:.0}", .{m.progress * 100}), 3);
    const bar = ui.cat(&.{ meter(fill, bw), ui.fg(ui.c_sub, ui.cat(&.{ " ", percent, "%" })) });

    var b: ui.Buf = .{};
    b.add(&.{ ui.bold(ui.c_brand, i18n.t("Installing " ++ product)), "\n\n" });
    b.add(&.{ bar, "\n\n" });
    for (install.step_labels, 0..) |name_in, i| {
        const name = i18n.t(name_in);
        const n: i64 = @intCast(i);
        if (n < m.install_at) {
            b.add(&.{ ui.fg(ui.c_green, ui.cat(&.{ ui.g.check, " " })), ui.fg(ui.c_sub, name), "\n" });
        } else if (n == m.install_at) {
            const spin = ui.g.spin[u(m.frame) % ui.g.spin.len];
            b.add(&.{ ui.fg(ui.c_brand, spin), " ", ui.fg(ui.c_text, name), "\n" });
        } else {
            b.add(&.{ ui.fg(ui.c_dim, ui.cat(&.{ ui.g.pend, " ", name })), "\n" });
        }
    }
    b.add(&.{ ui.fg(ui.c_dim, ui.rep(ui.ruleCh(), iw)), "\n" });
    var tail: []const []const u8 = m.install_log.items;
    if (tail.len > u(log_rows)) tail = tail[tail.len - u(log_rows) ..];
    for (tail) |line| b.add(&.{ ui.fg(ui.c_dim, ui.truncW(line, iw)), "\n" });
    for (tail.len..u(log_rows)) |_| b.add(&.{"\n"}); // fixed height: no jitter
    return ui.render(ui.sty().border(ui.border()).borderFg(ui.c_brand).padding(1, 2), ui.padLines(ui.trimRightNewlines(b.str()), iw));
}

pub fn viewDone(m: *const Model) []const u8 {
    const username = m.picks.get("username");
    const user = if (username.len == 0) "you" else username;
    const text = ui.cat(&.{
        ui.bold(ui.c_green, ui.cat(&.{ ui.g.check, "  ", i18n.t(product ++ " installed") })),
        "\n\n",
        ui.fg(ui.c_text, ui.cat(&.{ def(m.picks.get("hostname"), model.default_hostname), " · ", username })),
        "\n",
        ui.fg(ui.c_sub, ui.cat(&.{ i18n.t("encryption: "), m.picks.get("encryption"), " · ", m.picks.get("timezone") })),
        "\n\n",
        ui.fg(ui.c_sub, i18n.t("what's next")),
        "\n",
        ui.fg(ui.c_dim, i18n.tf("log in as {s}  ·  your configs live in ~/.config", .{user})),
        "\n",
        ui.fg(ui.c_dim, i18n.t("roll back to an older deployment from the GRUB menu")),
    });
    const card = ui.render(ui.sty().border(ui.borderDouble()).borderFg(ui.c_green).padding(1, 3).alignH(.center), text);
    // done_sel 0 reboot · 1 poweroff · 2 exit to a shell (hardware.applyExit)
    const options = [_][2][]const u8{
        .{ i18n.t("Reboot now"), i18n.t("recommended") },
        .{ i18n.t("Power off"), "" },
        .{ i18n.t("Exit to a shell"), i18n.t("poke around first") },
    };
    var b: ui.Buf = .{};
    for (options, 0..) |o, i| {
        if (@as(i64, @intCast(i)) == m.done_sel) {
            b.add(&.{ ui.bold(banner.gradStep(m.phase, banner.small_w), ui.g.prompt), ui.bold(ui.c_text, o[0]) });
        } else {
            b.add(&.{ "  ", ui.fg(ui.c_sub, o[0]) });
        }
        if (o[1].len > 0) b.add(&.{ "  ", ui.fg(ui.c_dim, o[1]) });
        b.add(&.{"\n"});
    }
    return ui.joinVertical(.center, &.{ card, "", ui.trimRightNewlines(b.str()) });
}

pub fn viewFailed(m: *const Model) []const u8 {
    const text = ui.cat(&.{
        ui.bold(ui.c_red, ui.cat(&.{ ui.g.bad, "  ", i18n.t("Installation failed") })),
        "\n\n",
        ui.fg(ui.c_sub, i18n.t("step  ")),
        ui.fg(ui.c_text, m.fail_step),
        "\n",
        ui.fg(ui.c_sub, i18n.t("log   ")),
        ui.fg(ui.c_text, m.log_path),
    });
    return ui.render(ui.sty().border(ui.border()).borderFg(ui.c_red).padding(1, 3), text);
}

pub fn footer(m: *const Model) []const u8 {
    const s = m.cur();
    var parts: ui.Lines = .{};
    const move = keyHint("↑↓", i18n.t("move"));
    const done = keyHint("tab", i18n.t("done"));
    const back = keyHint("esc", i18n.t("back"));
    const quit = keyHint("q", i18n.t("quit"));
    const cont = keyHint("enter", i18n.t("continue"));
    const connect = keyHint("enter", i18n.t("connect"));
    const help = keyHint("?", i18n.t("help"));
    switch (s.kind) {
        .partition => {
            const row = layout.layoutRows(m)[u(m.lsel)];
            switch (row.kind) {
                .keep, .reclaim => parts.add(&.{ move, done, back }),
                .carve => {
                    // The ±big hint only fires once this row is the resize target.
                    parts.add(&.{keyHint("←/→", i18n.t("space to take"))});
                    if (layout.carving(m) and @as(i64, @intCast(row.index)) == m.carve_part) parts.add(&.{keyHint("shift", i18n.t("±big"))});
                    parts.add(&.{ move, done, back });
                },
                .region => parts.add(&.{ keyHint("enter", i18n.t("use")), move, done, back }),
                .size => parts.add(&.{ keyHint("←/→", i18n.t("adjust")), keyHint("shift", i18n.t("±big")), move, done, back }),
            }
        },
        .custom_part => parts.add(custom.customHints(m)),
        // Must fit 80 columns; "/ search" is on the list's own status line.
        .fonts => parts.add(&.{ keyHint("↑↓/jk", i18n.t("move")), keyHint("tab", i18n.t("keep")), keyHint("s/r/m", i18n.t("default")), keyHint("enter", i18n.t("next")), back, quit }),
        .info => if (biosBlocked(m)) parts.add(&.{ back, quit }) else parts.add(&.{ cont, back, help, quit }),
        .administrator, .root_account, .other_people => parts.add(&.{ keyHint("↑↓/tab", i18n.t("move")), cont, back }),
        .net => if (m.net_online or net.hasOfflineRepo()) {
            parts.add(&.{ cont, back, quit });
        } else if (m.net_stage == 1) {
            parts.add(&.{ keyHint("type", i18n.t("password")), connect, back });
        } else {
            parts.add(&.{ move, connect, keyHint("r", i18n.t("rescan")), back });
        },
        .select => if (m.pick.multi != null) {
            // "/ search" is on the list's own status line; this must fit 80 columns.
            parts.add(&.{ keyHint("↑↓/jk", i18n.t("move")), keyHint("tab", i18n.t("keep")), keyHint("enter", i18n.t("main")), help, back, quit });
        } else {
            parts.add(&.{ keyHint("↑↓/jk", i18n.t("move")), keyHint("/", i18n.t("filter")) });
            if (m.pick.numbered) parts.add(&.{keyHint("1-9", i18n.t("quick"))});
            parts.add(&.{ keyHint("enter", i18n.t("select")), help, back, quit });
        },
        .input => parts.add(&.{ keyHint("type", i18n.t("edit")), keyHint("enter", i18n.t("accept")), back, quit }),
        .confirm => if (eql(u8, s.key, "encryption") and m.enc_stage > 0) {
            parts.add(&.{ keyHint("type", i18n.t("passphrase")), keyHint("enter", i18n.t("next")), keyHint("esc", i18n.t("cancel")) });
        } else if (eql(u8, s.key, "review") and m.wipe_stage == 0) {
            const enter = if (m.yes) i18n.t("install") else i18n.t("edit");
            parts.add(&.{ keyHint("↑↓/jk", i18n.t("move")), keyHint("←/→", i18n.t("choose")), keyHint("enter", enter), back, quit });
        } else {
            parts.add(&.{ keyHint("←/→", i18n.t("choose")), keyHint("enter", i18n.t("confirm")), back, quit });
        },
    }
    // The step count lives in the header progress bar.
    const bar = ui.joinSep(parts.items(), ui.fg(ui.c_dim, "  ·  "));
    return ui.cat(&.{ "\n", ui.placeHorizontal(m.w, .center, bar) });
}

pub fn keyHint(k: []const u8, what: []const u8) []const u8 {
    return ui.cat(&.{ ui.bold(ui.c_brand, k), " ", ui.fg(ui.c_sub, what) });
}
