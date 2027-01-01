#!/bin/sh
# AW1000 Ultra / Telstra 5G Modem 2 (meteor2): make the 2.5G port (eth0,
# labelled "WAN/LAN") work as both a LAN port and a WAN port automatically.
#
# On OpenWrt 25.12 / byteultra firmware eth0 defaults to a backup WAN
# interface (wanb, DHCP). A cable plugged into the 2.5G socket links up but is
# not bridged to LAN. This fix installs a small role daemon that probes eth0
# for an upstream DHCP server whenever the link comes up:
#   - DHCP offer found -> 2.5G is WAN (wanb DHCP client, firewall wan zone)
#   - no DHCP offer   -> 2.5G is bridged into br-lan as a LAN port
# The router's mobile WAN (wan) is never changed, so LAN + WAN continue to work
# together: when the 2.5G port is used as LAN the router still uses cellular
# WAN; when it is plugged into an upstream router/modem it becomes the WAN.
#
# One physical socket cannot be LAN and WAN at the same instant on an untagged
# cable. Auto mode picks the role from what is connected. Upstream devices
# using static IP / PPPoE cannot be detected by DHCP; pin them with --wan.
#
# Usage:
#   sh fix-2.5g-lan.sh              install auto LAN/WAN role (reboot needed)
#   sh fix-2.5g-lan.sh --reboot     install and reboot automatically
#   sh fix-2.5g-lan.sh --lan        pin the 2.5G port as LAN only
#   sh fix-2.5g-lan.sh --wan        pin the 2.5G port as WAN only
#   sh fix-2.5g-lan.sh --auto       restore automatic LAN/WAN role (default)
#   sh fix-2.5g-lan.sh --check      report only, change nothing
#   sh fix-2.5g-lan.sh --undo       restore saved /etc/config/network and remove hooks
#   sh fix-2.5g-lan.sh --undo --reboot
#
# Undo backup: /root/network.sebelum-baiki
# Mode file:   /etc/25g-mode  (auto, lan or wan)
# Hook:        /etc/hotplug.d/iface/10-25g-role
# Init:        /etc/init.d/25g-role
# Helper:      /usr/sbin/25g-role.sh
set -u

ASAL=/root/network.sebelum-baiki
NOTA=/etc/hotplug.d/iface/10-25g-role
OLDNOTA=/etc/hotplug.d/iface/10-eth0-lan
HELPER=/usr/sbin/25g-role.sh
INIT=/etc/init.d/25g-role
MODEFILE=/etc/25g-mode
ACTION=apply
ROLE=auto
REBOOT=0
for arg in "$@"; do
	case "$arg" in
		--check) ACTION=check ;;
		--undo) ACTION=undo ;;
		--lan) ROLE=lan ;;
		--wan) ROLE=wan ;;
		--auto) ROLE=auto ;;
		--reboot) REBOOT=1 ;;
		-h|--help)
			sed -n '2,/^set -u$/p' "$0" 2>/dev/null | sed '$d; s/^# \{0,1\}//'
			exit 0 ;;
		*) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
	esac
done

say() { echo "$*"; }
die() { echo >&2; echo "STOP: $*" >&2; echo "Router was not changed." >&2; exit 1; }
do_reboot() {
	[ "$REBOOT" = 1 ] || return 0
	echo "-- rebooting in 2 seconds"
	sleep 2
	sync
	reboot
}
keep_add() {
	[ -f /etc/sysupgrade.conf ] || : > /etc/sysupgrade.conf
	grep -qxF "$1" /etc/sysupgrade.conf 2>/dev/null || echo "$1" >> /etc/sysupgrade.conf
}
keep_drop() {
	[ -f /etc/sysupgrade.conf ] || return 0
	grep -vxF "$1" /etc/sysupgrade.conf > /tmp/sysupgrade.tadi 2>/dev/null || true
	mv /tmp/sysupgrade.tadi /etc/sysupgrade.conf 2>/dev/null || true
}

if [ "$ACTION" = check ]; then
	echo "== AW1000 Ultra 2.5G port check =="
	echo "board: $(cat /tmp/sysinfo/board_name 2>/dev/null || echo unknown)"
	echo "eth0: $([ -d /sys/class/net/eth0 ] && echo present || echo missing)"
	echo "br-lan: $([ -d /sys/class/net/br-lan ] && echo present || echo missing)"
	echo "eth0 in br-lan: $([ -d /sys/class/net/eth0/brport ] && echo yes || echo no)"
	echo "current role: $(cat /tmp/25g-role 2>/dev/null || echo unknown)"
	echo "configured mode: $(cat "$MODEFILE" 2>/dev/null || echo auto)"
	echo "init script: $([ -x "$INIT" ] && echo present || echo absent)"
	echo "role helper: $([ -x "$HELPER" ] && echo present || echo absent)"
	echo "hotplug hook: $([ -e "$NOTA" ] && echo present || echo absent)"
	echo "old LAN-only hook: $([ -e "$OLDNOTA" ] && echo present || echo absent)"
	echo "wanb configured: $(uci -q get network.wanb >/dev/null 2>&1 && echo yes || echo no)"
	echo "wanb auto: $(uci -q get network.wanb.auto 2>/dev/null || echo default)"
	echo "wanb disabled: $(uci -q get network.wanb.disabled 2>/dev/null || echo no)"
	echo "eth0 in bridge UCI: $(uci show network 2>/dev/null | grep -q "ports=.*eth0" && echo yes || echo no)"
	echo "config backup: $([ -s "$ASAL" ] && echo present || echo absent)"
	echo "sysupgrade keep: $(grep -qxF "$HELPER" /etc/sysupgrade.conf 2>/dev/null && echo yes || echo no)"
	if [ -x "$INIT" ] && [ -x "$HELPER" ] && [ -e "$NOTA" ]; then
		echo "state: FIXED"
	else
		echo "state: NOT FIXED"
	fi
	exit 0
fi

if [ "$ACTION" = undo ]; then
	[ -s "$ASAL" ] || die "backup $ASAL not found; nothing to restore."
	cp -p "$ASAL" /etc/config/network || die "could not restore /etc/config/network."
	rm -f "$NOTA" "$OLDNOTA" "$HELPER" "$MODEFILE"
	if [ -x "$INIT" ]; then
		"$INIT" disable >/dev/null 2>&1 || true
	fi
	rm -f "$INIT" /etc/rc.d/S9025g-role /etc/rc.d/K1025g-role
	for f in "$HELPER" "$INIT" "$NOTA" "$OLDNOTA" "$MODEFILE" "/etc/rc.d/S9025g-role" "/etc/rc.d/K1025g-role"; do
		keep_drop "$f"
	done
	rm -f /tmp/25g-role /tmp/25g-probe.out /tmp/25g-probe.sh
	echo "RESTORED: original /etc/config/network restored; 2.5G role files removed."
	echo "Type 'reboot' and press Enter to switch back."
	do_reboot
	exit 0
fi

# ---- apply ----
[ "$(cat /tmp/sysinfo/board_name 2>/dev/null)" = "telstra,meteor2" ] ||
	die "this is not a Telstra 5G Modem 2 (telstra,meteor2)."
[ -d /sys/class/net/eth0 ] && [ -d /sys/class/net/br-lan ] ||
	die "2.5G port (eth0) or LAN bridge (br-lan) not found."

cp /etc/config/network /tmp/network.tadi ||
	die "could not save a temporary copy of /etc/config/network."
[ -f /etc/config/firewall ] && cp /etc/config/firewall /tmp/firewall.tadi
[ -e "$ASAL" ] || cp -p /etc/config/network "$ASAL" ||
	die "could not save the original backup $ASAL."

rollback() {
	cp /tmp/network.tadi /etc/config/network 2>/dev/null || true
	[ -f /tmp/firewall.tadi ] && cp /tmp/firewall.tadi /etc/config/firewall 2>/dev/null || true
	rm -f "$HELPER" "$INIT" "$NOTA" /tmp/network.tadi /tmp/firewall.tadi
	die "$1"
}

# Remove eth0 from any static bridge ports list; role daemon adds it
# dynamically for LAN mode and leaves it free for WAN mode.
for s in $(uci show network 2>/dev/null | sed -n "s/^network\.\([^.]*\)\.ports=.*'eth0'.*/\1/p"); do
	uci del_list "network.$s.ports=eth0" 2>/dev/null || true
done

# Keep wanb/wanb6 configured for WAN role, but do not auto-start at boot:
# the role daemon starts them only when the 2.5G port is detected as WAN.
if ! uci -q get network.wanb >/dev/null 2>&1; then
	uci set network.wanb=interface || rollback "could not add network.wanb."
	uci set network.wanb.device=eth0
	uci set network.wanb.proto=dhcp
	uci set network.wanb.metric=20
fi
uci delete network.wanb.disabled 2>/dev/null || true
uci set network.wanb.auto=0 || rollback "could not update network.wanb."

if ! uci -q get network.wanb6 >/dev/null 2>&1; then
	uci set network.wanb6=interface || rollback "could not add network.wanb6."
	uci set network.wanb6.proto=dhcpv6
	uci set network.wanb6.device=@wanb
fi
uci delete network.wanb6.disabled 2>/dev/null || true
uci set network.wanb6.auto=0 || rollback "could not update network.wanb6."

# Restore the eth0 MAC device section if an earlier LAN-only fix removed it.
ethsec=0
i=0
while n=$(uci -q get "network.@device[$i].name" 2>/dev/null); do
	[ "$n" = eth0 ] && ethsec=1
	i=$((i + 1))
done
if [ "$ethsec" = 0 ]; then
	w=$(tr -d '\000\r\n' < /mnt/vendor/nvcfg/wan_mac 2>/dev/null | tr A-F a-f)
	echo "$w" | grep -qE '^[0-9a-f]{2}(:[0-9a-f]{2}){5}$' || w=""
	s=$(uci add network device) || rollback "could not add eth0 device section."
	uci set "network.$s.name=eth0"
	[ -n "$w" ] && uci set "network.$s.macaddr=$w"
fi

# Ensure the firewall wan zone covers wanb/wanb6.
i=0
wan=""
while n=$(uci -q get "firewall.@zone[$i].name" 2>/dev/null); do
	[ "$n" = wan ] && wan=$i
	i=$((i + 1))
done
if [ -n "$wan" ]; then
	for x in wanb wanb6; do
		if ! uci -q get "firewall.@zone[$wan].network" 2>/dev/null | tr ' ' '\n' | grep -qx "$x"; then
			uci add_list "firewall.@zone[$wan].network=$x" || rollback "could not update firewall wan zone."
		fi
	done
	uci commit firewall || rollback "uci commit firewall failed; original settings restored."
fi
uci commit network || rollback "uci commit network failed; original settings restored."

printf '%s\n' "$ROLE" > "$MODEFILE" || rollback "could not write $MODEFILE."

cat > "$HELPER" <<'HELPER_EOF'
#!/bin/sh
# Adaptive role for the AW1000 Ultra 2.5G port (eth0).
# auto: probe for an upstream DHCP server on link-up. Offer -> WAN (wanb);
# no offer -> LAN (bridge member of br-lan).
DEV=eth0
BR=br-lan
MODE_FILE=/etc/25g-mode
STATE_FILE=/tmp/25g-role
log() { logger -t 25g-role "$*" 2>/dev/null || true; }
mode() { cat "$MODE_FILE" 2>/dev/null || echo auto; }
carrier() { cat /sys/class/net/$DEV/carrier 2>/dev/null || echo 0; }
in_bridge() { [ -d "/sys/class/net/$DEV/brport" ]; }

stop_wan() {
	ubus call network.interface.wanb down >/dev/null 2>&1
	ubus call network.interface.wanb6 down >/dev/null 2>&1
}
detach_lan() {
	in_bridge || return 0
	ubus call network.interface.lan remove_device "{\"name\":\"$DEV\"}" >/dev/null 2>&1
	sleep 1
	in_bridge && ip link set dev "$DEV" nomaster 2>/dev/null
	return 0
}
attach_lan() {
	ip link set dev "$DEV" up 2>/dev/null
	i=0
	while [ ! -d "/sys/class/net/$BR" ] && [ $i -lt 10 ]; do
		sleep 1
		i=$((i + 1))
	done
	[ -d "/sys/class/net/$BR" ] || return 1
	if ! in_bridge; then
		ubus call network.interface.lan add_device "{\"name\":\"$DEV\",\"link-ext\":true}" >/dev/null 2>&1
		sleep 1
		in_bridge || ip link set dev "$DEV" master "$BR" 2>/dev/null
	fi
	in_bridge
}
role_lan() {
	stop_wan
	attach_lan
	echo lan > "$STATE_FILE"
}
role_wan() {
	echo wan > "$STATE_FILE"
	detach_lan
	ip link set dev "$DEV" up 2>/dev/null
	ubus call network.interface.wanb up >/dev/null 2>&1
	sleep 2
	ubus call network.interface.wanb6 up >/dev/null 2>&1
}
probe_wan() {
	ip link set dev "$DEV" up 2>/dev/null
	i=0
	while [ "$(carrier)" != 1 ] && [ $i -lt 5 ]; do
		sleep 1
		i=$((i + 1))
	done
	[ "$(carrier)" = 1 ] || return 1
	printf '%s\n' '#!/bin/sh' '[ "$1" = bound ] && echo "$ip" > /tmp/25g-probe.out' 'exit 0' > /tmp/25g-probe.sh
	chmod 755 /tmp/25g-probe.sh
	rm -f /tmp/25g-probe.out
	ip -4 addr flush dev "$DEV" scope global 2>/dev/null
	timeout 8 udhcpc -f -n -q -t 4 -T 1 -i "$DEV" -s /tmp/25g-probe.sh >/dev/null 2>&1
	[ -s /tmp/25g-probe.out ]
}
handle_link_up() {
	case "$(mode)" in
		lan)
			role_lan
			log "mode=lan: link up, 2.5G in LAN"
			;;
		wan)
			stop_wan
			role_wan
			log "mode=wan: link up, 2.5G is WAN"
			;;
		*)
			echo probing > "$STATE_FILE"
			stop_wan
			detach_lan
			if probe_wan; then
				role_wan
				log "auto: upstream DHCP found, 2.5G is WAN"
			else
				role_lan
				log "auto: no upstream DHCP, 2.5G is LAN"
			fi
			;;
	esac
}
handle_no_link() {
	case "$(mode)" in
		wan)
			stop_wan
			role_wan
			log "mode=wan: no link yet, WAN interface enabled"
			;;
		*)
			role_lan
			log "mode=$(mode): no link, 2.5G prepared as LAN"
			;;
	esac
}
daemon() {
	mkdir -p /tmp
	i=0
	while [ $i -lt 30 ]; do
		ubus call network.interface.lan status >/dev/null 2>&1 && break
		i=$((i + 1))
		sleep 1
	done
	ip link set dev "$DEV" up 2>/dev/null
	last=$(carrier)
	if [ "$last" = 1 ]; then
		handle_link_up
	else
		handle_no_link
	fi
	last=$(carrier)
	while :; do
		sleep 2
		c=$(carrier)
		if [ "$c" != "$last" ]; then
			log "eth0 carrier $last -> $c"
			if [ "$c" = 1 ]; then
				handle_link_up
			else
				log "2.5G link down"
			fi
			last=$c
		fi
		# Repair LAN bridge membership if netifd reloaded the bridge.
		if [ "$(cat "$STATE_FILE" 2>/dev/null)" = lan ] && [ "$(mode)" != wan ] && ! in_bridge && [ -d "/sys/class/net/$BR" ]; then
			attach_lan
		fi
	done
}
lan_ifup() {
	[ -d "/sys/class/net/$BR" ] || return 0
	if [ "$(mode)" = lan ] || [ "$(cat "$STATE_FILE" 2>/dev/null)" = lan ]; then
		attach_lan
		return 0
	fi
	if [ "$(mode)" = auto ] && [ "$(carrier)" != 1 ]; then
		attach_lan
	fi
}
case "${1:-}" in
	daemon) daemon ;;
	lan-ifup) lan_ifup ;;
	rescan)
		mode=$(mode)
		log "manual rescan (mode=$mode)"
		if [ "$(carrier)" = 1 ]; then
			handle_link_up
		else
			handle_no_link
		fi
		;;
	*)
		echo "Usage: $0 daemon|lan-ifup|rescan" >&2
		exit 2
		;;
esac
HELPER_EOF
chmod 755 "$HELPER" || rollback "could not make $HELPER executable."

cat > "$INIT" <<'INIT_EOF'
#!/bin/sh /etc/rc.common
START=90
STOP=10
USE_PROCD=1
start_service() {
	procd_open_instance
	procd_set_param command /usr/sbin/25g-role.sh daemon
	procd_set_param respawn
	procd_set_param stdout 0
	procd_set_param stderr 0
	procd_close_instance
}
INIT_EOF
chmod 755 "$INIT" || rollback "could not make $INIT executable."

cat > "$NOTA" <<'HOOK_EOF'
#!/bin/sh
# Adaptive 2.5G port role hook. Installed by fix-2.5g-lan.sh.
[ "$ACTION" = ifup ] && [ "$INTERFACE" = lan ] || exit 0
[ -x /usr/sbin/25g-role.sh ] && /usr/sbin/25g-role.sh lan-ifup >/dev/null 2>&1
exit 0
HOOK_EOF
chmod 755 "$NOTA" || rollback "could not make $NOTA executable."

rm -f "$OLDNOTA"
"$INIT" enable >/dev/null 2>&1 || rollback "could not enable $INIT."

keep_drop "$OLDNOTA"
for f in "$HELPER" "$INIT" "$NOTA" "$MODEFILE" "/etc/rc.d/S9025g-role" "/etc/rc.d/K1025g-role"; do
	keep_add "$f"
done
rm -f /tmp/network.tadi /tmp/firewall.tadi

echo "DONE: 2.5G port (eth0) role mode: $ROLE."
if [ "$ROLE" = auto ]; then
	echo "Auto: upstream DHCP on 2.5G -> WAN; otherwise -> LAN."
else
	echo "Pinned role: $ROLE (use --auto for automatic LAN/WAN detection)."
fi
echo "Reboot required: type 'reboot' and press Enter (or rerun with --reboot)."
echo "Undo later with: sh $0 --undo"
do_reboot
