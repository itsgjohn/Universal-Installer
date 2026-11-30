# Shared by the hooks; sourced with ".", not run.

# log_env prints the VOID_* variables a stage received, with secrets masked: this
# output is shown on screen and saved to the install log.
log_env() {
	env | grep '^VOID_[A-Z0-9_]*=' | sort |
		sed -e 's/^\(VOID_[A-Z0-9_]*\(HASH\|PASSPHRASE\)\)=..*/\1=<redacted>/' \
			-e "s/^/[$1] /"
}

# placeholder_stage reports a stage that does nothing yet.
# VOID_HOOK_DELAY is the pause in seconds (default 1).
placeholder_stage() {
	echo "@@STEP $1"
	log_env "$1"
	sleep "${VOID_HOOK_DELAY:-1}"
	echo "[$1] placeholder: nothing written"
}

# Keep lists: what the Image's prune tool leaves on every deployment. Each
# function only prints a file's content, one entry per line; none writes it.
# Bodies are subshells, so their variables and "set -f" stay inside.

# keep_file <name>... prints a keep file: the names, duplicates dropped. Locale
# and keymap entries are read as shell globs, so any other character is refused.
# No names print nothing: an empty keep file means "prune nothing".
keep_file() (
	[ $# -gt 0 ] || exit 0
	LC_ALL=C
	for name; do
		case $name in
		*[!A-Za-z0-9_.@+-]*)
			echo "keep list: bad name: $name" >&2
			exit 1
			;;
		esac
	done
	echo "# Written by the installer."
	printf '%s\n' "$@" | awk '!seen[$0]++'
)

# keep_locales prints the chosen locales and the rescue ones.
keep_locales() (
	set -f
	# shellcheck disable=SC2086 # a space list, split on purpose
	keep_file ${VOID_LOCALE:-} ${VOID_EXTRA_LOCALES:-} C POSIX en_US.UTF-8
)

# keep_keymaps prints the console keymap, the XKB layouts and the rescue "us".
# Variants live inside their layout's files, so they need no entry.
keep_keymaps() (
	set -f
	layouts=$(printf '%s' "${VOID_XKB_LAYOUT:-}" | tr ',' ' ')
	# shellcheck disable=SC2086
	keep_file ${VOID_KEYMAP:-} $layouts us
)

# font_package <family> prints the catalog's package for a font family.
# VOID_FONT_CATALOG overrides the catalog path, which is relative to the hook.
font_package() (
	catalog=${VOID_FONT_CATALOG:-$(dirname -- "$0")/../../data/fonts.tsv}
	[ -r "$catalog" ] || {
		echo "font catalog not readable: $catalog" >&2
		exit 1
	}
	awk -F '\t' -v family="$1" '
		!/^#/ && $1 == family { print $2; found = 1; exit }
		END { exit !found }
	' "$catalog" || {
		echo "font not in the catalog: $1" >&2
		exit 1
	}
)

# keep_fonts prints the ticked font packages and those of the default fonts.
keep_fonts() (
	set -f
	packages=${VOID_FONT_PACKAGES:-}
	for family in "${VOID_FONT_SANS:-}" "${VOID_FONT_SERIF:-}" "${VOID_FONT_MONO:-}"; do
		[ -n "$family" ] || continue
		package=$(font_package "$family") || exit 1
		packages="$packages $package"
	done
	# shellcheck disable=SC2086
	keep_file $packages
)

# font_alias <generic> <family> prints one fontconfig preference; nothing for an
# empty family.
font_alias() (
	[ -n "$2" ] || exit 0
	font_package "$2" >/dev/null || exit 1
	family=$(printf '%s' "$2" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')
	printf '  <alias>\n    <family>%s</family>\n    <prefer><family>%s</family></prefer>\n  </alias>\n' \
		"$1" "$family"
)

# font_conf prints /etc/fonts/local.conf for the default fonts, or nothing when
# none was chosen.
font_conf() (
	sans=$(font_alias sans-serif "${VOID_FONT_SANS:-}") || exit 1
	serif=$(font_alias serif "${VOID_FONT_SERIF:-}") || exit 1
	mono=$(font_alias monospace "${VOID_FONT_MONO:-}") || exit 1
	[ -n "$sans$serif$mono" ] || exit 0
	printf '%s\n' '<?xml version="1.0"?>' \
		'<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">' \
		'<!-- Written by the installer: the default fonts. -->' \
		'<fontconfig>'
	for alias in "$sans" "$serif" "$mono"; do
		[ -z "$alias" ] || printf '%s\n' "$alias"
	done
	echo '</fontconfig>'
)
