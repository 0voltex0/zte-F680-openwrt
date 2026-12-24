#!/bin/bash
# Build the experimental F680 OpenWrt profile and collect its RAM (initramfs),
# factory, and sysupgrade images + DTB.
#
# Faster than the original: after the first successful full build, this only
# rebuilds the kernel/target + changed packages instead of running `make
# world` every time. Use --full to force a full `world` rebuild (do this
# after changing toolchain/arch-level config, adding a new package, or if an
# incremental build behaves oddly and you want a known-clean baseline).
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
grep -q '^CONFIG_TARGET_DEVICE_sanechips_generic_DEVICE_zte_zxhn-f680=y' "$E2631_TREE/.config" ||
	die "F680 profile is not selected - re-run scripts/bootstrap.sh"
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
[ -n "$IMAGES" ] || die "no F680 images found in $B"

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
say "Done. Test *-initramfs-* in RAM via U-Boot before flashing *-factory.bin to mtd7/mtd8."
