#!/bin/bash
# Build the experimental F680 OpenWrt profile and collect its image + DTB.
# This deliberately does not package or flash the vendor upgrade format.
set -eu
cd "$(dirname "$0")/.."
. scripts/env.sh

say() { printf 'f680-build: %s\n' "$*"; }
die() { printf 'f680-build: %s\n' "$*" >&2; exit 1; }

[ -d "$E2631_TREE/target/linux/sanechips" ] ||
	die "no base tree at $E2631_TREE - run: bash scripts/bootstrap.sh"
[ -f "$E2631_TREE/.config" ] ||
	die "no .config in $E2631_TREE - run: bash scripts/bootstrap.sh"
grep -q 'Makefile.e2631' "$E2631_TREE/target/linux/sanechips/image/Makefile" ||
	die "overlay is not applied to $E2631_TREE - run: bash scripts/bootstrap.sh"
grep -q '^CONFIG_TARGET_DEVICE_sanechips_generic_DEVICE_zte_zxhn-f680=y' "$E2631_TREE/.config" ||
	die "F680 profile is not selected - re-run scripts/bootstrap.sh"
command -v make >/dev/null 2>&1 || die "make is required"
command -v node >/dev/null 2>&1 || die "node is required to verify the RAM-boot image"

STAMP=$(date +%Y%m%d-%H%M%S)
OUTD="$E2631_OUT/f680-build-$STAMP"
mkdir -p "$OUTD"
LOG="$OUTD/world.log"

say "building OpenWrt world (log: $LOG)"
set +e
( cd "$E2631_TREE" && make -j"$(nproc)" world V=s ) >"$LOG" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
	say "FAILED rc=$rc - last build errors:"
	grep -E "^(make.*\*\*\*|.*Error [0-9])" "$LOG" | tail -8 || true
	tail -20 "$LOG"
	die "see $LOG"
fi

B="$E2631_TREE/bin/targets/sanechips/generic"
IMAGE=$(find "$B" -maxdepth 1 -type f -iname '*f680*sysupgrade*.bin' -print -quit)
[ -n "$IMAGE" ] || die "F680 sysupgrade image not found in $B"
INITRAMFS=$(find "$B" -maxdepth 1 -type f -iname '*f680*initramfs*' -print -quit)
[ -n "$INITRAMFS" ] || die "F680 initramfs image not found in $B"
node "$E2631_KIT/host/verify_ramboot.mjs" "$INITRAMFS" ||
	die "F680 RAM-boot image failed validation"
DTB=$(find "$E2631_TREE/build_dir" -maxdepth 6 -type f \
	\( -name 'f680-carrier.dtb' -o -name 'image-f680-carrier.dtb' \) \
	-print -quit)
[ -n "$DTB" ] || die "F680 DTB not found in $E2631_TREE/build_dir"

cp "$IMAGE" "$OUTD/"
cp "$INITRAMFS" "$OUTD/"
cp "$DTB" "$OUTD/f680-carrier.dtb"
say "image: $OUTD/$(basename "$IMAGE")"
say "RAM boot image: $OUTD/$(basename "$INITRAMFS")"
say "dtb:   $OUTD/f680-carrier.dtb"
say "The RAM boot image is experimental; hardware boot is untested. Do not flash the sysupgrade image."
