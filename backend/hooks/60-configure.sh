#!/bin/sh
# Placeholder. To do: write fstab, hostname, locale, keymap and time zone, and
# the keep files and fontconfig defaults that are only logged here.
set -eu
. "$(dirname -- "$0")/../lib.sh"

# would_write <path> <function> logs the file the function's output would become.
would_write() (
	content=$("$2") || exit 1
	if [ -z "$content" ]; then
		echo "[configure] $1: nothing chosen, would not write"
		exit 0
	fi
	echo "[configure] would write $1:"
	printf '%s\n' "$content" | sed 's/^/[configure]   /'
)

placeholder_stage configure
would_write /etc/void/keep.d/locales keep_locales
would_write /etc/void/keep.d/keymaps keep_keymaps
would_write /etc/void/keep.d/fonts keep_fonts
would_write /etc/fonts/local.conf font_conf
