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
const layout = @import("layout.zig");
const screen = @import("screen.zig");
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
    return m.idx < m.flow.len and screen.keepBottom(m.flow[m.idx].id);
}

fn onReview(m: *const Model) bool {
    return m.state == .wizard and m.idx < m.flow.len and m.flow[m.idx].id == .review;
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
    c.add(&.{ ui.bold(ui.c_brand, s.title), "\n\n", screen.body(m, inner) });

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
pub fn secureBootNote() []const []const u8 {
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
        const icon: []const u8 = if (ui.nerd) screen.icon(s.id) else "";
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
            const v = screen.railValue(m, s);
            if (v.len > 0) {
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

/// The Yes/No buttons, Yes highlighted when yes.
pub fn confirmButtons(m: *const Model, yes_on: bool) []const u8 {
    const plain = ui.sty().padding(0, 3);
    const on = plain.background(ui.c_brand).foreground(ui.c_bg).bold(true);
    const off = plain.foreground(ui.c_sub);
    const yes = ui.render(if (yes_on) on else off, i18n.t("Yes"));
    const no = ui.render(if (yes_on) off else on, i18n.t("No"));
    const buttons = ui.joinHorizontal(.top, &.{ yes, "  ", no });
    if (m.fit.tight_card) return ui.cat(&.{ buttons, "\n", ui.fg(ui.c_dim, i18n.t("←/→ · enter")) });
    return ui.cat(&.{ buttons, "\n\n", ui.fg(ui.c_dim, i18n.t("←/→ or y/n · enter")) });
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
        ui.fg(ui.c_text, ui.cat(&.{ def(m.picks.get(model.pickKey(.hostname)), model.default_hostname), " · ", username })),
        "\n",
        ui.fg(ui.c_sub, ui.cat(&.{ i18n.t("encryption: "), m.picks.get(model.pickKey(.encryption)), " · ", m.picks.get(model.pickKey(.timezone)) })),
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
    // The step count lives in the header progress bar.
    const bar = ui.joinSep(screen.hints(m), ui.fg(ui.c_dim, "  ·  "));
    return ui.cat(&.{ "\n", ui.placeHorizontal(m.w, .center, bar) });
}

pub fn keyHint(k: []const u8, what: []const u8) []const u8 {
    return ui.cat(&.{ ui.bold(ui.c_brand, k), " ", ui.fg(ui.c_sub, what) });
}
