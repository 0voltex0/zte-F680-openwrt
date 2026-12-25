#!/bin/bash
# Build the experimental F680 OpenWrt profile and collect its RAM (initramfs),
# factory, and sysupgrade images + DTB.
#
# Faster than a from-scratch run: after the first successful full build, this
# only rebuilds the kernel/target + changed packages instead of running
# `make world` every time. Use --full to force a full `world` rebuild (do
# this after changing toolchain/arch-level config, ADDING A NEW PACKAGE to
# the seed/.config, or if an incremental build behaves oddly and you want a
# known-clean baseline).
set -eu
cd "$(dirname "$0")/.."
. scripts/env.sh

say() { printf 'f680-build: %s\n' "$*"; }
die() { printf 'f680-build: %s\n' "$*" >&2; exit 1; }

FULL=0
for a in "$@"; do
	case "$a" in
		--full) FULL=1 ;;
		*) die "unknown argument: $a" ;;
	esac
done

[ -d "$E2631_TREE/target/linux/sanechips" ] ||
	die "no base tree at $E2631_TREE - run: bash scripts/bootstrap.sh"
[ -f "$E2631_TREE/.config" ] ||
	die "no .config in $E2631_TREE - run: bash scripts/bootstrap.sh"
grep -q 'Makefile.e2631' "$E2631_TREE/target/linux/sanechips/image/Makefile" ||
	die "overlay is not applied to $E2631_TREE - run: bash scripts/bootstrap.sh"

# PRE-FLIGHT GUARD added 2026-12-25: a full `make world` run was once spent
# building only the E2631 device, in total silence about it, because this
# exact .config symbol had been silently demoted/dropped by bootstrap.sh's
# reseed step (fixed separately in bootstrap.sh; this check stays here too,
# as a second line of defense, since a .config can be hand-edited or restored
# from a stale copy without ever going through bootstrap.sh again). Fail in
# a fraction of a second here, not 40-150 minutes into a build, with zero
# F680 output and no indication anything was wrong.
grep -qE '^CONFIG_TARGET_DEVICE_sanechips_generic_DEVICE_zte_zxhn-f680=y' "$E2631_TREE/.config" ||
	die "F680 device is NOT selected in .config (would build silently with zero F680 output) - re-run: bash scripts/bootstrap.sh"

command -v make >/dev/null 2>&1 || die "make is required"

# Enable RAM (initramfs) image generation alongside factory & sysupgrade
if ! grep -q '^CONFIG_TARGET_ROOTFS_INITRAMFS=y' "$E2631_TREE/.config"; then
	say "enabling CONFIG_TARGET_ROOTFS_INITRAMFS for RAM boot image"
	printf '\nCONFIG_TARGET_ROOTFS_INITRAMFS=y\n' >> "$E2631_TREE/.config"
	( cd "$E2631_TREE" && make defconfig >/dev/null )
	FULL=1   # .config just changed shape; don't trust an incremental build on top of that
	say "config changed -> forcing a full build this time"
fi

# Keep the ttyd 1.7.7 + libwebsockets 5.1 fix consistent with build.sh
TTYD_FEED="$E2631_TREE/feeds/packages/utils/ttyd"
TTYD_PATCH="$TTYD_FEED/patches/299-e2631-libwebsockets-5.1.patch"
if [ -d "$TTYD_FEED" ]; then
	if grep -Eq '^PKG_VERSION[[:space:]]*:=[[:space:]]*1\.7\.7$' "$TTYD_FEED/Makefile" &&
	   ! grep -rEq --exclude='299-e2631-libwebsockets-5.1.patch' \
		'^\+[[:space:]]*uv_run\(server->loop, UV_RUN_DEFAULT\);' "$TTYD_FEED/patches" 2>/dev/null; then
		mkdir -p "$TTYD_FEED/patches"
		cp "$E2631_KIT/scripts/patches/ttyd-libwebsockets-5.1.patch" "$TTYD_PATCH"
	else
		rm -f "$TTYD_PATCH"
	fi
fi

STAMP=$(date +%Y%m%d-%H%M%S)
OUTD="$E2631_OUT/f680-build-$STAMP"
mkdir -p "$OUTD"
LOG="$OUTD/world.log"

STATEFILE="$E2631_TREE/.f680-last-full-build-ok"
if [ "$FULL" -eq 0 ] && [ ! -f "$STATEFILE" ]; then
	say "no record of a prior successful full build -> forcing a full build this time"
	FULL=1
fi

if [ "$FULL" -eq 1 ]; then
	say "building OpenWrt world (full build, log: $LOG)"
	TARGET="world"
else
	say "building incrementally: target/linux + changed packages (log: $LOG)"
	# This is the actual speedup: `world` always walks every package's
	# dependency graph and staging step even when nothing changed, which is
	# most of the wall-clock cost on a no-op or kernel/DT-only rebuild.
	# `target/linux/compile` rebuilds only the kernel + DT + modules, and the
	# dependent `package/install`/`target/install` steps only re-touch
	# packages whose inputs (source, patches, .config symbols) actually
	# changed, make's own mtime-based dependency tracking does the rest.
	# NOTE: this list deliberately does NOT include `package/compile`, so a
	# newly-selected package (one that has never been compiled in this tree
	# before) will NOT be built by an incremental run - that case forces
	# FULL=1 above only when CONFIG_TARGET_ROOTFS_INITRAMFS was just added;
	# if you add any OTHER new package to the seed/.config, pass --full
	# yourself, this script cannot detect that case on its own.
	TARGET="target/linux/compile package/install target/install"
fi

say "building OpenWrt ($TARGET) (log: $LOG)"
set +e
( cd "$E2631_TREE" && make -j"$(nproc)" $TARGET V=s ) >"$LOG" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
	say "FAILED rc=$rc - last build errors:"
	grep -E "^(make.*\*\*\*|.*Error [0-9])" "$LOG" | tail -8 || true
	tail -20 "$LOG"
	if [ "$FULL" -eq 0 ]; then
		say "an incremental build failed - this can happen after package/feed"
		say "changes that 'target/linux/compile' alone can't see. Retry with:"
		say "  $0 --full"
	fi
	die "see $LOG"
fi
[ "$FULL" -eq 1 ] && touch "$STATEFILE"

B="$E2631_TREE/bin/targets/sanechips/generic"
IMAGES=$(find "$B" -maxdepth 1 -type f \( -iname '*f680*.bin' -o -iname '*f680*uImage*' \))
[ -n "$IMAGES" ] || die "no F680 images found in $B (check $LOG for whether the F680 device was actually processed - grep it for 'zte_zxhn-f680')"

DTB=$(find "$E2631_TREE/build_dir" -maxdepth 6 -type f \
	\( -name 'f680-carrier.dtb' -o -name 'image-f680-carrier.dtb' \) \
	-print -quit)
[ -n "$DTB" ] || die "F680 DTB not found in $E2631_TREE/build_dir"

for img in $IMAGES; do
	cp "$img" "$OUTD/"
	say "image: $OUTD/$(basename "$img")"
done
cp "$DTB" "$OUTD/f680-carrier.dtb"
say "dtb:   $OUTD/f680-carrier.dtb"

# Sanity-check worth eyeballing every run: confirm the E2631 image, if it was
# also (re)built this pass, didn't pick up F680's KERNEL_LOADADDR by mistake.
# This is NOT yet proven to be a real bug in Makefile.e2631 specifically (it
# may be in the base tree's generic image.mk machinery instead), but it WAS
# observed once: an output file named for zte_zxhn-e2631 built with
# -a 0x40008000 (F680's address) instead of 0x48008000 (E2631's own). If this
# prints anything, stop and look before flashing either device's image.
E2631_KERNEL=$(find "$B" -maxdepth 1 -iname '*e2631*kernel*' -o -iname '*e2631*factory*' 2>/dev/null | head -1)
if [ -n "$E2631_KERNEL" ] && grep -q "0x40008000" "$LOG" 2>/dev/null; then
	say "WARNING: 0x40008000 (F680's load address) appears somewhere in this"
	say "         build's log. If it was applied to an E2631 output, that"
	say "         device's image is wrong. grep '$LOG' by hand before trusting either image."
fi

say "Done. Test *-initramfs-* in RAM via U-Boot before flashing *-factory.bin to mtd7/mtd8."
