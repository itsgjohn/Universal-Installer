// model.zig: the wizard's state, its fixed steps, and moving between them.
// Each area's behaviour lives in its own file (accounts, custom, fonts, layout,
// views, part_view, install), called as `layout.availRoot(m)`.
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
const layout = @import("layout.zig");
const views = @import("views.zig");
const part_view = @import("part_view.zig");
const install = @import("install.zig");
const picker = @import("picker.zig");
const fonts = @import("fonts.zig");
const ui = @import("ui.zig");

pub const Item = picker.Item;
pub const Picker = picker.Picker;
pub const Selection = picker.Selection;
const Part = disks.Part;
const eql = std.mem.eql;

pub const Kind = enum {
    select,
    input,
    confirm,
    partition,
    custom_part, // cfdisk action plus the EFI and root partition pickers
    info,
    net, // connectivity / Wi-Fi
    administrator,
    root_account,
    other_people,
    fonts, // the font keep list and the default sans / serif / mono
};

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

pub const Step = struct {
    key: []const u8,
    title: []const u8,
    kind: Kind,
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

/// The step, and its pick, holding the XKB option that switches between several
/// layouts.
pub const switch_key = "keyboard-switch";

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

/// The fixed wizard flow. partitions and custom are alternatives: the disk
/// strategy decides which is active (see stepActive).
pub fn steps() []const Step {
    const all = [_]Step{
        .{ .key = "keyboard", .title = i18n.t("Keyboard layout"), .kind = .select, .items = keymaps(), .desc = desc(&.{ i18n.t("The main layout is used on the console and the desktop."), i18n.t("Add more layouts to switch between them on the desktop.") }), .multi = .{ .tag = i18n.t("main"), .hint = i18n.t("enter main layout · tab add layout · / search") } },
        .{ .key = switch_key, .label = i18n.t("Switch key"), .title = i18n.t("Layout switch key"), .kind = .select, .items = switchKeys(app.arena), .numbered = true, .desc = desc(&.{i18n.t("Pick the keys that switch between them on the desktop.")}) },
        .{ .key = "locale", .title = i18n.t("System locale"), .kind = .select, .items = locales(), .desc = desc(&.{ i18n.t("Language and formats of the installed system."), i18n.t("Languages you do not keep are removed from it.") }), .multi = .{ .tag = i18n.t("main"), .hint = i18n.t("enter main language · tab keep extra · / search") } },
        .{ .key = "fonts", .title = i18n.t("Fonts"), .kind = .fonts, .desc = desc(&.{ i18n.t("Tab keeps a font; the rest are removed from the system."), i18n.t("s / r / m make it the default sans, serif or mono font.") }) },
        .{ .key = "timezone", .title = i18n.t("Time zone"), .kind = .select, .items = timezones(), .desc = desc(&.{i18n.t("Press / to search a Region/City or a fixed offset such as UTC-3.")}) },
        .{ .key = "network", .title = i18n.t("Network"), .kind = .net },
        .{ .key = "hardware", .title = i18n.t("Hardware"), .kind = .info },
        .{ .key = "diskpick", .title = i18n.t("Target disk"), .kind = .select, .items = diskItems(), .numbered = true, .desc = desc(&.{ i18n.t("Pick the disk to install onto."), i18n.t("Everything after this applies to it.") }) },
        // loadStep swaps in the picked disk's strategies.
        .{ .key = "disk", .title = i18n.t("Where to install"), .kind = .select, .items = diskStrategiesFor(.{}), .numbered = true, .desc = desc(&.{i18n.t("Nothing is erased until you confirm.")}) },
        .{ .key = "partitions", .title = i18n.t("Disk layout"), .kind = .partition },
        .{ .key = "custom", .title = i18n.t("Custom partition"), .kind = .custom_part },
        .{ .key = "hostname", .title = i18n.t("Hostname"), .kind = .input, .placeholder = default_hostname, .deflt = default_hostname, .desc = desc(&.{i18n.t("Letters, digits and dashes.")}) },
        .{ .key = "administrator", .title = i18n.t("Administrator account"), .kind = .administrator },
        .{ .key = "root-account", .title = i18n.t("Root account"), .kind = .root_account },
        .{ .key = "other-people", .title = i18n.t("Other people"), .kind = .other_people, .desc = desc(&.{i18n.t("Optional accounts for everyone else who uses this computer.")}) },
        .{ .key = "encryption", .title = i18n.t("Disk encryption"), .kind = .confirm, .desc = desc(&.{ i18n.t("Encrypt the root with LUKS?"), i18n.t("You type its passphrase at every boot.") }) },
        .{ .key = "review", .title = i18n.t("Review"), .kind = .confirm, .desc = desc(&.{i18n.t("Last safe point before the install starts.")}) },
    };
    // On the graphical relaunch (xkb.keymapRelaunch) the layout is already
    // chosen, so the wizard resumes after it.
    const skip: usize = if (app.getenv("VOID_KB_PRESET").len > 0) 1 else 0;
    return app.arena.dupe(Step, all[skip..]) catch app.oom();
}

/// A step's position in the flow, or null.
pub fn flowIndex(flow: []const Step, key: []const u8) ?usize {
    for (flow, 0..) |s, i| if (eql(u8, s.key, key)) return i;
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
    pick: Picker = .{},
    input: []const u8 = "",
    yes: bool = false,
    input_err: []const u8 = "",
    enc_stage: u8 = 0, // 0 ask · 1 passphrase · 2 confirm
    pass1: []const u8 = "", // first passphrase entry
    enc_err: []const u8 = "",
    picks: Picks = .{},
    /// The step under Review's cursor; the first row when empty or gone.
    review_sel: []const u8 = "",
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
    net_stage: u8 = 0, // 0 pick SSID · 1 Wi-Fi password
    net_err: []const u8 = "",
    fail_step: []const u8 = "",
    log_path: []const u8 = "",
    pw_hash: []const u8 = "",
    luks_pass: []const u8 = "",
    net_ssid: []const u8 = "",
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
    /// The whole-disk wipe gate: 0 idle, 1 typing "ERASE", 2 confirmed.
    wipe_stage: u8 = 0,
    erase_input: []const u8 = "",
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
            m.picks.put("keyboard", kb);
            // The relaunch file also carries the extra layouts and switch key.
            if (xkb.kbPreset(kb)) |p| {
                m.picks.putSel("keyboard", .{ .main = kb, .extras = p.extras });
                m.picks.put(switch_key, p.option);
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
        const s = m.cur();
        switch (s.kind) {
            .select => {
                var items = s.items;
                var disabled: []const []const u8 = &.{};
                if (eql(u8, s.key, "disk")) {
                    // The static step list was built before any disk was chosen.
                    const c = diskStrategyChoices(disks.sysDiskLayout(m.disk_dev));
                    items = c.items;
                    disabled = c.disabled;
                }
                // Keep the keyboard's own country's locales in front.
                if (eql(u8, s.key, "locale")) items = lists.promoteKbLocales(items, m.picks.get("keyboard"));
                m.pick = Picker.init(items, s.numbered);
                m.pick.disabled = disabled;
                m.pick.height = views.listRows(m);
                m.setMulti();
                if (eql(u8, s.key, switch_key)) m.pick.moveTo(m.picks.get(switch_key));
            },
            .partition => {
                m.disk_g = m.disk_total;
                m.resetLayoutChoices();
                m.lsel = 0;
                m.s_anim = 0;
                const dl = disks.sysDiskLayout(m.disk_dev);
                m.existing = dl.parts;
                m.gpt = dl.gpt;
                m.bitlocker = dl.bitlocker;
                m.resize_parts = &.{};
                m.carve_part = -1;
                m.carve_take_mib = 0;
                if (eql(u8, m.picks.get("disk"), "alongside")) {
                    // Every real partition is kept; reclaim is the probe's
                    // verified failed-install debris, whose space is freed.
                    m.kept = dl.parts;
                    m.free_g = dl.free_g;
                    m.reclaim = dl.leftovers;
                    m.reclaim_g = 0;
                    for (dl.leftovers) |p| m.reclaim_g += p.size;
                    m.region_start = dl.region_start;
                    m.region_end = dl.region_end;
                    m.probe_verdict = dl.probe_verdict;
                    m.probe_message = dl.probe_message;
                    m.esp_kind = dl.esp_kind;
                    m.existing_boot = dl.existing_boot;
                    m.esp_count = dl.esp_count;
                    m.esp_free_kib = dl.esp_free_kib;
                    // When nothing free covers the install, pre-select the largest
                    // shrinkable partition so that path is obvious.
                    m.resize_parts = disks.probeResize(m.disk_dev);
                    if (m.free_g + m.reclaim_g < min_root_gib + alongside_boot_gib) layout.selectDefaultCarve(m);
                } else {
                    m.kept = &.{};
                    m.reclaim = &.{};
                    m.reclaim_g = 0;
                    m.free_g = 0;
                    m.region_start = 0;
                    m.region_end = 0;
                    m.probe_verdict = "";
                    m.probe_message = "";
                    m.esp_kind = "";
                    m.existing_boot = "";
                    m.esp_free_kib = 0;
                }
                layout.clampSwapToLayout(m); // keep the default swap within the layout
            },
            .administrator, .root_account, .other_people => accounts.loadAccountsStep(m, s.key),
            .custom_part => custom.loadCustom(m),
            .fonts => fonts.loadFonts(m),
            .net => {
                m.net_online = net.netOnline();
                m.net_stage = 0;
                m.input = "";
                // A bundled image needs no network, and scanning only waits on
                // the radio.
                if (!m.net_online and !net.hasOfflineRepo()) {
                    m.pick = Picker.init(ssids(), true);
                    m.pick.height = 5;
                }
            },
            .input => {
                // Returning to a text step shows what was entered before.
                m.input = m.picks.get(s.key);
                m.input_err = "";
            },
            .confirm, .info => {
                m.input = "";
                m.yes = false;
                m.input_err = "";
                m.enc_stage = 0;
                m.pass1 = "";
                m.enc_err = "";
                m.wipe_stage = 0;
                m.erase_input = "";
                // Review needs the network only on a non-offline image.
                if (eql(u8, s.key, "review")) m.net_online = net.netOnline();
            },
        }
    }

    /// Restores a multi-select step's main pick and extras into the picker.
    pub fn setMulti(m: *Model) void {
        const s = m.cur();
        const mu = s.multi orelse return;
        m.pick.setMulti(.{ .sel = m.picks.sel(s.key), .main_tag = mu.tag, .hint = mu.hint });
    }

    /// The keyboard's XKB layouts, main first, without repeats, in a (ui.fa
    /// when rendering).
    pub fn xkbLayouts(m: *const Model, a: std.mem.Allocator) []const xkb.Xkb {
        var out: std.ArrayList(xkb.Xkb) = .empty;
        const extras = m.picks.extras("keyboard");
        outer: for (0..extras.len + 1) |i| {
            const c = if (i == 0) def(m.picks.get("keyboard"), default_keymap) else extras[i - 1];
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
        return def(m.picks.get(switch_key), default_switch_key);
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

    /// Opens the step `key`, used from Review to edit.
    pub fn jumpTo(m: *Model, key: []const u8) void {
        m.idx = flowIndex(m.flow, key) orelse return;
        m.loadStep();
    }

    /// A custom install shows the partition pickers instead of the guided
    /// layout; the switch key is asked only with two or more layouts.
    pub fn stepActive(m: *const Model, i: usize) bool {
        const key = m.flow[i].key;
        if (eql(u8, key, switch_key)) return m.xkbOptions().len > 0;
        const is_custom = eql(u8, m.picks.get("disk"), "custom");
        if (eql(u8, key, "partitions")) return !is_custom;
        if (eql(u8, key, "custom")) return is_custom;
        return true;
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

pub const ValidInput = struct { ok: bool, message: []const u8 = "" };

/// 1-63 letters, digits and dashes, not starting or ending with a dash.
pub fn isHostname(v: []const u8) bool {
    if (v.len == 0 or v.len > 63 or v[0] == '-' or v[v.len - 1] == '-') return false;
    for (v) |c| if (!std.ascii.isAlphanumeric(c) and c != '-') return false;
    return true;
}

/// Input validation for the text steps.
pub fn validInput(key: []const u8, v: []const u8) ValidInput {
    if (eql(u8, key, "hostname")) {
        if (isHostname(v)) return .{ .ok = true };
        return .{ .ok = false, .message = i18n.t("letters, digits, dashes, no leading or trailing dash") };
    }
    if (eql(u8, key, "username")) {
        if (accounts.validateAccountName(v, &.{})) |err| return .{ .ok = false, .message = err };
    }
    return .{ .ok = true };
}
