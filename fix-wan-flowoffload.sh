#!/bin/sh
# AW1000 Ultra / byteultraV2 fix: cellular WAN was being added to the fw4
# software flowtable after the WAN interface number drifted (ccmni1 -> ccmni2).
#
# The firewall4 template excluded only the literal name "ccmni1" from flow
# offload, but the cellular WAN interface number changes between boots/PDNs
# (ccmni0/1/2/3...). When the WAN became ccmni2, LAN<->cellular flows were
# offloaded into the software flowtable. Bulk flows (speed tests) look fast,
# but short browsing flows / some devices stall or lose connectivity.
#
# This script:
#   1. changes the firewall4 template exclusion to the wildcard "ccmni*" and
#      "tailscale*" so the cellular WAN is never software-flow-offloaded;
#   2. fixes /etc/init.d/byte-performance, whose 5-minute WAN watchdog also
#      referenced "ccmni1" and could disable the performance profile when the
#      WAN interface was named ccmni2;
#   3. reloads the firewall and verifies the new rule is active.
#
# Safe to re-run (idempotent). Creates backups under /root/aw1000-flowfix-*.
# Usage (on the router as root):
#   sh fix-wan-flowoffload.sh          # apply
#   sh fix-wan-flowoffload.sh --check  # report only, no changes
set -eu

T=/usr/share/firewall4/templates/ruleset.uc
BP=/etc/init.d/byte-performance
MODE=apply
[ "${1:-}" = "--check" ] && MODE=check

die() { echo "STOP: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root on the router"

echo "== AW1000 flow-offload fix =="
[ -f "$T" ] || die "missing $T (is this firewall4/OpenWrt 25.12?)"
[ -f "$BP" ] || die "missing $BP"

echo "-- current forward rule:"
grep -n 'flow offload @ft' "$T" || true
echo "-- current WAN device:"
wan=$(awk 'NR>1 && $2=="00000000" {print $1; exit}' /proc/net/route 2>/dev/null || true)
echo "   ${wan:-none}"
echo "-- conntrack entries currently marked OFFLOAD:"
grep -c '\[OFFLOAD\]' /proc/net/nf_conntrack 2>/dev/null || true

if [ "$MODE" = check ]; then
	grep -q 'iifname != "ccmni\*"' "$T" && echo "template: OK (wildcard present)" || echo "template: NEEDS PATCH"
	grep -q 'sys/class/net/\$wan' "$BP" && echo "byte-performance: OK (dynamic WAN)" || echo "byte-performance: NEEDS PATCH"
	exit 0
fi

BK=/root/aw1000-flowfix-$(date +%Y%m%d-%H%M%S)
mkdir -p "$BK"
chmod 700 "$BK"

# 1. firewall4 template: exclude every ccmni* interface from flow offload
cp -a "$T" "$BK/ruleset.uc"
if grep -q 'iifname != "ccmni1"' "$T"; then
	sed -i 's/iifname != "ccmni1" iifname != "tailscale0" oifname != "ccmni1" oifname != "tailscale0"/iifname != "ccmni*" iifname != "tailscale*" oifname != "ccmni*" oifname != "tailscale*"/' "$T"
fi
grep -q 'iifname != "ccmni\*"' "$T" || die "template patch did not apply; restored backup not needed, no changes made to firewall yet"
echo "-- template patched"

# 2. byte-performance: WAN watchdog must follow the default route, not ccmni1
cp -a "$BP" "$BK/byte-performance"
if grep -q 'sys/class/net/ccmni1' "$BP"; then
	cat > "$BP" <<'EOF'
#!/bin/sh /etc/rc.common
# Byte Ultra: persistent performance setup at boot.
START=99
boot() {
	start
}
start() {
	[ -e /etc/tuning.disable ] && exit 0
	/usr/sbin/byte-zram-setup >/tmp/byte-performance.log 2>&1
	/usr/sbin/byte-performance-apply >>/tmp/byte-performance.log 2>&1
	# Auto-disable tuning if WAN is not up 5 minutes after boot.
	# Uses the default-route device: the cellular WAN may be ccmni0/1/2/3...
	(
		sleep 300
		wan=$(awk 'NR>1 && $2=="00000000" {print $1; exit}' /proc/net/route 2>/dev/null)
		state=$(cat "/sys/class/net/$wan/operstate" 2>/dev/null)
		carrier=$(cat "/sys/class/net/$wan/carrier" 2>/dev/null)
		if [ -z "$wan" ] || ! grep -qE "^[[:space:]]*$wan[[:space:]]+00000000" /proc/net/route 2>/dev/null || { [ "$state" != "up" ] && [ "$state" != "unknown" ]; } || [ "$carrier" != "1" ]; then
			touch /etc/tuning.disable
		fi
	) >/dev/null 2>&1 &
}
EOF
	chmod 755 "$BP"
	echo "-- byte-performance patched"
else
	echo "-- byte-performance already dynamic"
fi

# 3. reload firewall (rebuilds nft ruleset from the patched template)
echo "-- reloading firewall"
/etc/init.d/firewall reload >"$BK/firewall-reload.log" 2>&1 || {
	rc=$?
	echo "firewall reload failed ($rc); log follows:" >&2
	tail -20 "$BK/firewall-reload.log" >&2
	exit 1
}

# 4. verify
sleep 1
RULE=$(nft list chain inet fw4 forward 2>/dev/null | grep 'flow add @ft' || true)
echo "-- active forward flow rule:"
echo "   $RULE"
case "$RULE" in
	*'ccmni*'*) ;;
	*) echo "WARNING: wildcard not visible in active rule; check $BK" >&2 ;;
esac
grep -q 'iifname != "ccmni1"' "$T" && die "template still contains ccmni1"

echo "-- flowtable devices:"
nft -s list flowtables 2>/dev/null | grep -A3 'flowtable ft' || true

echo "-- conntrack OFFLOAD entries after reload:"
grep -c '\[OFFLOAD\]' /proc/net/nf_conntrack 2>/dev/null || true

echo "Done. Backup: $BK"
echo "Note: existing connections stay where they are; new connections will"
echo "route on the CPU path (no software flow offload for ccmni*)."
echo "If the WAN is up and browsing is still slow on one device, check its"
echo "Wi-Fi band/link (2.4 GHz SSID Byte vs 5 GHz Byte5) separately."
