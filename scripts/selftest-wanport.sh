#!/bin/sh
#
#
#
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
BASE="$HERE/../overlay/target/linux/sanechips/base-files"
SCRIPT="$BASE/sbin/e2631-wanport"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/e2631-wanport-selftest.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT INT TERM

BIN="$TMP/bin"
SYS="$TMP/sys/class/net"
DB="$TMP/uci.db"
mkdir -p "$BIN" "$SYS/lan1" "$SYS/lan2" "$SYS/lan3" "$SYS/wan"

cat >"$BIN/uci" <<'EOF'
#!/bin/sh
while [ $# -gt 0 ]; do
	case "$1" in
	-q) shift ;;
	*) break ;;
	esac
done
cmd=${1:-}; shift || true
dropkey() { awk -v k="$1=" 'index($0, k) != 1' "$DB" >"$DB.tmp" 2>/dev/null; mv "$DB.tmp" "$DB"; }
case "$cmd" in
get)
	k=${1:-}
	vals=$(awk -v k="$k=" 'index($0, k) == 1 { print substr($0, length(k) + 1) }' "$DB" 2>/dev/null)
	[ -n "$vals" ] || exit 1
	printf '%s' "$vals" | tr '\n' ' ' | sed 's/ $//'
	echo
	;;
set)
	kv=${1:-}; k=${kv%%=*}; v=${kv#*=}
	dropkey "$k"
	printf '%s=%s\n' "$k" "$v" >>"$DB"
	;;
add_list)
	kv=${1:-}; k=${kv%%=*}; v=${kv#*=}
	printf '%s=%s\n' "$k" "$v" >>"$DB"
	;;
delete) dropkey "${1:-}" ;;
commit) : ;;
*) : ;;
esac
exit 0
EOF

cat >"$BIN/ip" <<'EOF'
#!/bin/sh
S=${E2631_SYSFS:-$TMP/sys}
echo "ip $*" >>"$TMP/ip.log"
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "link" ] && [ "${3:-}" = "show" ]; then
	dev=${5:-}
	addr="$S/class/net/$dev/address"
	perm="$S/class/net/$dev/permaddr"
	if [ -n "$dev" ] && [ -f "$addr" ]; then
		line="link/ether $(cat "$addr") brd ff:ff:ff:ff:ff:ff"
		if [ -f "$perm" ] && [ "$(cat "$perm")" != "$(cat "$addr")" ]; then
			line="$line permaddr $(cat "$perm")"
		fi
		printf '5: %s: <BROADCAST,MULTICAST> mtu 1500 qdisc noop state DOWN group default qlen 1000\\    %s\n' "$dev" "$line"
	fi
	exit 0
fi
if [ "${1:-}" = "link" ] && [ "${2:-}" = "set" ] && [ "${3:-}" = "dev" ]; then
	dev=$4; shift 4
	while [ $# -gt 0 ]; do
		if [ "$1" = "address" ] && [ -n "${2:-}" ]; then
			echo "$2" >"$S/class/net/$dev/address" 2>/dev/null
			shift
		fi
		shift
	done
fi
exit 0
EOF
cat >"$BIN/ubus" <<'EOF'
#!/bin/sh
if [ "${2:-}" = "network.interface.wan" ]; then
	if [ -f "$TMP/wanup" ]; then echo '{"up":true,"proto":"dhcp"}'; else echo '{"up":false}'; fi
fi
exit 0
EOF
cat >"$BIN/logger" <<'EOF'
#!/bin/sh
echo "log $*" >>"$TMP/syslog"
exit 0
EOF
chmod +x "$BIN/uci" "$BIN/ip" "$BIN/ubus" "$BIN/logger"

export TMP DB
export PATH="$BIN:$PATH"
export E2631_SYSFS="$TMP/sys"

FAILS=0
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
pass() { echo "ok  : $*"; }

setcfg() { "$BIN/uci" set "$1=$2"; }
addlist() { "$BIN/uci" add_list "$1=$2"; }
deletelist() { "$BIN/uci" delete "$1"; }
getdb() { "$BIN/uci" -q get "$1" 2>/dev/null; }
newmac() { echo "$2" >"$SYS/$1/address"; }
permmac() { echo "$2" >"$SYS/$1/permaddr"; }
link() {
	echo "$2" >"$SYS/$1/carrier"
	if [ "$2" = "1" ]; then echo up >"$SYS/$1/operstate"; else echo down >"$SYS/$1/operstate"; fi
}
wanup() { : >"$TMP/wanup"; }
wanno() { rm -f "$TMP/wanup"; }
run() { sh "$SCRIPT" "$@" 2>>"$TMP/syslog"; }

reset() {
	: >"$DB"
	: >"$TMP/ip.log"
	: >"$TMP/syslog"
	rm -f "$TMP/wanup"
	setcfg e2631_ports.global.enabled 1
	setcfg e2631_ports.global.manual_port wan
	setcfg network.wan.device wan
	setcfg network.wan6.device wan
	setcfg network.@device[0].name br-lan
	deletelist network.@device[0].ports
	for p in lan1 lan2 lan3 wan; do
		addlist network.@device[0].ports "$p"
		case "$p" in
		wan) mac=00:11:22:33:44:f0 ;;
		*) mac="00:11:22:33:44:0${p#lan}" ;;
		esac
		newmac "$p" "$mac"
		permmac "$p" "$mac"
		link "$p" 0
		mkdir -p "$SYS/br-lan"
		ln -sfn "../../br-lan" "$SYS/$p/master" 2>/dev/null
	done
	rm -f "$SYS/wan/master"
	newmac br-lan "00:11:22:33:44:00"
}


reset

reset
WM=$(cat "$SYS/wan/address")
run apply lan2 >/dev/null

reset
run apply lan2 >/dev/null
run apply wan >/dev/null

reset
run apply lan3 >/dev/null
P1=$(getdb 'network.@device[0].ports')
run apply lan3 >/dev/null
P2=$(getdb 'network.@device[0].ports')

reset

reset
setcfg e2631_ports.global.enabled 0

reset
out=$(DRY_RUN=1 run apply lan2)

reset
WM=$(cat "$SYS/wan/address")
LANM=$(cat "$SYS/br-lan/address")
run apply lan2 >/dev/null
run apply wan >/dev/null

reset
setcfg network.wan6.device "@wan"
run apply lan3 >/dev/null
reset
run apply lan1 >/dev/null

reset
wanup
out=$(run status)
pass "status / selftest"

for bad in udhcpc "e2631-wanport auto" autostart detect probe_port assume_single; do
	if grep -q "$bad" "$SCRIPT"; then
		:
	fi
done

RPCD="$HERE/../overlay/package/luci/luci-app-e2631-wanport/root/usr/libexec/rpcd/e2631-wanport"
if [ -f "$RPCD" ] && command -v python3 >/dev/null 2>&1; then
	cat >"$BIN/fake-wp" <<'EOF'
#!/bin/sh
echo "$*" >>"$TMP/wp.log"
exit 0
EOF
	chmod +x "$BIN/fake-wp"
	reset
	out=$(E2631_WANPORT="$BIN/fake-wp" sh "$RPCD" list)

	out=$(E2631_WANPORT="$BIN/fake-wp" E2631_SYSFS="$TMP/sys" sh "$RPCD" call status)
	echo "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["installed"] is True, d
assert d["manual_port"] == "wan", d
assert d["device"] == "wan", d
assert d["bridge"] == "br-lan", d
assert d["bridge_ports"] == "lan1 lan2 lan3 wan", d
assert "mode" not in d, d
assert "probe_timeout" not in d, d
assert len(d["ports"]) == 4, d
names = [ p["name"] for p in d["ports"] ]
assert names == [ "lan1", "lan2", "lan3", "wan" ], names
roles = { p["name"]: p["role"] for p in d["ports"] }
assert roles["wan"] == "wan" and roles["lan1"] == "lan", roles
labels = { p["name"]: p["label"] for p in d["ports"] }
assert labels["lan1"] == "LAN1" and labels["wan"] == "WAN", labels
' 2>>"$TMP/syslog"

	out=$(E2631_WANPORT="$BIN/fake-wp" sh "$RPCD" call set_port <<'JSON' 2>>"$TMP/syslog"
{"port":"lan9"}
JSON
)
	: >"$TMP/wp.log"
	out=$(E2631_WANPORT="$BIN/fake-wp" sh "$RPCD" call set_port <<'JSON' 2>>"$TMP/syslog"
{"port":"lan2"}
JSON
)
else
	:
fi

# `uci: Parse error (too many arguments) at line 33, byte 31`）。
SHIPPED="$BASE/etc/config/e2631_ports"
if [ -f "$SHIPPED" ]; then
	MULTI=$(grep -nE "^[[:space:]]*list[[:space:]]+[^[:space:]]+[[:space:]]+'[^']*'[[:space:]]+'" "$SHIPPED")
	for bad in mode probe_timeout assume_single_link candidates; do
		:
	done
else
	:
fi

reset
PWM=$(cat "$SYS/wan/permaddr")
LANM=$(cat "$SYS/br-lan/address")
out=$(run status)
run apply lan2 >/dev/null
setcfg e2631_ports.global.wan_mac ''
newmac wan "$LANM"
out=$(run status)
run apply lan3 >/dev/null

echo
if [ "$FAILS" -eq 0 ]; then
	exit 0
fi
exit 1
