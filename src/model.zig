// model.zig: the wizard's state, its fixed steps, and moving between them.
// Each area's behaviour lives in its own file and is attached to Model below, so
// `m.availRoot()` reads the same wherever it is defined.
const std = @import("std");
const app = @import("app.zig");
const i18n = @import("i18n.zig");
const system = @import("system.zig");
const spring = @import("spring.zig");
const accounts = @import("accounts.zig");
const custom = @import("custom.zig");
const layout = @import("layout.zig");
const views = @import("views.zig");
const part_view = @import("part_view.zig");
const install = @import("install.zig");
const picker = @import("picker.zig");
const fonts = @import("fonts.zig");

pub const Item = picker.Item;
pub const Picker = picker.Picker;
const Part = system.Part;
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
    /// A multi-select list: enter picks the main item, tab keeps extras (stored
    /// under extraKey). The two strings are the main tag and the status hint.
    multi: ?struct { tag: []const u8, hint: []const u8 } = null,
};

/// Where a multi-select step keeps its extras: a space list.
pub fn extraKey(key: []const u8) []const u8 {
    if (eql(u8, key, "keyboard")) return "keyboard-extra";
    if (eql(u8, key, "locale")) return "locale-extra";
    return app.join(&.{ key, "-extra" });
}

/// The pick that holds the XKB option switching between several layouts.
pub const switch_key = "keyboard-switch";

/// The layout switch keys, the usual one first (XKB option names).
pub fn switchKeys() []const Item {
    return dupeItems(&.{
        .{ .key = "grp:win_space_toggle", .label = "Super+Space", .hint = i18n.t("recommended") },
        .{ .key = "grp:alt_shift_toggle", .label = "Alt+Shift" },
        .{ .key = "grp:ctrl_shift_toggle", .label = "Ctrl+Shift" },
        .{ .key = "grp:caps_toggle", .label = "Caps Lock", .hint = i18n.t("Caps Lock no longer locks capitals") },
    });
}

/// Splits a space list into its words.
pub fn words(s: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, s, ' ');
    while (it.next()) |w| app.append([]const u8, &out, w);
    return out.items;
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
    const r = system.sysKeymaps();
    if (r.len > 0) return r;
    return dupeItems(&.{
        .{ .key = "us", .label = "US (QWERTY)" }, .{ .key = "uk", .label = "United Kingdom" },
        .{ .key = "de", .label = "German" },      .{ .key = "fr", .label = "French (AZERTY)" },
        .{ .key = "es", .label = "Spanish" },     .{ .key = "it", .label = "Italian" },
        .{ .key = "dvorak", .label = "Dvorak" },  .{ .key = "colemak", .label = "Colemak" },
    });
}

fn locales() []const Item {
    const r = system.sysLocales();
    if (r.len > 0) return r;
    return dupeItems(&.{
        .{ .key = "en_US.UTF-8", .label = "English (US)" }, .{ .key = "en_GB.UTF-8", .label = "English (UK)" },
        .{ .key = "de_DE.UTF-8", .label = "German" },       .{ .key = "fr_FR.UTF-8", .label = "French" },
        .{ .key = "es_ES.UTF-8", .label = "Spanish" },
    });
}

fn timezones() []const Item {
    const r = system.sysTimezones();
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
pub fn diskStrategiesFor(dl: system.DiskLayout) []const Item {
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
pub fn diskStrategyChoices(dl: system.DiskLayout) Choices {
    const blocked = dl.parts.len > 0 and alongsideBlockReason(dl).len > 0;
    return .{ .items = diskStrategiesFor(dl), .disabled = if (blocked) &.{"alongside"} else &.{} };
}

/// Why alongside cannot run on this disk at all, "" when it can. Mirrors the
/// layout step's hard blocks.
fn alongsideBlockReason(dl: system.DiskLayout) []const u8 {
    if (!dl.gpt) return i18n.t("needs a GPT disk");
    if (eql(u8, dl.probe_verdict, "no-esp")) return i18n.t("no EFI system partition");
    if (eql(u8, dl.probe_verdict, "error")) return i18n.t("disk probe failed");
    return "";
}

fn disks() []const Item {
    const r = system.sysDisks();
    if (r.len > 0) return r;
    return dupeItems(&.{.{ .key = "/dev/vda", .label = "/dev/vda", .hint = "virtual disk" }});
}

pub fn ssids() []const Item {
    const r = system.sysSSIDs();
    if (r.len > 0) return r;
    return dupeItems(&.{.{ .key = "", .label = i18n.t("No networks found"), .hint = i18n.t("move closer or use ethernet") }});
}

/// The fixed wizard flow. partitions and custom are alternatives: the disk
/// strategy decides which is active (see stepActive).
pub fn steps() []const Step {
    const all = [_]Step{
        .{ .key = "keyboard", .title = i18n.t("Keyboard layout"), .kind = .select, .items = keymaps(), .desc = desc(&.{ i18n.t("The main layout is used on the console and the desktop."), i18n.t("Add more layouts to switch between them on the desktop.") }), .multi = .{ .tag = i18n.t("main"), .hint = i18n.t("enter main layout · tab add layout · / search") } },
        .{ .key = "locale", .title = i18n.t("System locale"), .kind = .select, .items = locales(), .desc = desc(&.{ i18n.t("Language and formats of the installed system."), i18n.t("Languages you do not keep are removed from it.") }), .multi = .{ .tag = i18n.t("main"), .hint = i18n.t("enter main language · tab keep extra · / search") } },
        .{ .key = "fonts", .title = i18n.t("Fonts"), .kind = .fonts, .desc = desc(&.{ i18n.t("Tab keeps a font; the rest are removed from the system."), i18n.t("s / r / m make it the default sans, serif or mono font.") }) },
        .{ .key = "timezone", .title = i18n.t("Time zone"), .kind = .select, .items = timezones(), .desc = desc(&.{i18n.t("Press / to search a Region/City or a fixed offset such as UTC-3.")}) },
        .{ .key = "network", .title = i18n.t("Network"), .kind = .net },
        .{ .key = "hardware", .title = i18n.t("Hardware"), .kind = .info },
        .{ .key = "diskpick", .title = i18n.t("Target disk"), .kind = .select, .items = disks(), .numbered = true, .desc = desc(&.{ i18n.t("Pick the disk to install onto."), i18n.t("Everything after this applies to it.") }) },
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
    // On the graphical relaunch (system.keymapRelaunch) the layout is already
    // chosen, so the wizard resumes at locale.
    const skip: usize = if (app.getenv("VOID_KB_PRESET").len > 0) 1 else 0;
    return app.arena.dupe(Step, all[skip..]) catch app.oom();
}

/// A step's position in the flow, or null.
pub fn flowIndex(flow: []const Step, key: []const u8) ?usize {
    for (flow, 0..) |s, i| if (eql(u8, s.key, key)) return i;
    return null;
}

/// The choices made so far, by step key. A missing key reads as "".
pub const Picks = struct {
    keys: std.ArrayList([]const u8) = .empty,
    values: std.ArrayList([]const u8) = .empty,

    pub fn get(p: Picks, key: []const u8) []const u8 {
        for (p.keys.items, p.values.items) |k, v| if (eql(u8, k, key)) return v;
        return "";
    }

    /// value must outlive the model (see app.keep).
    pub fn put(p: *Picks, key: []const u8, value: []const u8) void {
        for (p.keys.items, 0..) |k, i| {
            if (eql(u8, k, key)) {
                p.values.items[i] = value;
                return;
            }
        }
        app.append([]const u8, &p.keys, key);
        app.append([]const u8, &p.values, value);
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
    kb_stage: u8 = 0, // keyboard: 0 layouts · 1 switch key (2+ layouts)
    pass1: []const u8 = "", // first passphrase entry
    enc_err: []const u8 = "",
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
    resize_parts: []const system.ResizePart = &.{},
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
            if (system.kbPreset(kb)) |p| {
                m.picks.put(extraKey("keyboard"), p.extras);
                m.picks.put(switch_key, p.option);
            }
        }
        const hw = system.ensureHW();
        m.hw_ok = hw.ok;
        m.hw_bios = hw.bios;
        m.hw_secure_boot = hw.secure_boot;
        m.hw_cpu = hw.cpu;
        m.hw_gpu = hw.gpu;
        m.hw_mem = hw.mem;
        m.hw_fw = hw.fw;
        m.hw_disk = hw.disk;
        const d = system.sysDisks();
        if (d.len > 0) {
            m.disk_dev = d[0].key;
            m.disk_total = system.sysDiskSize(d[0].key);
            m.disk_bytes = system.sysDiskBytes(d[0].key);
        } else {
            m.disk_hint = system.diskHint();
        }
        m.net_online = system.netOnline();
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
                    const c = diskStrategyChoices(system.sysDiskLayout(m.disk_dev));
                    items = c.items;
                    disabled = c.disabled;
                }
                // Keep the keyboard's own country's locales in front.
                if (eql(u8, s.key, "locale")) items = system.promoteKbLocales(items, m.picks.get("keyboard"));
                m.pick = Picker.init(items, s.numbered);
                m.pick.disabled = disabled;
                m.pick.height = m.listRows();
                m.kb_stage = 0;
                m.setMulti();
            },
            .partition => {
                m.disk_g = m.disk_total;
                m.resetLayoutChoices();
                m.lsel = 0;
                m.s_anim = 0;
                const dl = system.sysDiskLayout(m.disk_dev);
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
                    m.resize_parts = system.probeResize(m.disk_dev);
                    if (m.free_g + m.reclaim_g < min_root_gib + alongside_boot_gib) m.selectDefaultCarve();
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
                m.clampSwapToLayout(); // keep the default swap within the layout
            },
            .administrator, .root_account, .other_people => m.loadAccountsStep(s.key),
            .custom_part => m.loadCustom(),
            .fonts => m.loadFonts(),
            .net => {
                m.net_online = system.netOnline();
                m.net_stage = 0;
                m.input = "";
                // A bundled image needs no network, and scanning only waits on
                // the radio.
                if (!m.net_online and !system.hasOfflineRepo()) {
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
                if (eql(u8, s.key, "review")) m.net_online = system.netOnline();
            },
        }
    }

    /// Restores a multi-select step's main pick and extras into the picker.
    pub fn setMulti(m: *Model) void {
        const s = m.cur();
        const mu = s.multi orelse return;
        m.pick.setMulti(m.picks.get(s.key), words(m.picks.get(extraKey(s.key))), mu.tag, mu.hint);
    }

    /// The keyboard's XKB layouts, main first, without repeats.
    pub fn xkbLayouts(m: *const Model) []const system.Xkb {
        var codes: std.ArrayList([]const u8) = .empty;
        app.append([]const u8, &codes, def(m.picks.get("keyboard"), default_keymap));
        for (words(m.picks.get(extraKey("keyboard")))) |w| app.append([]const u8, &codes, w);
        var out: std.ArrayList(system.Xkb) = .empty;
        outer: for (codes.items) |c| {
            const x = system.xkbFromKeymap(c);
            for (out.items) |o| {
                if (eql(u8, o.layout, x.layout) and eql(u8, o.variant, x.variant)) continue :outer;
            }
            app.append(system.Xkb, &out, x);
        }
        return out.items;
    }

    /// The XKB option that switches layouts; "" with a single layout.
    pub fn xkbOptions(m: *const Model) []const u8 {
        if (m.xkbLayouts().len < 2) return "";
        return def(m.picks.get(switch_key), switchKeys()[0].key);
    }

    /// Shows the switch-key list, with the cursor on the current choice.
    pub fn openSwitchKeys(m: *Model) void {
        m.kb_stage = 1;
        m.pick = Picker.init(switchKeys(), true);
        m.pick.height = m.listRows();
        const cur_key = m.picks.get(switch_key);
        for (m.pick.items, 0..) |it, i| {
            if (eql(u8, it.key, cur_key)) m.pick.cursor = @intCast(i);
        }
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
        while (m.idx > 0) {
            m.idx -= 1;
            if (m.stepActive(m.idx)) {
                m.loadStep();
                return;
            }
        }
    }

    /// Jumps to the n-th active step (0-based), used from Review to edit.
    pub fn jumpToActive(m: *Model, n: i64) void {
        var c: i64 = 0;
        for (0..m.flow.len) |i| {
            if (!m.stepActive(i)) continue;
            if (c == n) {
                m.idx = i;
                m.loadStep();
                return;
            }
            c += 1;
        }
    }

    /// A custom install shows the partition pickers instead of the guided
    /// layout.
    pub fn stepActive(m: *const Model, i: usize) bool {
        const key = m.flow[i].key;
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

    // accounts.zig
    pub const loadAccountsStep = accounts.loadAccountsStep;
    pub const resetPersonForm = accounts.resetPersonForm;
    pub const accountsTyping = accounts.accountsTyping;
    pub const validateUniqueAccountName = accounts.validateUniqueAccountName;
    pub const adminAccountKey = accounts.adminAccountKey;
    pub const administratorValid = accounts.administratorValid;
    pub const commitAdministrator = accounts.commitAdministrator;
    pub const rootAccountKey = accounts.rootAccountKey;
    pub const otherPeopleKey = accounts.otherPeopleKey;
    pub const administratorBody = accounts.administratorBody;
    pub const rootAccountBody = accounts.rootAccountBody;
    pub const otherPeopleBody = accounts.otherPeopleBody;
    pub const accountsEnv = accounts.accountsEnv;

    // fonts.zig
    pub const loadFonts = fonts.loadFonts;
    pub const fontsKey = fonts.fontsKey;
    pub const fontState = fonts.fontState;
    pub const fontsBody = fonts.fontsBody;
    pub const fontsEnv = fonts.fontsEnv;
    pub const fontsReview = fonts.fontsReview;

    // custom.zig
    pub const loadCustom = custom.loadCustom;
    pub const rescanCustom = custom.rescanCustom;
    pub const customBlockReason = custom.customBlockReason;
    pub const customEnv = custom.customEnv;
    pub const openCustomPicker = custom.openCustomPicker;
    pub const customKey = custom.customKey;
    pub const customBody = custom.customBody;
    pub const customHints = custom.customHints;
    pub const customReviewLines = custom.customReviewLines;

    // layout.zig
    pub const keptG = layout.keptG;
    pub const diskPopulated = layout.diskPopulated;
    pub const freeAlongside = layout.freeAlongside;
    pub const carveFloorMiB = layout.carveFloorMiB;
    pub const carveCeilMiB = layout.carveCeilMiB;
    pub const carveDefaultMiB = layout.carveDefaultMiB;
    pub const carveablePart = layout.carveablePart;
    pub const carveUI = layout.carveUI;
    pub const carving = layout.carving;
    pub const carveTakeG = layout.carveTakeG;
    pub const hasCarveable = layout.hasCarveable;
    pub const selectDefaultCarve = layout.selectDefaultCarve;
    pub const carveScrub = layout.carveScrub;
    pub const needsEraseAck = layout.needsEraseAck;
    pub const espMode = layout.espMode;
    pub const availRoot = layout.availRoot;
    pub const swapCeil = layout.swapCeil;
    pub const clampSwapToLayout = layout.clampSwapToLayout;
    pub const layoutRows = layout.layoutRows;
    pub const rowSpec = layout.rowSpec;
    pub const setRow = layout.setRow;
    pub const partKey = layout.partKey;
    pub const partBlockReason = layout.partBlockReason;
    pub const partReady = layout.partReady;
    pub const reviewBlockReason = layout.reviewBlockReason;
    pub const layoutSummary = layout.layoutSummary;
    pub const layoutSegs = layout.layoutSegs;
    pub const newSegs = layout.newSegs;
    pub const existingSegs = layout.existingSegs;
    pub const mapSegs = layout.mapSegs;
    pub const selSeg = layout.selSeg;

    // views.zig
    pub const railFits = views.railFits;
    pub const innerW = views.innerW;
    pub const listRows = views.listRows;
    pub const view = views.view;
    pub const fittedFrame = views.fittedFrame;
    pub const onConfirmScreen = views.onConfirmScreen;
    pub const frameWizard = views.frameWizard;
    pub const frameWithFooter = views.frameWithFooter;
    pub const header = views.header;
    pub const headerProgress = views.headerProgress;
    pub const welcomeFrame = views.welcomeFrame;
    pub const viewIntro = views.viewIntro;
    pub const viewWizard = views.viewWizard;
    pub const infoBody = views.infoBody;
    pub const fwCell = views.fwCell;
    pub const biosBlocked = views.biosBlocked;
    pub const hwGateLines = views.hwGateLines;
    pub const helpBody = views.helpBody;
    pub const activeTotal = views.activeTotal;
    pub const activePos = views.activePos;
    pub const rail = views.rail;
    pub const confirmButtons = views.confirmButtons;
    pub const reviewBody = views.reviewBody;
    pub const eraseAckLines = views.eraseAckLines;
    pub const stepLog = views.stepLog;
    pub const viewCentered = views.viewCentered;
    pub const viewDone = views.viewDone;
    pub const viewFailed = views.viewFailed;
    pub const footer = views.footer;

    // part_view.zig
    pub const partBody = part_view.partBody;
    pub const netBody = part_view.netBody;
    pub const diskBar = part_view.diskBar;

    // install.zig
    pub const installEnv = install.installEnv;
    pub const installEnvChecked = install.installEnvChecked;
    pub const failInstall = install.failInstall;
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
