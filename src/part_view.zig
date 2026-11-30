// part_view.zig: the guided disk-layout page (bar graph and sliders) and the
// network page.
const std = @import("std");
const app = @import("app.zig");
const ui = @import("ui.zig");
const i18n = @import("i18n.zig");
const disks = @import("disks.zig");
const net = @import("net.zig");
const banner = @import("banner.zig");
const views = @import("views.zig");
const layout = @import("layout.zig");
const Model = @import("model.zig").Model;
const Part = disks.Part;

const eql = std.mem.eql;
const product = ui.product_name;

fn uint(n: i64) u64 {
    return @intCast(@max(n, 0));
}

fn partColor(p: Part) ui.Rgb {
    if (eql(u8, p.status, "free") or eql(u8, p.status, "reclaim")) return ui.c_dim;
    if (std.mem.indexOf(u8, p.flags, "esp") != null) return ui.c_blue;
    if (eql(u8, p.mount, "/")) return ui.c_green;
    if (eql(u8, p.fs, "swap")) return ui.c_mauve;
    if (eql(u8, p.status, "new")) return ui.c_green;
    if (eql(u8, p.status, "keep")) return ui.c_yell;
    return ui.c_text;
}

fn tagStyle(tag: layout.Row.Tag) []const u8 {
    return switch (tag) {
        .required => ui.fg(ui.c_green, i18n.t("required")),
        .recommended => ui.fg(ui.c_blue, i18n.t("recommended")),
        .optional => ui.fg(ui.c_dim, i18n.t("optional")),
        .none => "",
    };
}

fn markCell(on: bool) []const u8 {
    if (on) return ui.padTo(ui.fg(ui.c_green, ui.g.on), 5);
    return ui.padTo(ui.fg(ui.c_dim, ui.g.off), 5);
}

fn slider(frac: f64, width: i64) []const u8 {
    const fill = ui.clamp(@intFromFloat(frac * @as(f64, @floatFromInt(width)) + 0.5), 0, width);
    return ui.cat(&.{ ui.fg(ui.c_brand, ui.rep(ui.g.full, fill)), ui.fg(ui.c_dim, ui.rep(ui.g.empty, width - fill)) });
}

fn ratio(a: i64, b: i64) f64 {
    return @as(f64, @floatFromInt(a)) / @as(f64, @floatFromInt(b));
}

pub fn partBody(m: *const Model, inner: i64) []const u8 {
    var b: ui.Buf = .{};
    var size = ui.humanSize(m.disk_bytes);
    if (m.disk_bytes <= 0) size = ui.fmt("{d} GiB", .{uint(m.disk_g)});
    b.add(&.{ ui.fg(ui.c_sub, ui.fmt("{s} · {s} · UEFI · ", .{ m.disk_dev, size })), ui.fg(ui.c_text, "GRUB"), "\n" });
    var segs = layout.layoutSegs(m);
    var sel = layout.selSeg(m);
    var bar_label: []const u8 = "";
    if (layout.carveUI(m)) {
        // The disk's real contents, turning into the preview live.
        segs = layout.mapSegs(m);
        sel = -1;
        bar_label = i18n.t("on this disk now");
        if (layout.carving(m)) {
            const rp = m.resize_parts[@intCast(m.carve_part)];
            const short = if (std.mem.startsWith(u8, rp.dev, "/dev/")) rp.dev[5..] else rp.dev;
            bar_label = i18n.tf("{s} ({s}) shrinks · the freed space becomes " ++ product, .{ short, rp.name() });
        }
    }
    b.add(&.{ diskBar(m, segs, inner, sel), "\n" });
    if (bar_label.len > 0) b.add(&.{ ui.fg(ui.c_dim, bar_label), "\n" });
    b.add(&.{"\n"});

    const reason = layout.partBlockReason(m);
    if (reason.len > 0) b.add(&.{ ui.bold(ui.c_red, ui.cat(&.{ "⚠ ", reason })), "\n", "\n" });

    const rows = layout.layoutRows(m);
    // One grid: label column, 5-column state mark, content. The label and tag
    // columns widen to the widest item.
    var label_w: i64 = 20;
    var tag_w: i64 = 11;
    for (rows) |r| {
        label_w = @max(label_w, ui.dw(r.label));
        tag_w = @max(tag_w, ui.dw(tagStyle(r.tag)));
    }
    const knob_w = ui.clamp(inner - 46 - (label_w - 20) - (tag_w - 11), 8, 20);
    for (rows, 0..) |r, i| {
        const on = @as(i64, @intCast(i)) == m.lsel;
        const prefix = if (on) ui.bold(banner.gradStep(m.phase, banner.small_w), ui.g.sel_cur) else "  ";
        const label = views.labelStyled(on, r.label, label_w);
        const swatch = ui.cat(&.{ ui.g.full, ui.g.full });
        switch (r.kind) {
            .keep, .reclaim => {
                const keep = r.kind == .keep;
                const p = if (keep) m.kept[r.index] else m.reclaim[r.index];
                const sw = ui.fg(if (keep) partColor(p) else ui.c_dim, swatch);
                const info = ui.cat(&.{ ui.rightAlign(ui.fmt("{d}", .{uint(p.size)}), 4), "G ", ui.leftAlign(p.fs, 5) });
                const state = if (keep) ui.fg(ui.c_yell, i18n.t("keep")) else ui.fg(ui.c_red, i18n.t("reclaim"));
                const note = if (keep) i18n.t(" · kept") else i18n.t(" · freed");
                b.add(&.{ prefix, sw, " ", label, " ", ui.fg(ui.c_text, info), " ", state, ui.fg(ui.c_dim, note), "\n" });
            },
            .size => {
                const spec = layout.rowSpec(m, r.key);
                var frac: f64 = if (spec.max > 0) ratio(spec.value, spec.max) else 0;
                if (on) frac = m.s_anim;
                var val = ui.fmt("{d}G", .{uint(spec.value)});
                if (eql(u8, r.key, "swap") and spec.value == 0) val = i18n.t("none");
                b.add(&.{ prefix, "   ", label, " ", ui.spaces(5), " [", slider(frac, knob_w), "] ", ui.padTo(ui.bold(ui.c_text, val), 6), "  ", tagStyle(r.tag), "\n" });
            },
            .region => b.add(&.{ prefix, "   ", label, " ", markCell(!layout.carving(m)), " ", ui.fg(ui.c_dim, r.sub), "\n" }),
            .carve => {
                const rp = m.resize_parts[r.index];
                const active = layout.carving(m) and @as(i64, @intCast(r.index)) == m.carve_part;
                b.add(&.{ prefix, "   ", label, " ", markCell(active) });
                if (active) {
                    const floor = layout.carveFloorMiB(m);
                    const ceil = layout.carveCeilMiB(m, rp);
                    const frac: f64 = if (ceil > floor) ratio(m.carve_take_mib - floor, ceil - floor) else 0;
                    b.add(&.{ " [", slider(frac, knob_w), "] ", ui.bold(ui.c_text, ui.humanSize(m.carve_take_mib << 20)) });
                } else {
                    b.add(&.{ " ", ui.fg(ui.c_dim, i18n.t("←/→ how much space to take")) });
                }
                b.add(&.{"\n"});
            },
        }
    }
    // Partitions that cannot be resized show dimmed with the probe's reason.
    if (layout.carveUI(m)) {
        for (m.resize_parts) |rp| {
            if (layout.carveablePart(m, rp)) continue;
            const why = if (rp.reason.len == 0) i18n.t("cannot be shrunk") else rp.reason;
            b.add(&.{ "     ", ui.fg(ui.c_dim, ui.cat(&.{ ui.g.bad, " ", rp.name(), " — ", why })), "\n" });
        }
    }
    const root_usable = @max(layout.availRoot(m) - m.swap_g, 0);
    var note = ui.fg(ui.c_sub, i18n.tf("root {d}G", .{uint(root_usable)}));
    if (m.swap_g > 0) note = ui.cat(&.{ note, ui.fg(ui.c_dim, i18n.tf("  ·  swap {d}G", .{uint(m.swap_g)})) });
    note = ui.cat(&.{ note, ui.fg(ui.c_dim, i18n.t("  ·  deploy/<id>, @var and @home")) });
    b.add(&.{ "\n", note });
    return ui.trimRightNewlines(b.str());
}

pub fn netBody(m: *const Model, inner: i64) []const u8 {
    const status = struct {
        fn f(color: ui.Rgb, glyph: []const u8, text: []const u8) []const u8 {
            return ui.fg(color, ui.cat(&.{ glyph, " ", text }));
        }
    }.f;
    const back = ui.fg(ui.c_dim, i18n.t("enter to continue · esc back"));
    if (net.hasOfflineRepo()) {
        return ui.joinSep(&.{
            ui.cat(&.{ status(ui.c_green, ui.g.ok_text, i18n.t("Offline")), ui.fg(ui.c_sub, i18n.t("   bundled image")) }),
            "",
            ui.fg(ui.c_sub, i18n.t("The whole system is bundled on this image, so no network")),
            ui.fg(ui.c_sub, i18n.t("connection is needed. You're good to go.")),
            "",
            back,
        }, "\n");
    }
    if (m.net_online) {
        return ui.joinSep(&.{
            ui.cat(&.{ status(ui.c_green, ui.g.ok_text, i18n.t("Connected")), ui.fg(ui.c_sub, ui.cat(&.{ "   ", net.netInterface() })) }),
            "",
            ui.fg(ui.c_sub, i18n.t("An internet connection is required to download and build")),
            ui.fg(ui.c_sub, i18n.t("the system. You're good to go.")),
            "",
            back,
        }, "\n");
    }
    const offline = status(ui.c_red, ui.g.bad, i18n.t("Not connected"));
    const st = m.screens.network;
    if (st.stage == 1) {
        var b: ui.Buf = .{};
        b.add(&.{ offline, "\n\n", ui.fg(ui.c_text, i18n.t("Wi-Fi password:")), "\n", views.inputBox(st.input, "", true), "\n" });
        if (st.err.len > 0) b.add(&.{ ui.fg(ui.c_red, ui.cat(&.{ "⚠ ", st.err })), "\n" });
        b.add(&.{ "\n", ui.fg(ui.c_dim, i18n.t("enter to connect · esc back")) });
        return b.str();
    }
    return ui.cat(&.{
        offline,
        ui.fg(ui.c_sub, i18n.t("   pick a Wi-Fi network, or plug in ethernet and press r")),
        "\n\n",
        st.pick.view(inner, m.phase),
        "\n",
        ui.fg(ui.c_dim, i18n.t("r to rescan")),
    });
}

/// A proportional two-row graph; sel < 0 means no selection marker.
pub fn diskBar(_: *const Model, parts: []const Part, w: i64, sel: i64) []const u8 {
    var total: i64 = 0;
    for (parts) |p| total += p.size;
    if (total <= 0) total = 1;
    const widths = ui.fa.alloc(i64, parts.len) catch app.oom();
    const rest = ui.fa.alloc(f64, parts.len) catch app.oom();
    var used: i64 = 0;
    for (parts, 0..) |p, i| {
        const f = ratio(p.size, total) * @as(f64, @floatFromInt(w));
        var iw: i64 = @intFromFloat(f);
        if (p.size > 0 and iw < 1) iw = 1;
        widths[i] = iw;
        rest[i] = f - @trunc(f);
        used += iw;
    }
    while (used < w) {
        var best: ?usize = null;
        var max: f64 = -1;
        for (rest, 0..) |r, i| if (r > max) {
            max = r;
            best = i;
        };
        const i = best orelse break;
        widths[i] += 1;
        rest[i] = -1;
        used += 1;
    }
    while (used > w) {
        var big: usize = 0;
        for (widths, 0..) |x, i| if (x > widths[big]) {
            big = i;
        };
        if (widths[big] <= 0) break;
        widths[big] -= 1;
        used -= 1;
    }
    var bar: ui.Buf = .{};
    var start: i64 = 0;
    var sel_start: i64 = 0;
    for (parts, 0..) |p, i| {
        var style = ui.sty().foreground(partColor(p));
        if (@as(i64, @intCast(i)) == sel) {
            sel_start = start;
        } else if (sel >= 0) {
            style = style.faint(true);
        }
        // On the content map, a partition with known usage shades its used part
        // solid and its free tail faint.
        if (sel < 0 and p.used > 0 and p.used < p.size and widths[i] >= 2) {
            const share = ratio(p.used, p.size) * @as(f64, @floatFromInt(widths[i]));
            const uw = ui.clamp(@intFromFloat(share + 0.5), 1, widths[i] - 1);
            bar.add(&.{ ui.render(style, ui.rep(ui.g.full, uw)), ui.render(style.faint(true), ui.rep(ui.g.full, widths[i] - uw)) });
        } else {
            bar.add(&.{ui.render(style, ui.rep(ui.g.full, widths[i]))});
        }
        start += widths[i];
    }
    const row = bar.str();
    var out = ui.cat(&.{ row, "\n", row });
    if (sel >= 0 and sel < @as(i64, @intCast(parts.len))) {
        const at = sel_start + @divTrunc(widths[@intCast(sel)], 2);
        const mark = if (at >= 0 and at < w)
            ui.cat(&.{ ui.spaces(at), ui.g.mark, ui.spaces(w - at - 1) })
        else
            ui.spaces(w);
        out = ui.cat(&.{ out, "\n", ui.fg(ui.c_brand, mark) });
    }
    return out;
}
