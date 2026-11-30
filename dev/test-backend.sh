#!/bin/sh
# Tests the backend's keep-list functions and the configure hook's log.
#   sh dev/test-backend.sh          uses sh
#   SH=dash sh dev/test-backend.sh  uses another shell
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
SH=${SH:-sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Start from a clean environment, whatever the caller exported.
for name in $(env | sed -n 's/^\(VOID_[A-Z0-9_]*\)=.*/\1/p'); do
	unset "$name"
done

passed=0
failed=0
ok() { passed=$((passed + 1)); }
bad() {
	failed=$((failed + 1))
	echo "FAIL: $1"
}

# run <function> [VAR=value]... calls a lib.sh function in $tmp/work, so a stray
# glob or file would show. Sets $out, $err and $status.
mkdir "$tmp/work"
: >"$tmp/work/stray-file"
run() {
	fn=$1
	shift
	status=0
	out=$(cd "$tmp/work" && env VOID_FONT_CATALOG="$root/data/fonts.tsv" "$@" \
		"$SH" -c 'set -eu; . "$1"; "$2"' test "$root/backend/lib.sh" "$fn" \
		2>"$tmp/err") || status=$?
	err=$(cat "$tmp/err")
}

# is <name> <line>... expects success and exactly these lines.
is() {
	name=$1
	shift
	want=
	[ $# -eq 0 ] || want=$(printf '%s\n' "$@")
	if [ "$status" -eq 0 ] && [ "$out" = "$want" ]; then
		ok
	else
		bad "$name (status $status): $out $err"
	fi
}

# refused <name> <message> expects a failure naming the problem and no output.
refused() {
	case $err in
	*"$2"*)
		if [ "$status" -ne 0 ] && [ -z "$out" ]; then
			ok
			return
		fi
		;;
	esac
	bad "$1 (status $status): $out $err"
}

head='# Written by the installer.'

run keep_locales VOID_LOCALE=de_DE.UTF-8 'VOID_EXTRA_LOCALES=fr_FR.UTF-8 ca_ES@valencia'
is "locales: main, extras, rescue" "$head" de_DE.UTF-8 fr_FR.UTF-8 ca_ES@valencia C POSIX en_US.UTF-8
run keep_locales VOID_LOCALE=en_US.UTF-8 VOID_EXTRA_LOCALES=en_US.UTF-8
is "locales: no duplicates" "$head" en_US.UTF-8 C POSIX
run keep_locales
is "locales: rescue only" "$head" C POSIX en_US.UTF-8
run keep_locales 'VOID_LOCALE=*'
refused "locales: a glob is refused" 'bad name: *'
run keep_locales VOID_LOCALE=de_DE.UTF-8 'VOID_EXTRA_LOCALES=../x'
refused "locales: a path is refused" 'bad name: ../x'

run keep_keymaps VOID_KEYMAP=de-latin1 VOID_XKB_LAYOUT=de,us,ru VOID_XKB_VARIANT=nodeadkeys,,phonetic
is "keymaps: console, layouts, rescue" "$head" de-latin1 de us ru
run keep_keymaps VOID_KEYMAP=us VOID_XKB_LAYOUT=us
is "keymaps: no duplicates" "$head" us
run keep_keymaps
is "keymaps: rescue only" "$head" us
run keep_keymaps 'VOID_XKB_LAYOUT=de,[a-z]'
refused "keymaps: a glob is refused" 'bad name: [a-z]'

run keep_fonts
is "fonts: nothing chosen, empty"
run keep_fonts 'VOID_FONT_PACKAGES=font-inter Fonts-TLWG font-inter'
is "fonts: ticked packages" "$head" font-inter Fonts-TLWG
run keep_fonts VOID_FONT_PACKAGES=font-hack-ttf 'VOID_FONT_SANS=Inter' \
	'VOID_FONT_SERIF=Noto Serif' 'VOID_FONT_MONO=Hack'
is "fonts: defaults add their packages" "$head" font-hack-ttf font-inter noto-fonts-ttf
run keep_fonts 'VOID_FONT_SANS=Noto Sans'
is "fonts: a default alone" "$head" noto-fonts-ttf
run keep_fonts 'VOID_FONT_SANS=No Such Font'
refused "fonts: unknown default" 'not in the catalog: No Such Font'
run keep_fonts 'VOID_FONT_SANS=Noto'
refused "fonts: part of a name" 'not in the catalog: Noto'
run keep_fonts 'VOID_FONT_PACKAGES=font-*'
refused "fonts: a glob is refused" 'bad name: font-*'
run keep_fonts VOID_FONT_SANS=Inter VOID_FONT_CATALOG="$tmp/missing"
refused "fonts: missing catalog" 'catalog not readable'

run font_conf
is "fontconfig: nothing chosen, empty"
run font_conf VOID_FONT_SANS=Inter 'VOID_FONT_MONO=Noto Sans Mono'
is "fontconfig: chosen defaults only" \
	'<?xml version="1.0"?>' \
	'<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">' \
	'<!-- Written by the installer: the default fonts. -->' \
	'<fontconfig>' \
	'  <alias>' \
	'    <family>sans-serif</family>' \
	'    <prefer><family>Inter</family></prefer>' \
	'  </alias>' \
	'  <alias>' \
	'    <family>monospace</family>' \
	'    <prefer><family>Noto Sans Mono</family></prefer>' \
	'  </alias>' \
	'</fontconfig>'
if command -v xmllint >/dev/null; then
	run font_conf VOID_FONT_SANS=Inter 'VOID_FONT_SERIF=Noto Serif' VOID_FONT_MONO=Hack
	if printf '%s\n' "$out" | xmllint --nonet --noout - 2>"$tmp/err"; then
		ok
	else
		bad "fontconfig: not well-formed: $(cat "$tmp/err")"
	fi
fi
run font_conf 'VOID_FONT_SERIF=No Such Font'
refused "fontconfig: unknown default" 'not in the catalog'

if [ "$(ls -A "$tmp/work")" = stray-file ]; then
	ok
else
	bad "a function created a file"
fi

# The hook, run as the backend runs it: it finds the catalog by itself, logs the
# four files and writes none of them.
state() { ls -ld /etc/void /etc/void/keep.d/* /etc/fonts/local.conf 2>&1 || true; }
before=$(state)
hook() {
	status=0
	out=$(cd "$tmp/work" && env VOID_HOOK_DELAY=0 "$@" \
		"$SH" "$root/backend/hooks/60-configure.sh" 2>&1) || status=$?
}
# logs <line> expects the hook's output to hold exactly this line.
logs() {
	if printf '%s\n' "$out" | grep -qxF -- "$1"; then
		ok
	else
		bad "hook log lacks: $1"
	fi
}
hook VOID_LOCALE=de_DE.UTF-8 VOID_KEYMAP=de VOID_XKB_LAYOUT=de VOID_FONT_SANS=Inter
if [ "$status" -eq 0 ]; then ok; else bad "hook status $status: $out"; fi
logs '@@STEP configure'
logs '[configure] would write /etc/void/keep.d/locales:'
logs '[configure]   de_DE.UTF-8'
logs '[configure] would write /etc/void/keep.d/keymaps:'
logs '[configure] would write /etc/void/keep.d/fonts:'
logs '[configure]   font-inter'
logs '[configure] would write /etc/fonts/local.conf:'
logs '[configure]       <prefer><family>Inter</family></prefer>'
hook VOID_LOCALE=de_DE.UTF-8
logs '[configure] /etc/void/keep.d/fonts: nothing chosen, would not write'
logs '[configure] /etc/fonts/local.conf: nothing chosen, would not write'
hook VOID_FONT_SANS=Nope
if [ "$status" -ne 0 ]; then ok; else bad "hook accepted an unknown font"; fi
if [ "$(state)" = "$before" ] && [ "$(ls -A "$tmp/work")" = stray-file ]; then
	ok
else
	bad "the hook wrote a file"
fi

echo "$SH: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
