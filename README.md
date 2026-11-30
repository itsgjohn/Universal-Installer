# Void installer TUI

The full-screen installer on the Void live USB. It collects the install choices
and hands them to a POSIX sh backend. Written in Zig 0.17.1 with no third-party
packages; a fork of Ryoku's installer front-end (see `NOTICE`, GPL-3.0 in
`LICENSE`), first adapted in Go (`../installer-tui/`, kept as reference).

**Status: UI only.** Every backend stage is a placeholder. Nothing writes to a
disk except `cfdisk`, when you run it from the Custom partition screen.

## Run it

```
cd Universal-Installer
sh dev/demo.sh                 # the wizard against a disk image (development)
zig build run --cache-dir /tmp/zig-cache --prefix /tmp/zig-out -- snapshot
zig fmt --check . && zig build test --cache-dir /tmp/zig-cache
sh dev/test-backend.sh         # backend functions (also SH=dash)
zig build -Doptimize=ReleaseSafe --cache-dir /tmp/zig-cache --prefix /tmp/zig-out
```

Always pass `--cache-dir`, or `.zig-cache/` is created here. The result is
`/tmp/zig-out/bin/void-installer`, a static x86_64 binary that needs no libc.
`snapshot` renders every screen to stdout.
The tests compare frames with `testdata/golden/`. After an intended screen
change, `VOID_UPDATE_GOLDEN=1 zig build test --cache-dir /tmp/zig-cache`
rewrites them; review the difference.

### The demo

`dev/demo.sh` creates a sparse 64 GiB image at `../.demo/disk.img`, puts
stand-in `lsblk`, `blockdev` and `blkid` commands on `PATH` that report only that
image (and a `curl` that reports "online" without sending anything), then builds
and runs the installer. `cfdisk` is the real one. `../.demo` is deleted on exit.
A failed demo install saves its log to `/var/log/void-install.log`.

Running the binary directly is for the live system: `cfdisk` acts on whatever
disk you picked. In development, only ever point it at a disk image.

| Variable | Effect |
| --- | --- |
| `VOID_BACKEND` | Backend to run. Default: `backend/void-install-backend` under the current directory, else `void-install-backend` on `PATH`. |
| `VOID_DEV_UEFI=1` | Treat the machine as UEFI. For containers, which hide `/sys/firmware/efi`. |
| `VOID_HOOK_DELAY` | Seconds each placeholder stage pauses (default 1). |
| `VOID_ASCII=1` | Plain ASCII glyphs. |
| `VOID_SESSION=graphical`, `VOID_XKB`, `VOID_KB_PRESET` | Used by a Wayland kiosk session to relaunch under the chosen keyboard layout (see Keyboard relaunch). |
| `VOID_FONT_CATALOG` | A font catalog file to use instead of the built-in one (unreadable: error). |
| `ZIG_CACHE_DIR`, `ZIG_PREFIX` | `dev/demo.sh` only: build directories (default `/tmp/zig-cache`, `/tmp/zig-out`). |

## Files

All sources are in `src/`.

| Files | Contents |
| --- | --- |
| `main.zig`, `update.zig` | The event loop (keyboard, signals, timers, backend output) and what each event does. |
| `model.zig`, `layout.zig`, `install.zig` | Wizard state, the step list (`model.steps`) and picks keys (`model.pickKey`), layout math, install stages and log. |
| `screen.zig`, `screens/<id>.zig` | `StepId` and the dispatch to one file per wizard step (see Wizard steps). `screens/list.zig` and `common.zig` are shared helpers. |
| `ui.zig`, `banner.zig`, `picker.zig`, `views.zig`, `part_view.zig` | Palette, widgets, the frame, rail and install screens, and the disk step bodies. `ui.product_name` is the product name; the block-art wordmarks in `banner.zig` spell it too. |
| `custom.zig` | Custom partition screen, its validation and environment. |
| `fonts.zig` | The Fonts step's logic and body. |
| `lists.zig`, `xkb.zig` | Keymap, locale and time zone lists; XKB rules, the console to XKB mapping and the relaunch file. |
| `disks.zig`, `net.zig`, `hardware.zig` | Disk and backend probes; Wi-Fi and connectivity; the hardware probe and reboot or power-off. |
| `catalog.zig`, `strings.zig` | The font catalog parser; text helpers shared by the files above. |
| `app.zig` | Commands, files and environment, where tests replace the outside world. |
| `stream.zig` | The backend's process group and its output. |
| `accounts.zig`, `password.zig` | Account screens; in-process sha512-crypt. |
| `term.zig`, `keys.zig`, `color.zig` | Raw mode, drawing, input, and colour reduction for the console. |
| `style.zig`, `width.zig`, `width_table.zig`, `spring.zig`, `fuzzy.zig` | The small libraries the screens use. |
| `snapshot.zig` | Fixture frames for `snapshot`. |
| `i18n.zig` | English-only shim; strings stay wrapped for later translation. |
| `*_test.zig`, `testing.zig`, `tests.zig` | Tests and their setup. |

Elsewhere: `backend/` is the backend and its stage hooks. `data/fonts.tsv` is
the font catalog. `testdata/golden/` holds the frames and library outputs the
tests compare against, first recorded from the Go version
(`dev/goref/main.go` shows how). `dev/test-backend.sh` tests the backend's keep
lists. `dev/gen-width-table.sh` regenerates `src/width_table.zig`.

## Wizard steps

Each step's behaviour is in `src/screens/<id>.zig`: how it loads, handles keys,
draws its card and footer, when it is active, and its own fields (`State`, kept
at `m.screens.<id>`). The header of `src/screen.zig` lists these and their
defaults. A step shares data with others only through `m.picks` and the probe
results on `Model`.

To change a step, edit its file. To add one:

1. `screen.zig`: add it to `StepId` and to the `Screen` switch.
2. `screens/<id>.zig`: at least `icon`, `key`, `body` and `hints`.
3. `model.zig`: add its entry to `steps()`, in flow order.
4. `screens/review.zig`: add it to `review_order` and give it a row in `rows`.
   Nothing checks this: a step left out has no Review row.
5. If the backend needs the choice, add it in `install.zig`.

## Flow

welcome → keyboard → switch key (2+ layouts) → locale → fonts → time zone →
network → hardware → target disk → where to install → disk layout *or* custom
partition → hostname → administrator → root account → other people →
encryption → review → install →
done

On Review, `↑↓` or `j`/`k` moves over the rows and `enter` edits the step under
the cursor while No is selected. `←→` or `y` selects Yes, and `enter` then
installs; moving the cursor selects No again.

## Keyboard, languages and fonts

The installed system keeps only what is chosen here. The installer records the
choices; the Image project's prune tool removes the rest on every deployment.

- **Keyboard**: `enter` picks the main layout, which is also the console keymap.
  `tab` (or `space` outside a search) adds more layouts. With two or more
  distinct XKB layouts, the next step, "Switch key", asks for the keys that
  switch between them: Super+Space (default), Alt+Shift, Ctrl+Shift or Caps
  Lock. `esc` there returns to the layouts. With one layout the step is left out
  and nothing is sent.
- **Locale**: `enter` picks the main language, `tab` or `space` keeps extras.
- In both lists `/` searches, and kept entries move to the top.
- **Fonts**: families grouped as Sans, Serif, Monospace, CJK / script and
  Emoji / symbols. `tab` or `space` keeps one; `s`, `r` and `m` make it the
  default sans, serif or mono font, if it is of that kind. A default is always
  kept. The catalog's suggested fonts and those of the chosen languages'
  scripts start ticked; unticking one lasts when you come back to the step.

### Where the lists come from

| List | Read from | Fallback |
| --- | --- | --- |
| Console keymaps | `/usr/share/kbd/keymaps/**/*.map.gz` | `localectl list-keymaps` |
| XKB layouts and variants | `/usr/share/X11/xkb/rules/base.lst` | `localectl` |
| Locales (UTF-8) | `/usr/share/i18n/SUPPORTED`, then `/etc/default/libc-locales` | `locale -a` |
| Time zones | `/usr/share/zoneinfo` | `timedatectl list-timezones` |

The paths are in `app.paths` (`src/app.zig`).

### Font catalog

`data/fonts.tsv` lists the families offered, with their Void package, kinds,
languages and starting state (`sans`, `serif`, `mono`, `keep` or `-`); the file
header describes the format. Only packages from the Void main repository belong
in it.

The TUI has a copy built in, and `VOID_FONT_CATALOG` replaces it. The TUI reads
the catalog once at startup; a `VOID_FONT_CATALOG` that cannot be read stops it
with an error instead of falling back to the built-in copy. A rebuild is needed
to update the built-in copy. The backend does not read the catalog: it takes the
packages from `VOID_FONT_PACKAGES`.

### Keyboard relaunch

A kiosk session (`VOID_SESSION=graphical`) cannot change layout while running.
If the main layout differs from the active one (`VOID_XKB`), the installer
writes `/tmp/void-xkb` and exits. The file has one value per line: console
keymap, XKB layout, XKB variant, extra keymaps (space list) and switch key. The
session reads the first three, relaunches with that layout and sets
`VOID_KB_PRESET` to the console keymap; the installer then reads the last two
back, skips the keyboard step and, with two or more layouts, starts at the
switch key. The saved switch key is the default (or an earlier pick), because
the relaunch happens before that step.

## Where to install

- **Whole disk**: sizes are set on the layout screen (ESP, swapfile).
- **Alongside**: uses free space or shrinks a partition, based on the backend's
  probes. The placeholder backend reports the probe as unimplemented, so this
  option is dimmed for now.
- **Custom partition**: run `cfdisk`, then pick
  - the EFI partition: must have the EFI System type, and a FAT filesystem
    unless "Format EFI" (off by default) is on;
  - the root partition: always reformatted; at least 20 GiB; not an ESP and not
    the EFI partition.

  A selection is cleared if `cfdisk` changed that partition.

## Safety gates

- UEFI only: a BIOS boot cannot get past the hardware screen. Secure Boot only
  shows a note.
- The disk the live system booted from is hidden.
- A populated whole disk, any custom install and an alongside install that frees
  leftovers require typing `ERASE` on Review.
- Review also blocks when there is no network and no offline repository.
- During the install, `ctrl+c` must be pressed twice to abort.

## Backend contract

The TUI runs the backend with the choices in its environment. The backend prints
a log; `@@STEP <id>` advances the progress panel and `@@DONE` ends the log. A
non-zero exit shows the failure screen, and the log is saved to
`/var/log/void-install.log`.

Stages, run in order from `backend/hooks/NN-<id>.sh`: `preflight`, `partition`,
`filesystems`, `mount`, `deploy-image`, `configure`, `accounts`, `bootloader`,
`finish`. The ids must match `stages` in `src/install.zig` (a test checks it).
Each hook runs in its own shell, so state is passed through files or the mount
tree, not variables. Hooks source `backend/lib.sh`; `log_env` masks secrets.

`configure` also logs, without writing them, the files built from the keyboard,
language and font choices:

| File | Content (`backend/lib.sh`) |
| --- | --- |
| `/etc/void/keep.d/locales` | `keep_locales`: chosen locales, plus `C`, `POSIX`, `en_US.UTF-8`. |
| `/etc/void/keep.d/keymaps` | `keep_keymaps`: console keymap and XKB layouts, plus `us`. |
| `/etc/void/keep.d/fonts` | `keep_fonts`: the packages in `VOID_FONT_PACKAGES`, which includes the default fonts'. Not written when empty. |
| `/etc/fonts/local.conf` | `font_conf`: fontconfig preferences for the default fonts. |

A keep file has a comment line, then one entry per line. A name with characters
outside `A-Za-z0-9_.@+-` fails the stage.

Probes: `probe alongside <disk>` prints `region <start> <end> <MiB>`,
`verdict <ok|none|no-gpt|no-esp|create-esp|error>`, `message <text>` and
optionally `esp_kind`, `existing_boot`, `esp_count`, `esp_free_kib`,
`leftover <dev> <label> <MiB>`. `probe resize <disk>` prints one line per
partition: `part <dev> <n> <fs> <label|-> <sizeMiB> <usedMiB> <minMiB> <yes|no>
<reason>`.

### Environment

| Variable | Value |
| --- | --- |
| `VOID_DISK` | Target disk. |
| `VOID_STRATEGY` | `whole`, `alongside` or `custom`. Empty must be refused. |
| `VOID_EFI_PART`, `VOID_ROOT_PART` | custom only: partition devices. |
| `VOID_EFI_FORMAT` | custom only: `1` to format the ESP. |
| `VOID_ESP_GIB`, `VOID_SWAP_GIB` | whole and alongside. |
| `VOID_ESP_MODE` | `auto`, `shared` or `dedicated`. |
| `VOID_REGION_START`, `VOID_REGION_END` | alongside, free region in sectors. |
| `VOID_RESIZE_PART`, `VOID_RESIZE_TAKE_MIB` | alongside, shrink request (instead of a region). |
| `VOID_WIPE_CONFIRMED=1` | `ERASE` was typed (whole, custom), or a retry of a blank disk. |
| `VOID_RECLAIM_LEFTOVERS=1` | alongside: leftovers may be removed. |
| `VOID_HOSTNAME`, `VOID_TIMEZONE` | System settings. Time zone may be `auto`. |
| `VOID_LOCALE` | Main locale. |
| `VOID_EXTRA_LOCALES` | Other locales to keep, space list; may be empty. |
| `VOID_LANG` | The installer's own language. |
| `VOID_KEYMAP` | Console keymap (the main layout). |
| `VOID_XKB_LAYOUT`, `VOID_XKB_VARIANT` | Comma lists, main layout first, one variant slot per layout. |
| `VOID_XKB_OPTIONS` | The switch key (`grp:…`); empty with one layout. |
| `VOID_FONT_PACKAGES` | Font packages to keep, space list. |
| `VOID_FONT_SANS`, `VOID_FONT_SERIF`, `VOID_FONT_MONO` | Default families, as named in the catalog. |
| `VOID_USERNAME`, `VOID_FULLNAME`, `VOID_PASSWORD_HASH` | Administrator. |
| `VOID_ROOT_MODE`, `VOID_ROOT_PASSWORD_HASH` | `locked` or `password`. |
| `VOID_EXTRA_USERS_FILE` | Private TSV of other accounts. |
| `VOID_HOME_LIMIT_BYTES` | Optional; no screen sets it yet. |
| `VOID_ENCRYPT=1`, `VOID_LUKS_PASSPHRASE` | Encryption requested. |
| `VOID_ONLINE`, `VOID_OFFLINE_REPO` | `0` plus a path when the live medium has a repository. |
