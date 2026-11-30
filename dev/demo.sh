#!/bin/sh
# demo.sh: try the installer on a disk image, for containers and machines where
# no real disk may be touched.
#
#   sh dev/demo.sh
#
# It creates a sparse image at <work>/.demo/disk.img (<work> is the folder that
# holds Universal-Installer/), puts stand-in lsblk, blockdev and blkid commands on
# PATH that report that image and nothing else, and runs the installer. The
# backend hooks are placeholders; only cfdisk writes, and only to the image.
# <work>/.demo is deleted on exit.
set -eu

project=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
demo=$(dirname -- "$project")/.demo

cache=${ZIG_CACHE_DIR:-/tmp/zig-cache}
prefix=${ZIG_PREFIX:-/tmp/zig-out}

for tool in zig sfdisk cfdisk blkid truncate stat; do
	command -v "$tool" >/dev/null || {
		echo "demo.sh: $tool is not installed" >&2
		exit 1
	}
done
# The stand-ins call the real tools by full path, past themselves.
DEMO_SFDISK=$(command -v sfdisk)
DEMO_BLKID=$(command -v blkid)

(cd "$project" &&
	zig build -Doptimize=ReleaseSafe --cache-dir "$cache" --prefix "$prefix")

# Only a directory made by this run is ever deleted.
mkdir -- "$demo" 2>/dev/null || {
	echo "demo.sh: cannot create $demo" >&2
	echo "Another demo may be running. If not, delete that folder and retry." >&2
	exit 1
}
trap 'rm -rf -- "$demo"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

DEMO_DISK=$demo/disk.img
export DEMO_DISK DEMO_SFDISK DEMO_BLKID
truncate -s 64G "$DEMO_DISK"
mkdir "$demo/bin"

# lsblk: the two queries the installer makes, "list the disks" and "list one
# disk's partitions". Real lsblk cannot see inside an image file, so the
# partitions come from sfdisk.
cat >"$demo/bin/lsblk" <<'EOF'
#!/bin/sh
last=
for arg in "$@"; do last=$arg; done

case "${1:-}:$last" in
-dpno:-P)
	printf 'NAME="%s" SIZE="64G" MODEL="Demo disk image" TRAN="" ROTA="0" TYPE="disk"\n' "$DEMO_DISK"
	;;
-pnbo:"$DEMO_DISK")
	printf 'NAME="%s" TYPE="disk" SIZE="%s" FSTYPE="" PARTTYPE="" PARTLABEL=""\n' \
		"$DEMO_DISK" "$(stat -c %s "$DEMO_DISK")"
	# A blank image has no table: sfdisk fails and no partitions are listed.
	table=$("$DEMO_SFDISK" --dump "$DEMO_DISK" 2>/dev/null) || exit 0
	label=
	sector=512
	printf '%s\n' "$table" | while IFS= read -r line; do
		case $line in
		'label: '*) label=${line#label: } ;;
		'sector-size: '*) sector=${line#sector-size: } ;;
		"$DEMO_DISK"*' : '*)
			dev=${line%% : *}
			fields=${line#* : }
			start=$(printf '%s\n' "$fields" | sed -n 's/.*start= *\([0-9]*\).*/\1/p')
			size=$(printf '%s\n' "$fields" | sed -n 's/.*size= *\([0-9]*\).*/\1/p')
			type=$(printf '%s\n' "$fields" | sed -n 's/.*type=\([^, ]*\).*/\1/p')
			name=$(printf '%s\n' "$fields" | sed -n 's/.*name="\([^"]*\)".*/\1/p')
			# lsblk writes MBR type codes as 0x.. numbers.
			[ "$label" != dos ] || type=0x$type
			fs=$("$DEMO_BLKID" -p -O $((start * sector)) -S $((size * sector)) \
				-o value -s TYPE "$DEMO_DISK" 2>/dev/null) || fs=
			printf 'NAME="%s" TYPE="part" SIZE="%s" FSTYPE="%s" PARTTYPE="%s" PARTLABEL="%s"\n' \
				"$dev" $((size * sector)) "$fs" "$type" "$name"
			;;
		esac
	done
	;;
*) exit 1 ;;
esac
EOF

cat >"$demo/bin/blockdev" <<'EOF'
#!/bin/sh
[ "$#" -eq 2 ] && [ "$1" = --getsize64 ] && [ "$2" = "$DEMO_DISK" ] || exit 1
stat -c %s "$DEMO_DISK"
EOF

cat >"$demo/bin/blkid" <<'EOF'
#!/bin/sh
last=
for arg in "$@"; do last=$arg; done
[ "$last" = "$DEMO_DISK" ] || exit 1
exec "$DEMO_BLKID" -p "$@"
EOF

# The installer asks curl whether the internet is reachable. Answer yes without
# sending anything.
cat >"$demo/bin/curl" <<'EOF'
#!/bin/sh
exit 0
EOF

chmod +x "$demo/bin/"*

status=0
PATH=$demo/bin:$PATH \
	VOID_DEV_UEFI=1 \
	VOID_BACKEND=$project/backend/void-install-backend \
	"$prefix/bin/void-installer" || status=$?
exit "$status"
