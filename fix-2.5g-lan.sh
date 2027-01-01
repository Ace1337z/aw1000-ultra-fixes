#!/bin/sh
# AW1000 Ultra / Telstra 5G Modem 2 (meteor2): make the 2.5G port (eth0,
# labelled "WAN/LAN") work as a LAN port.
#
# On OpenWrt 25.12 / byteultra firmware the 2.5G port is handed to netifd as a
# WAN/backup-WAN interface.  A cable plugged into it links up, but there is no
# LAN/internet path.  This script disables the eth0 WAN interface, removes the
# eth0 device from /etc/config/network, and installs a persistent hotplug hook
# that adds eth0 to br-lan at every LAN ifup.
#
# The port must NOT be your upstream internet cable (e.g. fibre modem).  The
# script checks whether the eth0 interface is currently up and refuses to
# change anything in that case.
#
# Usage:
#   sh fix-2.5g-lan.sh              apply fix (reboot afterwards)
#   sh fix-2.5g-lan.sh --reboot     apply fix and reboot automatically
#   sh fix-2.5g-lan.sh --check      report only, change nothing
#   sh fix-2.5g-lan.sh --undo       restore saved /etc/config/network and remove hook
#   sh fix-2.5g-lan.sh --undo --reboot
#
# Undo backup: /root/network.sebelum-baiki
# Hook:        /etc/hotplug.d/iface/10-eth0-lan
set -u

ASAL=/root/network.sebelum-baiki
NOTA=/etc/hotplug.d/iface/10-eth0-lan
MODE=apply
REBOOT=0
for arg in "$@"; do
	case "$arg" in
		--check) MODE=check ;;
		--undo) MODE=undo ;;
		--reboot) REBOOT=1 ;;
		-h|--help)
			sed -n '2,/^set -u$/p' "$0" 2>/dev/null | sed '$d; s/^# \{0,1\}//'
			exit 0 ;;
		*) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
	esac
done

say() { echo "$*"; }
die() { echo >&2; echo "STOP: $*" >&2; echo "Router was not changed." >&2; exit 1; }
cari() { uci show network 2>/dev/null | sed -n "s/^network\.\([^.]*\)\.$1='$2'\$/\1/p"; }
eth0_configured() { grep -qE "(name|ports).*eth0" /etc/config/network 2>/dev/null; }
eth0_active_wan() {
	for s in $(cari device eth0); do
		if ubus call "network.interface.$s" status 2>/dev/null | grep -q '"up": true'; then
			echo "$s"
			return 0
		fi
	done
	return 1
}
do_reboot() {
	[ "$REBOOT" = 1 ] || return 0
	echo "-- rebooting in 2 seconds"
	sleep 2
	sync
	reboot
}

if [ "$MODE" = check ]; then
	echo "== AW1000 Ultra 2.5G port check =="
	echo "board: $(cat /tmp/sysinfo/board_name 2>/dev/null || echo unknown)"
	echo "eth0: $([ -d /sys/class/net/eth0 ] && echo present || echo missing)"
	echo "br-lan: $([ -d /sys/class/net/br-lan ] && echo present || echo missing)"
	echo "eth0 in br-lan: $([ -d /sys/class/net/eth0/brport ] && echo yes || echo no)"
	echo "hotplug hook: $([ -e "$NOTA" ] && echo present || echo absent)"
	echo "eth0 in network config: $(eth0_configured && echo yes || echo no)"
	w=$(eth0_active_wan 2>/dev/null || true)
	echo "eth0 interface up as WAN: ${w:-no}"
	echo "config backup: $([ -s "$ASAL" ] && echo present || echo absent)"
	echo "sysupgrade keep: $(grep -qxF "$NOTA" /etc/sysupgrade.conf 2>/dev/null && echo yes || echo no)"
	if [ -e "$NOTA" ] && ! eth0_configured; then
		echo "state: FIXED"
	elif [ -d /sys/class/net/eth0/brport ]; then
		echo "state: LAN-ACTIVE"
	else
		echo "state: NOT FIXED"
	fi
	exit 0
fi

if [ "$MODE" = undo ]; then
	[ -s "$ASAL" ] || die "backup $ASAL not found; nothing to restore."
	cp -p "$ASAL" /etc/config/network || die "could not restore /etc/config/network."
	rm -f "$NOTA"
	if [ -f /etc/sysupgrade.conf ]; then
		sed -i '/10-eth0-lan/d' /etc/sysupgrade.conf 2>/dev/null || true
	fi
	echo "RESTORED: original /etc/config/network restored; hotplug hook removed."
	echo "Type 'reboot' and press Enter to switch back."
	do_reboot
	exit 0
fi

# ---- apply ----
[ "$(cat /tmp/sysinfo/board_name 2>/dev/null)" = "telstra,meteor2" ] ||
	die "this is not a Telstra 5G Modem 2 (telstra,meteor2)."
[ -d /sys/class/net/eth0 ] && [ -d /sys/class/net/br-lan ] ||
	die "2.5G port (eth0) or LAN bridge (br-lan) not found."

if [ -e "$NOTA" ] && ! eth0_configured; then
	echo "ALREADY FIXED: 2.5G port hook is already installed."
	if [ -d /sys/class/net/eth0/brport ]; then
		echo "eth0 is already a LAN bridge port. Nothing to do."
	else
		echo "eth0 is not in br-lan yet; a reboot is needed."
		do_reboot
	fi
	exit 0
fi

w=$(eth0_active_wan 2>/dev/null || true)
[ -z "$w" ] || die "2.5G port is currently used for upstream internet (interface '$w' is up). Do not apply this fix on a WAN/uplink port."

cp /etc/config/network /tmp/network.tadi ||
	die "could not save a temporary copy of /etc/config/network."
[ -e "$ASAL" ] || cp -p /etc/config/network "$ASAL" ||
	die "could not save the original backup $ASAL."

# Disable interfaces using eth0 (wanb/wanb6/etc.), then delete eth0 device
# sections and remove eth0 from any bridge ports list.
for s in $(cari device eth0); do
	for t in "$s" $(cari device "@$s"); do
		uci set "network.$t.disabled=1" 2>/dev/null || true
	done
done
while s=$(cari name eth0 | head -n 1) && [ -n "$s" ]; do
	uci delete "network.$s" || break
done
for s in $(uci show network 2>/dev/null | grep "\.ports=.*'eth0'" | cut -d. -f2); do
	uci del_list "network.$s.ports=eth0" 2>/dev/null || true
done
uci commit network || die "uci commit network failed."

# Persistent hook: add 2.5G port to LAN bridge on every LAN ifup.
cat > "$NOTA" <<'HOOK'
#!/bin/sh
# 2.5G port (eth0) as LAN port. Do not add/change eth0 in the Network menu;
# that lets netifd re-create the WAN interface and break the port again.
[ "$ACTION" = "ifup" ] && [ "$INTERFACE" = "lan" ] || exit 0
[ -d /sys/class/net/eth0 ] && [ ! -d /sys/class/net/eth0/brport ] || exit 0
ubus call network.interface.lan add_device '{"name":"eth0","link-ext":true}' 2>/dev/null
sleep 1
[ -d /sys/class/net/eth0/brport ] || ip link set dev eth0 master br-lan 2>/dev/null
[ -d /sys/class/net/eth0/brport ] && logger -t eth0-lan "port 2.5G added to LAN bridge"
HOOK
chmod 755 "$NOTA" || die "could not make hotplug hook executable."
grep -qxF "$NOTA" /etc/sysupgrade.conf 2>/dev/null || echo "$NOTA" >> /etc/sysupgrade.conf

if eth0_configured || [ ! -s "$NOTA" ]; then
	uci revert network 2>/dev/null || true
	cp /tmp/network.tadi /etc/config/network 2>/dev/null || true
	rm -f "$NOTA"
	[ -f /etc/sysupgrade.conf ] && sed -i '/10-eth0-lan/d' /etc/sysupgrade.conf 2>/dev/null || true
	die "changes could not be saved; original settings were restored."
fi
rm -f /tmp/network.tadi

echo "DONE: 2.5G port (eth0) will be added to LAN at boot."
echo "Reboot required: type 'reboot' and press Enter (or rerun with --reboot)."
echo "Undo later with: sh $0 --undo"
do_reboot
