#!/bin/bash
# Build the experimental F680 OpenWrt profile and collect its images + DTB.
# Optionally packs a flashable vendor/factory image if F680_TEMPLATE is provided.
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

# Enable RAM (initramfs) image generation
if ! grep -q '^CONFIG_TARGET_ROOTFS_INITRAMFS=y' "$E2631_TREE/.config"; then
	say "enabling CONFIG_TARGET_ROOTFS_INITRAMFS for RAM boot image"
	printf '\nCONFIG_TARGET_ROOTFS_INITRAMFS=y\n' >> "$E2631_TREE/.config"
	( cd "$E2631_TREE" && make defconfig >/dev/null )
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

# Extract sysupgrade payload (kernel + root) so it can be packed into a factory image
SYSUPG=$(find "$OUTD" -maxdepth 1 -type f -iname '*f680*sysupgrade*.bin' -print -quit)
if [ -n "$SYSUPG" ]; then
	mkdir -p "$OUTD/payload"
	tar -xf "$SYSUPG" -C "$OUTD/payload" 2>/dev/null || true
fi

# Pack vendor/factory image if an F680 official firmware header template is supplied
if [ -n "${F680_TEMPLATE:-}" ] && [ -f "$F680_TEMPLATE" ] && command -v node >/dev/null 2>&1; then
	FACTORY_OUT="$OUTD/f680-openwrt-factory-$STAMP.bin"
	say "packing factory image with template $(basename "$F680_TEMPLATE")"
	node host/release.mjs --dir "$OUTD" --template "$F680_TEMPLATE" --out "$FACTORY_OUT"
	say "factory image: $FACTORY_OUT"
else
	say "skipping factory package (set F680_TEMPLATE=<path-to-f680-header.bin> to pack)"
fi

say "Build output only; test initramfs in RAM first before flashing."
