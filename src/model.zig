// model.zig: the wizard's state, its fixed steps, and moving between them.
// Each step's behaviour lives in screens/<id>.zig (dispatched by screen.zig);
// each area's in its own file (accounts, custom, fonts, layout, views,
// part_view, install), called as `layout.availRoot(m)`.
const std = @import("std");
const app = @import("app.zig");
const i18n = @import("i18n.zig");
const disks = @import("disks.zig");
const hardware = @import("hardware.zig");
const lists = @import("lists.zig");
const net = @import("net.zig");
const xkb = @import("xkb.zig");
const spring = @import("spring.zig");
const accounts = @import("accounts.zig");
const custom = @import("custom.zig");
const views = @import("views.zig");
const screen = @import("screen.zig");
const picker = @import("picker.zig");
const fonts = @import("fonts.zig");
const ui = @import("ui.zig");

pub const Item = picker.Item;
pub const Picker = picker.Picker;
pub const Selection = picker.Selection;
const Part = disks.Part;
const eql = std.mem.eql;

pub const StepId = screen.StepId;

pub const min_disk_gib = 32; // installer floor: min root + 1G ESP + swap headroom
pub const min_root_gib = 20; // room for several deployments plus /var and /home
pub const alongside_boot_gib = 2; // fixed FAT boot partition for an alongside install

/// The smallest grid the layout is verified to render every critical element
/// into: the destructive-write warning, the target disk, the strategy and the
/// Yes/No buttons. A live-ISO user cannot resize a kernel console, so this is
/// kept low and the layout degrades instead (see views.fit_levels).
pub const min_term_w = 56;
pub const min_term_h = 16;

/// How long a first ctrl+c during the install stays armed: a second one within
/// it aborts.
pub const abort_window_ms = 3000;

/// The key step id stores its pick under, also its name on the rail unless it
/// has a label. The step list and every reader of a pick go through here.
pub fn pickKey(id: StepId) []const u8 {
    return switch (id) {
        .switch_key => "keyboard-switch",
        .root_account => "root-account",
        .other_people => "other-people",
        else => @tagName(id),
    };
}

pub const Step = struct {
    id: StepId,
    /// The picks key the step stores its choice under.
    key: []const u8,
    title: []const u8,
    desc: []const []const u8 = &.{},
    items: []const Item = &.{},
    numbered: bool = false,
    password: bool = false,
    placeholder: []const u8 = "",
    deflt: []const u8 = "",
    /// The rail's name for the step; the key when empty.
    label: []const u8 = "",
    /// A multi-select list: enter picks the main item, tab keeps extras (the
    /// step's Selection in Picks). The two strings are the main tag and the
    /// status hint.
    multi: ?struct { tag: []const u8, hint: []const u8 } = null,
};

/// The switch key used when none was picked.
pub const default_switch_key = "grp:win_space_toggle";

/// The layout switch keys, the usual one first (XKB option names), in a.
pub fn switchKeys(a: std.mem.Allocator) []const Item {
    return a.dupe(Item, &.{
        .{ .key = default_switch_key, .label = "Super+Space", .hint = i18n.t("recommended") },
        .{ .key = "grp:alt_shift_toggle", .label = "Alt+Shift" },
        .{ .key = "grp:ctrl_shift_toggle", .label = "Ctrl+Shift" },
        .{ .key = "grp:caps_toggle", .label = "Caps Lock", .hint = i18n.t("Caps Lock no longer locks capitals") },
    }) catch app.oom();
}

// Defaults for choices the user has not made (or has skipped).
pub const default_hostname = "void";
pub const default_keymap = "us";
pub const default_locale = "en_US.UTF-8";
pub const default_timezone = "UTC";

fn def(v: []const u8, d: []const u8) []const u8 {
    return if (v.len == 0) d else v;
}

fn dupeItems(items: []const Item) []const Item {
    return app.arena.dupe(Item, items) catch app.oom();
}

fn desc(lines: []const []const u8) []const []const u8 {
    return app.arena.dupe([]const u8, lines) catch app.oom();
}

fn keymaps() []const Item {
    const r = lists.sysKeymaps();
    if (r.len > 0) return r;
    return dupeItems(&.{
        .{ .key = "us", .label = "US (QWERTY)" }, .{ .key = "uk", .label = "United Kingdom" },
        .{ .key = "de", .label = "German" },      .{ .key = "fr", .label = "French (AZERTY)" },
        .{ .key = "es", .label = "Spanish" },     .{ .key = "it", .label = "Italian" },
        .{ .key = "dvorak", .label = "Dvorak" },  .{ .key = "colemak", .label = "Colemak" },
    });
}

fn locales() []const Item {
    const r = lists.sysLocales();
    if (r.len > 0) return r;
    return dupeItems(&.{
        .{ .key = "en_US.UTF-8", .label = "English (US)" }, .{ .key = "en_GB.UTF-8", .label = "English (UK)" },
        .{ .key = "de_DE.UTF-8", .label = "German" },       .{ .key = "fr_FR.UTF-8", .label = "French" },
        .{ .key = "es_ES.UTF-8", .label = "Spanish" },
    });
}

fn timezones() []const Item {
    const r = lists.sysTimezones();
    if (r.len > 0) return r;
    return dupeItems(&.{
        .{ .key = "UTC", .label = "UTC" },
        .{ .key = "auto", .label = "Detect automatically", .hint = "via IP, also sets the clock" },
        .{ .key = "America/New_York", .label = "US Eastern" },
        .{ .key = "America/Los_Angeles", .label = "US Pacific" },
        .{ .key = "Europe/London", .label = "UK / Ireland" },
        .{ .key = "Europe/Berlin", .label = "Germany" },
        .{ .key = "Europe/Madrid", .label = "Spain" },
        .{ .key = "Asia/Tokyo", .label = "Japan" },
    });
}

/// The strategies for the picked disk. Alongside leads only when there is
/// something to keep, and names Windows only when it is there, so a quick Enter
/// can never wipe a populated disk. Custom partition is always last.
pub fn diskStrategiesFor(dl: disks.DiskLayout) []const Item {
    const own: Item = .{ .key = "custom", .label = i18n.t("Custom partition"), .hint = i18n.t("pick partitions · cfdisk") };
    if (dl.parts.len == 0) {
        return dupeItems(&.{ .{ .key = "whole", .label = i18n.t("Use the whole disk"), .hint = i18n.t("blank disk · auto-layout") }, own });
    }
    const whole: Item = .{ .key = "whole", .label = i18n.t("Erase whole disk"), .hint = i18n.t("wipe & auto-layout") };
    var along: Item = if (eql(u8, dl.probe_verdict, "create-esp"))
        // GPT disk with free space but no ESP of its own (a second data disk).
        .{ .key = "alongside", .label = i18n.t("Install in the free space"), .hint = i18n.t("create a new EFI partition + root · keep existing data") }
    else if (dl.windows)
        .{ .key = "alongside", .label = i18n.t("Install alongside Windows"), .hint = i18n.t("keep Windows · use free space") }
    else
        .{ .key = "alongside", .label = i18n.t("Install alongside (keep existing OS)"), .hint = i18n.t("shrink a partition · use free space") };
    // A hard blocker is shown on the dimmed option instead of letting the pick
    // dead-end at the layout step.
    const reason = alongsideBlockReason(dl);
    if (reason.len > 0) along.hint = app.print("unavailable — {s}", .{reason});
    return dupeItems(&.{ along, whole, own });
}

pub const Choices = struct { items: []const Item, disabled: []const []const u8 };

/// The strategy list plus the keys that are dimmed and refuse to commit.
pub fn diskStrategyChoices(dl: disks.DiskLayout) Choices {
    const blocked = dl.parts.len > 0 and alongsideBlockReason(dl).len > 0;
    return .{ .items = diskStrategiesFor(dl), .disabled = if (blocked) &.{"alongside"} else &.{} };
}

/// Why alongside cannot run on this disk at all, "" when it can. Mirrors the
/// layout step's hard blocks.
fn alongsideBlockReason(dl: disks.DiskLayout) []const u8 {
    if (!dl.gpt) return i18n.t("needs a GPT disk");
    if (eql(u8, dl.probe_verdict, "no-esp")) return i18n.t("no EFI system partition");
    if (eql(u8, dl.probe_verdict, "error")) return i18n.t("disk probe failed");
    return "";
}

fn diskItems() []const Item {
    const r = disks.sysDisks();
    if (r.len > 0) return r;
    return dupeItems(&.{.{ .key = "/dev/vda", .label = "/dev/vda", .hint = "virtual disk" }});
}

pub fn ssids() []const Item {
    const r = net.sysSSIDs();
    if (r.len > 0) return r;
    return dupeItems(&.{.{ .key = "", .label = i18n.t("No networks found"), .hint = i18n.t("move closer or use ethernet") }});
}

/// The fixed wizard flow; each step's behaviour is in screens/<id>.zig.
/// partitions and custom are alternatives: the disk strategy decides which is
/// active (see stepActive).
pub fn steps() []const Step {
    const all = [_]Step{
        .{ .id = .keyboard, .key = pickKey(.keyboard), .title = i18n.t("Keyboard layout"), .items = keymaps(), .desc = desc(&.{ i18n.t("The main layout is used on the console and the desktop."), i18n.t("Add more layouts to switch between them on the desktop.") }), .multi = .{ .tag = i18n.t("main"), .hint = i18n.t("enter main layout · tab add layout · / search") } },
        .{ .id = .switch_key, .key = pickKey(.switch_key), .label = i18n.t("Switch key"), .title = i18n.t("Layout switch key"), .items = switchKeys(app.arena), .numbered = true, .desc = desc(&.{i18n.t("Pick the keys that switch between them on the desktop.")}) },
        .{ .id = .locale, .key = pickKey(.locale), .title = i18n.t("System locale"), .items = locales(), .desc = desc(&.{ i18n.t("Language and formats of the installed system."), i18n.t("Languages you do not keep are removed from it.") }), .multi = .{ .tag = i18n.t("main"), .hint = i18n.t("enter main language · tab keep extra · / search") } },
        .{ .id = .fonts, .key = pickKey(.fonts), .title = i18n.t("Fonts"), .desc = desc(&.{ i18n.t("Tab keeps a font; the rest are removed from the system."), i18n.t("s / r / m make it the default sans, serif or mono font.") }) },
        .{ .id = .timezone, .key = pickKey(.timezone), .title = i18n.t("Time zone"), .items = timezones(), .desc = desc(&.{i18n.t("Press / to search a Region/City or a fixed offset such as UTC-3.")}) },
        .{ .id = .network, .key = pickKey(.network), .title = i18n.t("Network") },
        .{ .id = .hardware, .key = pickKey(.hardware), .title = i18n.t("Hardware") },
        .{ .id = .diskpick, .key = pickKey(.diskpick), .title = i18n.t("Target disk"), .items = diskItems(), .numbered = true, .desc = desc(&.{ i18n.t("Pick the disk to install onto."), i18n.t("Everything after this applies to it.") }) },
        // screens/disk.zig swaps in the picked disk's strategies.
        .{ .id = .disk, .key = pickKey(.disk), .title = i18n.t("Where to install"), .items = diskStrategiesFor(.{}), .numbered = true, .desc = desc(&.{i18n.t("Nothing is erased until you confirm.")}) },
        .{ .id = .partitions, .key = pickKey(.partitions), .title = i18n.t("Disk layout") },
        .{ .id = .custom, .key = pickKey(.custom), .title = i18n.t("Custom partition") },
        .{ .id = .hostname, .key = pickKey(.hostname), .title = i18n.t("Hostname"), .placeholder = default_hostname, .deflt = default_hostname, .desc = desc(&.{i18n.t("Letters, digits and dashes.")}) },
        .{ .id = .administrator, .key = pickKey(.administrator), .title = i18n.t("Administrator account") },
        .{ .id = .root_account, .key = pickKey(.root_account), .title = i18n.t("Root account") },
        .{ .id = .other_people, .key = pickKey(.other_people), .title = i18n.t("Other people"), .desc = desc(&.{i18n.t("Optional accounts for everyone else who uses this computer.")}) },
        .{ .id = .encryption, .key = pickKey(.encryption), .title = i18n.t("Disk encryption"), .desc = desc(&.{ i18n.t("Encrypt the root with LUKS?"), i18n.t("You type its passphrase at every boot.") }) },
        .{ .id = .review, .key = pickKey(.review), .title = i18n.t("Review"), .desc = desc(&.{i18n.t("Last safe point before the install starts.")}) },
    };
    // On the graphical relaunch (xkb.keymapRelaunch) the layout is already
    // chosen, so the wizard resumes after it.
    const skip: usize = if (app.getenv("VOID_KB_PRESET").len > 0) 1 else 0;
    return app.arena.dupe(Step, all[skip..]) catch app.oom();
}

/// Step id's position in the flow, or null.
pub fn stepIndex(flow: []const Step, id: StepId) ?usize {
    for (flow, 0..) |s, i| if (s.id == id) return i;
    return null;
}

/// The choices made so far, by step key: the value, plus the extras of a
/// multi-select step. A missing key reads as "" with no extras.
pub const Picks = struct {
    keys: std.ArrayList([]const u8) = .empty,
    values: std.ArrayList(Selection) = .empty,

    pub fn sel(p: Picks, key: []const u8) Selection {
        for (p.keys.items, p.values.items) |k, v| if (eql(u8, k, key)) return v;
        return .{};
    }

    pub fn get(p: Picks, key: []const u8) []const u8 {
        return p.sel(key).main;
    }

    pub fn extras(p: Picks, key: []const u8) []const []const u8 {
        return p.sel(key).extras;
    }

    /// The value and extras must outlive the model (see app.keep).
    pub fn putSel(p: *Picks, key: []const u8, v: Selection) void {
        for (p.keys.items, 0..) |k, i| {
            if (eql(u8, k, key)) {
                p.values.items[i] = v;
                return;
            }
        }
        app.append([]const u8, &p.keys, key);
        app.append(Selection, &p.values, v);
    }

    /// Sets the value; the extras stay.
    pub fn put(p: *Picks, key: []const u8, value: []const u8) void {
        p.putSel(key, .{ .main = value, .extras = p.extras(key) });
    }
};

pub const State = enum { none, intro, transition, welcome, wizard, install, done, failed };

/// What the event loop must do after a key.
pub const Cmd = union(enum) {
    none,
    cfdisk: []const u8, // hand the terminal to cfdisk on this disk
};

pub const Model = struct {
    w: i64 = 0,
    h: i64 = 0,
    fit: views.FitLevel = .{}, // how much chrome the grid can afford
    flow: []const Step = &.{},
    idx: usize = 0,
    /// Each step's own fields (screen.States): m.screens.<id>.
    screens: screen.States = .{},
    picks: Picks = .{},
    accounts: accounts.State = .{},
    fonts: fonts.State = .{},

    state: State = .none,
    phase: i64 = 0,
    frame: i64 = 0,
    help: bool = false,

    hw_ok: bool = false,
    hw_bios: bool = false, // legacy BIOS boot: blocked, the install is UEFI-only
    hw_secure_boot: bool = false,
    disk_hint: []const u8 = "", // set when no installable disk was found
    done_sel: i64 = 0, // reboot / poweroff / shell
    exit_action: []const u8 = "", // "reboot" | "poweroff" | "" (exit to shell)

    disk_dev: []const u8 = "", // chosen target disk
    disk_total: i64 = 0, // GiB (layout math)
    disk_bytes: i64 = 0,
    net_online: bool = false,
    fail_step: []const u8 = "",
    log_path: []const u8 = "",
    pw_hash: []const u8 = "",
    luks_pass: []const u8 = "",
    hw_cpu: []const u8 = "",
    hw_gpu: []const u8 = "",
    hw_mem: []const u8 = "",
    hw_fw: []const u8 = "",
    hw_disk: []const u8 = "",

    custom: custom.State = .{}, // the custom-partition screen

    intro_spr: spring.Spring = undefined,
    intro_pos: f64 = 0,
    intro_vel: f64 = 0,
    intro_hold: i64 = 0,
    trans_spr: spring.Spring = undefined,
    trans_pos: f64 = 0,
    trans_vel: f64 = 0,
    enter_spr: spring.Spring = undefined,
    enter_pos: f64 = 0,
    enter_vel: f64 = 0,
    prog_spr: spring.Spring = undefined,
    progress: f64 = 0,
    prog_vel: f64 = 0,
    install_at: i64 = 0,
    install_log: std.ArrayList([]const u8) = .empty,

    // guided partition layout
    disk_g: i64 = 0,
    /// The disk's partition table, loaded with the partition step whatever the
    /// strategy. A non-empty one makes Review demand the typed "ERASE".
    existing: []const Part = &.{},
    kept: []const Part = &.{}, // existing partitions kept on an alongside install
    /// Leftovers of a failed install; the backend frees them after the ERASE ack.
    reclaim: []const Part = &.{},
    /// Set by the failed screen's "r": the next run may clean up its debris.
    retried: bool = false,
    /// Set once the backend reports partitioning: the disk holds our partitions.
    partitioned: bool = false,
    reclaim_g: i64 = 0,
    gpt: bool = false,
    bitlocker: bool = false,
    free_g: i64 = 0, // largest free region (GiB), excluding reclaim_g
    region_start: i64 = 0,
    region_end: i64 = 0,
    probe_verdict: []const u8 = "",
    probe_message: []const u8 = "",
    esp_kind: []const u8 = "",
    existing_boot: []const u8 = "",
    esp_count: i64 = 0,
    esp_free_kib: i64 = 0,
    /// The backend's shrinkability report; when non-empty on an alongside disk
    /// the layout page offers the resize picker.
    resize_parts: []const disks.ResizePart = &.{},
    carve_part: i64 = 0, // chosen partition to shrink, -1 = use the free gap
    carve_take_mib: i64 = 0,
    esp_g: i64 = 0,
    swap_g: i64 = 0,
    lsel: i64 = 0,
    s_anim: f64 = 0,
    s_vel: f64 = 0,
    s_spr: spring.Spring = undefined,
    /// The install-state ctrl+c: one press arms, a second one within
    /// abort_window_ms kills the backend.
    abort_armed: bool = false,
    abort_at_ms: i64 = 0,

    /// A model for a real session: probes the machine.
    pub fn init() Model {
        const f = struct {
            fn spr(freq: f64, damping: f64) spring.Spring {
                return spring.Spring.init(spring.fps(30), freq, damping);
            }
        };
        var m: Model = .{
            .flow = steps(),
            .state = .intro,
            .intro_spr = f.spr(3.4, 1.0),
            .trans_spr = f.spr(5.5, 0.85),
            .enter_spr = f.spr(7.0, 0.9),
            .prog_spr = f.spr(6.0, 0.7),
            .s_spr = f.spr(9.0, 0.8),
            .enter_pos = 1,
        };
        const kb = app.getenv("VOID_KB_PRESET");
        if (kb.len > 0) {
            m.picks.put(pickKey(.keyboard), kb);
            // The relaunch file also carries the extra layouts and switch key.
            if (xkb.kbPreset(kb)) |p| {
                m.picks.putSel(pickKey(.keyboard), .{ .main = kb, .extras = p.extras });
                m.picks.put(pickKey(.switch_key), p.option);
            }
        }
        const hw = hardware.ensureHW();
        m.hw_ok = hw.ok;
        m.hw_bios = hw.bios;
        m.hw_secure_boot = hw.secure_boot;
        m.hw_cpu = hw.cpu;
        m.hw_gpu = hw.gpu;
        m.hw_mem = hw.mem;
        m.hw_fw = hw.fw;
        m.hw_disk = hw.disk;
        const d = disks.sysDisks();
        if (d.len > 0) {
            m.disk_dev = d[0].key;
            m.disk_total = disks.sysDiskSize(d[0].key);
            m.disk_bytes = disks.sysDiskBytes(d[0].key);
        } else {
            m.disk_hint = disks.diskHint();
        }
        m.net_online = net.netOnline();
        // A relaunch with one layout starts past the switch key.
        while (m.idx + 1 < m.flow.len and !m.stepActive(m.idx)) m.idx += 1;
        m.loadStep();
        return m;
    }

    pub fn cur(m: *const Model) Step {
        return m.flow[m.idx];
    }

    /// The default ESP and swap sizes (GiB).
    pub fn resetLayoutChoices(m: *Model) void {
        m.esp_g = 1;
        m.swap_g = 16;
    }

    pub fn loadStep(m: *Model) void {
        m.enter_pos = 0;
        m.enter_vel = 0;
        screen.load(m);
    }

    /// The keyboard's XKB layouts, main first, without repeats, in a (ui.fa
    /// when rendering).
    pub fn xkbLayouts(m: *const Model, a: std.mem.Allocator) []const xkb.Xkb {
        var out: std.ArrayList(xkb.Xkb) = .empty;
        const extras = m.picks.extras(pickKey(.keyboard));
        outer: for (0..extras.len + 1) |i| {
            const c = if (i == 0) def(m.picks.get(pickKey(.keyboard)), default_keymap) else extras[i - 1];
            const x = xkb.xkbFromKeymap(c);
            for (out.items) |o| {
                if (eql(u8, o.layout, x.layout) and eql(u8, o.variant, x.variant)) continue :outer;
            }
            out.append(a, x) catch app.oom();
        }
        return out.items;
    }

    /// The XKB option that switches layouts; "" with a single layout.
    pub fn xkbOptions(m: *const Model) []const u8 {
        if (m.xkbLayouts(ui.fa).len < 2) return "";
        return def(m.picks.get(pickKey(.switch_key)), default_switch_key);
    }

    pub fn advance(m: *Model) void {
        while (m.idx + 1 < m.flow.len) {
            m.idx += 1;
            if (m.stepActive(m.idx)) {
                m.loadStep();
                return;
            }
        }
    }

    pub fn back(m: *Model) void {
        var i = m.idx;
        while (i > 0) {
            i -= 1;
            if (m.stepActive(i)) {
                m.idx = i;
                m.loadStep();
                return;
            }
        }
    }

    /// Opens step id, used from Review to edit.
    pub fn jumpTo(m: *Model, id: StepId) void {
        m.idx = stepIndex(m.flow, id) orelse return;
        m.loadStep();
    }

    /// Whether the flow visits step i (see each screen's `active`).
    pub fn stepActive(m: *const Model, i: usize) bool {
        return screen.active(m, m.flow[i]);
    }

    /// Applies a typing key to the field at dst.
    pub fn editInput(_: *Model, k: []const u8, dst: *[]const u8) void {
        if (eql(u8, k, "backspace")) {
            if (dst.len > 0) dst.* = dst.*[0 .. dst.len - 1];
        } else if (eql(u8, k, "enter")) {
            return;
        } else if (eql(u8, k, "space")) {
            // The space bar arrives as "space"; dropping it would lock people out
            // of passphrases that contain spaces.
            dst.* = app.join(&.{ dst.*, " " });
        } else if (picker.isChar(k)) {
            dst.* = app.join(&.{ dst.*, k });
        }
    }
};

/// 1-63 letters, digits and dashes, not starting or ending with a dash.
pub fn isHostname(v: []const u8) bool {
    if (v.len == 0 or v.len > 63 or v[0] == '-' or v[v.len - 1] == '-') return false;
    for (v) |c| if (!std.ascii.isAlphanumeric(c) and c != '-') return false;
    return true;
}
