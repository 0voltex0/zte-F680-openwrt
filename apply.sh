#!/bin/sh
# Overlay the E2631 / F680 files onto a checked-out OpenWrt tree and wire them in.
# Idempotent: re-running only refreshes the copies.
#
#   git clone --branch <base-branch> https://github.com/Zlion-Y/openwrt-sanechips-mirror openwrt
#   git -C openwrt checkout $BASE_SHA
#   ./apply.sh openwrt
#
# scripts/bootstrap.sh does all of that, and scripts/env.sh resolves the paths.
set -eu
. "$(dirname "$0")/scripts/env.sh"

BASE_SHA=${E2631_BASE_SHA:-db8b8d4130457dbe46558a7cea872dd2dae539e6}
TREE=
ALLOW_OTHER_BASE=0
for arg in "$@"; do
	case "$arg" in
	--allow-other-base) ALLOW_OTHER_BASE=1 ;;
	*) [ -z "$TREE" ] || { echo "apply.sh: unexpected argument: $arg" >&2; exit 2; }
	   TREE=$arg ;;
	esac
done
TREE=${TREE:-openwrt}
HERE=$(cd "$(dirname "$0")" && pwd)

[ -d "$TREE/target/linux/sanechips" ] || {
	echo "apply.sh: no sanechips target in $TREE." >&2
	echo "        That is the base tree this overlay is written against; get it with" >&2
	echo "        'bash scripts/bootstrap.sh', or point E2631_TREE at a checkout of" >&2
	echo "        $E2631_BASE_REPO#$E2631_BASE_SHA." >&2
	exit 1; }

if command -v git >/dev/null 2>&1 && [ -d "$TREE/.git" ]; then
	at=$(git -C "$TREE" rev-parse HEAD 2>/dev/null || echo unknown)
	if [ "$at" != "$BASE_SHA" ]; then
		if [ "$ALLOW_OTHER_BASE" = 1 ]; then
			echo "apply.sh: WARNING $TREE is at $at, not the pinned $BASE_SHA (accepted via --allow-other-base)"
		else
			echo "apply.sh: REFUSING: $TREE is at $at, not the pinned $BASE_SHA" >&2
			echo "        the overlay edits this tree by pattern; on another commit those" >&2
			echo "        edits can apply cleanly and still be wrong. Check out the pinned" >&2
			echo "        base, or re-run with --allow-other-base to accept the mismatch." >&2
			exit 1
		fi
	fi
fi

cp -r "$HERE/overlay/." "$TREE/"

if [ -f "$HERE/overlay-removed.txt" ]; then
	gone=0
	while IFS= read -r f; do
		case "$f" in ''|\#*) continue ;; esac
		[ -e "$TREE/$f" ] || continue
		rm -f "$TREE/$f"
		gone=$((gone + 1))
		echo "removed from tree: $f"
		rmdir "$TREE/$(dirname "$f")" 2>/dev/null || true
	done <"$HERE/overlay-removed.txt"
	[ "$gone" = 0 ] || echo "apply.sh: $gone file(s) from overlay-removed.txt deleted from the tree"
fi

mkdir -p "$TREE/tools"
cp "$HERE/tools/mkfactory.mjs" "$TREE/tools/e2631-mkfactory.mjs"
for f in sbin/e2631-probe sbin/e2631-trial sbin/e2631-commit sbin/e2631-leds sbin/e2631-hb \
	 sbin/e2631-linkspeed sbin/e2631-wifi-on sbin/e2631-wifi-ap sbin/e2631-fwstate \
	 sbin/e2631-wifi-boot sbin/e2631-upgrade sbin/e2631-netune-apply \
	 sbin/e2631-wanport \
	 sbin/e2631-userdata-status sbin/e2631-userdata-firstboot sbin/e2631-userdata-init \
	 etc/init.d/e2631-trial etc/init.d/e2631-wifi-eeprom etc/init.d/e2631-wifi-load \
	 etc/init.d/e2631-leds etc/init.d/e2631-hb etc/init.d/e2631-userdata \
	 etc/init.d/e2631-netune \
	 lib/upgrade/platform.sh \
	 etc/hotplug.d/firmware/11-mt76-caldata; do
	chmod +x "$TREE/target/linux/sanechips/base-files/$f"
done

plugins=$(find "$TREE/package" -type f -path '*/root/usr/libexec/rpcd/*' 2>/dev/null || true)
if [ -n "$plugins" ]; then
	echo "$plugins" | while read -r f; do chmod 0755 "$f"; done
	echo "rpcd plugins made executable: $(echo "$plugins" | wc -l)"
fi

for f in "$TREE/target/linux/sanechips/base-files/etc/config/"*; do
	[ -f "$f" ] && chmod 0644 "$f"
done

if [ -f "$TREE/feeds.conf.default" ]; then
	sed -i -E 's@^src-git (routing|telephony|video) @#src-git \1 @' "$TREE/feeds.conf.default"
	rm -f "$TREE/feeds.conf"
fi

if [ -n "${E2631_GNU_MIRROR:-}" ] && [ -f "$TREE/scripts/projectsmirrors.json" ]; then
	grep -q '"@GNU": \[' "$TREE/scripts/projectsmirrors.json" || {
		echo "apply.sh: projectsmirrors.json has no '@GNU': [ to edit" >&2; exit 1; }
	grep -q "$E2631_GNU_MIRROR" "$TREE/scripts/projectsmirrors.json" || {
		echo "apply.sh: E2631_GNU_MIRROR=$E2631_GNU_MIRROR is not listed in projectsmirrors.json" >&2; exit 1; }
	sed -i "\|$E2631_GNU_MIRROR|d" "$TREE/scripts/projectsmirrors.json"
	sed -i "0,/\"@GNU\": \[/s||\"@GNU\": [\n\t\t\"$E2631_GNU_MIRROR\",|" "$TREE/scripts/projectsmirrors.json"
	sed -n '/"@GNU": \[/,+2p' "$TREE/scripts/projectsmirrors.json"
fi

IMG="$TREE/target/linux/sanechips/image/Makefile"
if ! grep -q 'Makefile.e2631' "$IMG"; then
	sed -i 's|^$(eval $(call BuildImage))$|include $(TOPDIR)/target/linux/sanechips/image/Makefile.e2631\n\n$(eval $(call BuildImage))|' "$IMG"
fi
grep -q 'Makefile.e2631' "$IMG" || { echo "failed to hook image/Makefile" >&2; exit 1; }

# F680 initramfs kernel: keep the mkimage wrapper uncompressed ("uImage none").
# This is NOT the same thing as an uncompressed kernel: kernel-bin itself still
# produces a self-decompressing zImage (compression controlled by
# CONFIG_KERNEL_LZMA/_GZIP below, forced on a few lines down). "uImage none"
# only says mkimage must not apply a SECOND, outer gzip/lzma pass on top of
# that already-compressed zImage - double-compressing it gains nothing and,
# on this board, corrupts the appended DTB: the outer decompressor's .bss
# zeroing pass runs after append-dtb has placed the blob right behind the
# kernel image, and a real outer compression type moves/overwrites that tail
# before the kernel ever reads it. Do not change this to gzip/lzma without
# re-verifying the appended DTB survives decompression on real hardware.
MKE2631="$TREE/target/linux/sanechips/image/Makefile.e2631"
if [ -f "$MKE2631" ]; then
	sed -i '/^define Device\/zte_zxhn-f680/,/^endef/ s#KERNEL_INITRAMFS := kernel-bin | append-dtb | uImage-ramboot#KERNEL_INITRAMFS := kernel-bin | append-dtb | uImage none#' "$MKE2631"
fi

MT76="$TREE/package/kernel/mt76/Makefile"
if [ -f "$MT76" ]; then
	sed -i '/AUTOLOAD:=$(call AutoProbe,mt7915e)/d' "$MT76"
	grep -q 'AutoProbe,mt7915e' "$MT76" && {
		echo "mt7915e AutoProbe still present in $MT76" >&2; exit 1; }
	echo "mt7915e autoload removed: e2631-wifi-eeprom owns the load order"
fi

CFG="$TREE/target/linux/sanechips/config-6.18"
for opt in VFP VFPv3 NEON KERNEL_MODE_NEON ARM_THUMBEE; do
	if sed -E -n "s|^CONFIG_(${opt})=y\$|# CONFIG_\\1 is not set|Ip" "$CFG" \
	   | grep -q .; then
		sed -E -i "s|^CONFIG_(${opt})=y\$|# CONFIG_\\1 is not set|I" "$CFG"
		echo "kernel config: disabled ${opt}"
	fi
done
for opt in VFP VFPv3 NEON; do
	grep -qiE "^CONFIG_${opt}=y$" "$CFG" && {
		echo "kernel config: $opt still enabled" >&2; exit 1; }
done

DTS="$TREE/target/linux/sanechips/dts/zx279128s-zte-zxhn-e2631.dts"
ROOTDEV=$(awk '
	/[[:space:]]partitions[[:space:]]*\{/ { p = 1 }
	p {
		d += gsub(/\{/, "{") - gsub(/\}/, "}")
		if (match($0, /label[ \t]*=[ \t]*"[^"]*"/)) {
			s = substr($0, RSTART, RLENGTH); sub(/^[^"]*"/, "", s); sub(/".*$/, "", s)
			if (s == "rootfs") { print n; exit }
			n++
		}
		if (d == 0) p = 0
	}' "$DTS")
[ -n "$ROOTDEV" ] || { echo "no partition labelled rootfs in $DTS" >&2; exit 1; }

CMD_MARK='# E2631: the vendor bootargs name the vendor layout, not ours (see apply.sh)'
sed -i -e "\|^$CMD_MARK\$|d" -e '/^CONFIG_CMDLINE_BOOL=y$/d' -e '/^CONFIG_CMDLINE_FORCE=y$/d' \
	-e '/^CONFIG_CMDLINE=/d' "$CFG"
printf '%s\n' "$CMD_MARK" \
	'CONFIG_CMDLINE_BOOL=y' \
	"CONFIG_CMDLINE=\"console=ttyAMA0,115200n8 earlycon root=/dev/mtdblock$ROOTDEV rootfstype=squashfs ro rootwait\"" \
	'CONFIG_CMDLINE_FORCE=y' >> "$CFG"
echo "kernel config: forced the OpenWrt command line, root on mtdblock$ROOTDEV, earlycon on"

# Enable low-level PL011 UART0 (0x94405000) early printk for F680 serial bring-up
LL_MARK='# F680: low-level UART0 debug output (see apply.sh)'
sed -i -e "\|^$LL_MARK\$|d" \
	-e '/^CONFIG_DEBUG_LL=/d' -e '/^CONFIG_DEBUG_LL_UART_PL01X=/d' \
	-e '/^CONFIG_DEBUG_UART_PHYS=/d' -e '/^CONFIG_DEBUG_UART_VIRT=/d' \
	-e '/^CONFIG_EARLY_PRINTK=/d' "$CFG"
printf '%s\n' "$LL_MARK" \
	'CONFIG_DEBUG_LL=y' \
	'CONFIG_DEBUG_LL_UART_PL01X=y' \
	'CONFIG_DEBUG_UART_PHYS=0x94405000' \
	'CONFIG_DEBUG_UART_VIRT=0xf4405000' \
	'CONFIG_EARLY_PRINTK=y' >> "$CFG"
echo "kernel config: DEBUG_LL + earlyprintk enabled on UART0 (0x94405000)"

# Force the kernel's own self-compression (kernel-bin's zImage stub) to LZMA
# so what mkimage wraps with "none" above is still a genuinely compressed
# image, not a plain vmlinux - LZMA gives the smallest image on ARM of the
# built-in options, which matters here: this is TFTP'd by hand every test
# cycle. This is orthogonal to the uImage wrapper setting above; do not
# confuse the two if you ever touch either again.
COMP_MARK='# F680: compress the kernel image itself (kernel-bin zImage stub) (see apply.sh)'
sed -i -e "\|^$COMP_MARK\$|d" \
	-e '/^CONFIG_KERNEL_GZIP=/d' -e '/^CONFIG_KERNEL_LZMA=/d' \
	-e '/^CONFIG_KERNEL_LZO=/d' -e '/^CONFIG_KERNEL_XZ=/d' \
	-e '/^CONFIG_KERNEL_ZSTD=/d' -e '/^CONFIG_KERNEL_UNCOMPRESSED=/d' "$CFG"
printf '%s\n' "$COMP_MARK" \
	'# CONFIG_KERNEL_GZIP is not set' \
	'CONFIG_KERNEL_LZMA=y' \
	'# CONFIG_KERNEL_UNCOMPRESSED is not set' >> "$CFG"
echo "kernel config: kernel image self-compression forced to LZMA"

# Debugging symbols to go with DEBUG_LL/earlyprintk and the lockup detectors
# below: without these, a panic or a SysRq 'l' backtrace prints bare hex
# addresses instead of function names, which is nearly useless for working
# out WHERE a silent hang actually stopped. KALLSYMS_ALL keeps static-function
# symbols too (most of this board's own driver code is static). FRAME_POINTER
# makes ARM backtraces unwind correctly without relying on unwind tables that
# may not exist for out-of-tree/vendored drivers.
#
# Costs real image size (a non-stripped build_dir vmlinux can double; the
# final compressed kernel.bin grows more modestly, mostly from KALLSYMS'
# symbol table) and a little boot time generating that table - acceptable
# while this port is still silent/hanging and not yet something to ship in
# a release build once it boots cleanly.
DBGSYM_MARK='# F680: debug symbols for readable panics/backtraces (see apply.sh)'
sed -i -e "\|^$DBGSYM_MARK\$|d" \
	-e '/^CONFIG_DEBUG_KERNEL=/d' -e '/^CONFIG_DEBUG_INFO=/d' \
	-e '/^CONFIG_DEBUG_INFO_NONE=/d' -e '/^CONFIG_DEBUG_INFO_DWARF4=/d' \
	-e '/^CONFIG_KALLSYMS=/d' -e '/^CONFIG_KALLSYMS_ALL=/d' \
	-e '/^CONFIG_FRAME_POINTER=/d' -e '/^CONFIG_DEBUG_FS=/d' \
	-e '/^CONFIG_MAGIC_SYSRQ=/d' "$CFG"
printf '%s\n' "$DBGSYM_MARK" \
	'CONFIG_DEBUG_KERNEL=y' \
	'# CONFIG_DEBUG_INFO_NONE is not set' \
	'CONFIG_DEBUG_INFO=y' \
	'CONFIG_KALLSYMS=y' \
	'CONFIG_KALLSYMS_ALL=y' \
	'CONFIG_FRAME_POINTER=y' \
	'CONFIG_DEBUG_FS=y' \
	'CONFIG_MAGIC_SYSRQ=y' >> "$CFG"
echo "kernel config: debug symbols (KALLSYMS_ALL, FRAME_POINTER, DEBUG_INFO) on"

DBG_MARK='# E2631: lockup instrumentation for the MT7916 bus hang (see apply.sh)'
sed -i -e "\|^$DBG_MARK\$|d" -e '/^CONFIG_SOFTLOCKUP_DETECTOR=y$/d' \
	-e '/^CONFIG_DETECT_HUNG_TASK=y$/d' -e '/^CONFIG_DEFAULT_HUNG_TASK_TIMEOUT=/d' \
	-e '/^CONFIG_MAGIC_SYSRQ_SERIAL=y$/d' -e '/^CONFIG_PCIEPORTBUS=y$/d' \
	-e '/^CONFIG_PCIEAER=y$/d' -e '/^CONFIG_PCIEAER_INJECT=y$/d' \
	-e '/^# CONFIG_BOOTPARAM_HUNG_TASK_PANIC is not set$/d' "$CFG"
printf '%s\n' "$DBG_MARK" \
	'CONFIG_SOFTLOCKUP_DETECTOR=y' \
	'CONFIG_DETECT_HUNG_TASK=y' \
	'CONFIG_DEFAULT_HUNG_TASK_TIMEOUT=25' \
	'# CONFIG_BOOTPARAM_HUNG_TASK_PANIC is not set' \
	'CONFIG_MAGIC_SYSRQ_SERIAL=y' \
	'CONFIG_PCIEPORTBUS=y' \
	'CONFIG_PCIEAER=y' >> "$CFG"
echo "kernel config: softlockup + hung task + serial SysRq + PCIe port services/AER on"

GEN="$TREE/target/linux/generic/config-6.18"
if [ -f "$GEN" ]; then
	sed -i -e 's|^# CONFIG_SOFTLOCKUP_DETECTOR is not set$|CONFIG_SOFTLOCKUP_DETECTOR=y|' \
		-e 's|^# CONFIG_DETECT_HUNG_TASK is not set$|CONFIG_DETECT_HUNG_TASK=y|' \
		-e 's|^# CONFIG_DEFAULT_HUNG_TASK_TIMEOUT.*$|CONFIG_DEFAULT_HUNG_TASK_TIMEOUT=25|' \
		-e 's|^CONFIG_DEFAULT_HUNG_TASK_TIMEOUT=.*$|CONFIG_DEFAULT_HUNG_TASK_TIMEOUT=25|' "$GEN"
	grep -qE '^CONFIG_SOFTLOCKUP_DETECTOR=y$' "$GEN" || {
		echo "generic config: could not turn the soft lockup detector on" >&2; exit 1; }
	echo "generic config: soft lockup + hung task detectors on"
fi

FFE_MARK="# E2631: FFE control plane (see apply.sh / ffe branch)"
awk -v m="$FFE_MARK" '$0 != m && $0 != "CONFIG_ZX_FFE=y"' "$CFG" > "$CFG.tmp" && mv "$CFG.tmp" "$CFG"
if [ "${E2631_FFE:-0}" = 1 ] && [ -f "$TREE/target/linux/sanechips/patches-6.18/034-zte-add-the-ZX279128S-FFE-control-plane.patch" ]; then
	printf '%s\n' "$FFE_MARK" 'CONFIG_ZX_FFE=y' >> "$CFG"
	echo "kernel config: FFE control plane ON (opt-in)"
else
	printf '%s\n' "$FFE_MARK" '# CONFIG_ZX_FFE is not set' >> "$CFG"
	echo "kernel config: FFE control plane off (E2631_FFE=1 to test it)"
fi

ZXSP_MARK="# E2631: slot-aware partition parser (see apply.sh / P0-3)"
if [ -f "$TREE/target/linux/sanechips/patches-6.18/033-mtd-parsers-add-ZX279128S-slot-partition-parser.patch" ]; then
	awk -v m="$ZXSP_MARK" '$0 != m && $0 != "CONFIG_MTD_ZX279128S_SLOTPART=y"' "$CFG" > "$CFG.tmp" && mv "$CFG.tmp" "$CFG"
	printf '%s\n' "$ZXSP_MARK" 'CONFIG_MTD_ZX279128S_SLOTPART=y' >> "$CFG"
	echo "kernel config: slot-aware partition parser on"
fi

DTB_MARK='# F680: accept appended DTB on zImage boot (see apply.sh)'
awk -v m="$DTB_MARK" '
	$0 == m || $0 == "CONFIG_ARM_APPENDED_DTB=y" || $0 == "# CONFIG_ARM_APPENDED_DTB is not set" { next }
	{ print }
' "$CFG" > "$CFG.tmp" && mv "$CFG.tmp" "$CFG"
printf '%s\n' "$DTB_MARK" 'CONFIG_ARM_APPENDED_DTB=y' >> "$CFG"
echo "kernel config: appended DTB support enabled"

PD="$TREE/target/linux/sanechips/patches-6.18"
if [ -d "$PD" ] && [ -d "$TREE/.git" ]; then
	orphan=
	for f in "$PD"/*.patch; do
		[ -e "$f" ] || continue
		b=$(basename "$f")
		git -C "$TREE" ls-files --error-unmatch "target/linux/sanechips/patches-6.18/$b" \
			>/dev/null 2>&1 && continue
		[ -e "$HERE/overlay/target/linux/sanechips/patches-6.18/$b" ] && continue
		orphan="$orphan $b"
	done
	if [ -n "$orphan" ]; then
		echo "apply.sh: WARNING these patches are in the tree but in neither the base commit nor overlay/:"
		for b in $orphan; do echo "            $b"; done
		echo "        If they are stale, remove them and re-run; if they are yours, ignore this."
	fi
fi

REPORT=${E2631_APPLY_REPORT:-${E2631_OUT:-$TREE}/apply-report.txt}
: > "$REPORT" 2>/dev/null || REPORT=/dev/null
APPLY_FAILED=0
assert() {
	local label=$1; shift
	if "$@" >/dev/null 2>&1; then
		echo "ok: $label" | tee -a "$REPORT"
	else
		echo "FAIL: $label" | tee -a "$REPORT" >&2
		APPLY_FAILED=1
	fi
}
assert_one_line() {
	local label=$1 amax=$2 dmax=$3 path=$4 a d ns
	command -v git >/dev/null 2>&1 && [ -d "$TREE/.git" ] || return 0
	ns=$(git -C "$TREE" diff --numstat -- "$path")
	[ -n "$ns" ] || { echo "FAIL: $label (no diff against the base blob - overlay change missing?)" | tee -a "$REPORT" >&2; APPLY_FAILED=1; return; }
	a=${ns%%$'\t'*}; d=${ns#*$'\t'}; d=${d%%$'\t'*}
	if [ "$a" -le "$amax" ] && [ "$d" -le "$dmax" ]; then
		echo "ok: $label (+$a/-$d)" | tee -a "$REPORT"
	else
		echo "FAIL: $label (+$a/-$d exceeds the expected size - a base update is being shadowed)" | tee -a "$REPORT" >&2
		APPLY_FAILED=1
	fi
}

assert "image/Makefile includes Makefile.e2631" grep -q 'Makefile.e2631' "$IMG"
assert "board dts present" test -f "$DTS"
assert "f680 board dts present" test -f "$TREE/target/linux/sanechips/dts/f680-carrier.dts"
assert "base patch creating zte/zx279128s.dtsi present" \
	bash -c "ls '$TREE'/target/linux/sanechips/patches-6.18/026-* >/dev/null 2>&1"
assert "CONFIG_CMDLINE_FORCE written into the target config" grep -q '^CONFIG_CMDLINE_FORCE=y' "$CFG"
assert "forced command line names a root device" grep -q '^CONFIG_CMDLINE=.*root=/dev/mtdblock' "$CFG"
assert "DEBUG_LL enabled on UART0" grep -q '^CONFIG_DEBUG_LL=y' "$CFG"
assert "kernel image self-compression set to LZMA" grep -q '^CONFIG_KERNEL_LZMA=y' "$CFG"
assert "debug symbols (KALLSYMS_ALL) enabled" grep -q '^CONFIG_KALLSYMS_ALL=y' "$CFG"
assert "F680 initramfs kernel wrapped with uImage none (no outer double-compression)" \
	bash -c "test -f '$MKE2631' && sed -n '/^define Device\\/zte_zxhn-f680/,/^endef/p' '$MKE2631' | grep -q 'KERNEL_INITRAMFS := kernel-bin | append-dtb | uImage none'"
assert "mt7915e autoload removed from the mt76 package" \
	bash -c "test -f '$MT76' && ! grep -q 'AutoProbe,mt7915e' '$MT76'"
assert "VFP/NEON/Thumbee disabled in the target config" \
	bash -c "! grep -qiE '^CONFIG_(VFP|VFPv3|NEON|KERNEL_MODE_NEON|ARM_THUMBEE)=y$' '$CFG'"
assert "lockup detectors flipped in the generic config" grep -q '^CONFIG_SOFTLOCKUP_DETECTOR=y' "$GEN"
assert "slot-aware partition parser wired (patch 033 + config)" \
	bash -c "test -f '$TREE/target/linux/sanechips/patches-6.18/033-mtd-parsers-add-ZX279128S-slot-partition-parser.patch' && grep -q '^CONFIG_MTD_ZX279128S_SLOTPART=y$' '$CFG'"
assert "slot parser source present in files/" \
	test -f "$TREE/target/linux/sanechips/files/drivers/mtd/parsers/zx279128s-slotpart.c"
assert "slotpart carries the partition of_node (nvmem cell -> gmac MACs)" \
	grep -q 'out\[i\]\.of_node = parts\[i\]\.np;' \
	"$TREE/target/linux/sanechips/files/drivers/mtd/parsers/zx279128s-slotpart.c"
assert "FFE control plane source + wiring patch present" \
	bash -c "test -f '$TREE/target/linux/sanechips/patches-6.18/034-zte-add-the-ZX279128S-FFE-control-plane.patch' && test -f '$TREE/target/linux/sanechips/files/drivers/net/ethernet/zte/zx279128s-ffe.c'"
assert "overlay ppe.c carries the IPv6 trap fix" \
	grep -q 'v6 = READ_ONCE(adapter->ppe_active) || !sw' \
	"$TREE/target/linux/sanechips/files/drivers/net/ethernet/zte/zx279128s-ppe.c"
assert "overlay ppe.c carries the PPPoE offload" \
	grep -q 'case FLOW_ACTION_PPPOE_PUSH:' \
	"$TREE/target/linux/sanechips/files/drivers/net/ethernet/zte/zx279128s-ppe.c"
assert "overlay ppe.c carries the Wi-Fi IDM offload" \
	grep -q 'zx_idm_flow_port(adapter,' \
	"$TREE/target/linux/sanechips/files/drivers/net/ethernet/zte/zx279128s-ppe.c"
assert_one_line "overlay ppe.c stays a bounded diff (trap fix + FFE seam + PPPoE and IDM offload)" 310 30 \
	"target/linux/sanechips/files/drivers/net/ethernet/zte/zx279128s-ppe.c"

if [ "$APPLY_FAILED" != 0 ]; then
	echo "apply.sh: $REPORT records structural failures; the tree is NOT in the state this script promises" >&2
	exit 1
fi

echo "overlay applied to $TREE (base $BASE_SHA); assertions recorded in $REPORT"
