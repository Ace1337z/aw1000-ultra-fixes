#!/bin/sh
# AW1000 Ultra (byteultraV2, 6.12.118): no signal / no internet because the
# modem MD fails its HS1 handshake (drv_serdes_l1p5.c:469 assert,
# md_boot_stats 0x5443000C / 0x53320000 -> no ccmni interface).
#
# In-place recovery attempted:
#   1. re-bind the MT6330 PMIC LP driver (m2-mt6330-lp) to re-apply stock
#      RF/modem power-control registers;
#   2. cleanly restart the telstra modem stack and wait for modem state 4;
#   3. bring the WAN interface back up and check for a default route;
#   4. if still failing, tells you to do a FULL COLD POWER CYCLE
#      (--poweroff runs 'sync; poweroff' first).
#
# Usage:
#   sh fix-no-signal-modem.sh             # try recovery
#   sh fix-no-signal-modem.sh --check     # report only, no changes
#   sh fix-no-signal-modem.sh --poweroff  # recovery, then power off if still bad
set -u

POWEROFF=0
CHECK=0
for a in "$@"; do
	case "$a" in
		--poweroff) POWEROFF=1 ;;
		--check) CHECK=1 ;;
	esac
done

die() { echo "STOP: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root on the router"

DRV=/sys/bus/spmi/drivers/m2-mt6330-lp
DEV=0-04

wan_dev() { ip route 2>/dev/null | awk '$1=="default" && $2=="via" {print $5; exit}'; }
md_exceptions() { dmesg 2>/dev/null | grep -c 'MD exception'; }

echo "== AW1000 no-signal / modem HS1 fix =="
echo "kernel: $(uname -r)"
echo "cmdline slot/root: $(tr ' ' '\n' < /proc/cmdline | grep -E 'bootslot=|root=' | tr '\n' ' ')"
echo "telstra-state: $(/usr/sbin/telstra-state 2>/dev/null || echo 0)"
echo "default route dev: $(wan_dev || true)"
echo "ccmni up: $(ip -br addr 2>/dev/null | awk '/^ccmni/ && $2 != "DOWN" {print $1" "$3}' | tr '\n' ' ')"
echo "dmesg MD exceptions: $(md_exceptions)"
echo "WAN sigs fix: $(grep -q 'CALIBRAT/ML0D_000' /usr/sbin/telstra-sigs 2>/dev/null && echo present || echo MISSING)"
echo "protected data OK file: $([ -e /tmp/telstra/OK ] && echo present || echo MISSING)"

# Boot image identity for the slot we are actually running.
bootslot=$(tr ' ' '\n' < /proc/cmdline | sed -n 's/^bootslot=//p')
case "$bootslot" in
	a) bdev=p26; bexpect=197a73663dc3f36a4fc9771255faf82eb432887aab6b93631b783f75b99f5245 ;;
	b) bdev=p39; bexpect=bfa2fae7bca8ef4cb371c1f8ddca1f71c7c6706c452a0e53befd992aa42dbb2c ;;
	*) bdev=; bexpect= ;;
esac
if [ -n "$bdev" ] && [ -r "/dev/mmcblk0$bdev" ]; then
	bsha=$(sha256sum "/dev/mmcblk0$bdev" 2>/dev/null | cut -d' ' -f1)
	if [ "$bsha" = "$bexpect" ]; then
		echo "boot image ($bdev): matches current byteultraV2 release"
	else
		echo "WARNING: slot ${bootslot} boot image hash $bsha != current release $bexpect"
		echo "         reflash current byteultraV2 (/i-b.sh from slot A or /i.sh from slot B)"
	fi
fi

# --- 1. MT6330 PMIC LP driver ---
echo "-- MT6330 PMIC LP driver"
if [ -d "$DRV" ]; then
	if [ "$CHECK" = 0 ]; then
		[ -e "$DRV/$DEV" ] && echo "$DEV" > "$DRV/unbind" 2>/dev/null || true
		sleep 1
		echo "$DEV" > "$DRV/bind" 2>/dev/null || echo "WARN: could not bind $DEV to m2-mt6330-lp"
		sleep 1
		echo "bound: $([ -e "$DRV/$DEV" ] && echo yes || echo no)"
	else
		echo "bound: $([ -e "$DRV/$DEV" ] && echo yes || echo no) (check only)"
	fi
	# New probe lines appear in dmesg even if the ring buffer wrapped.
	dmesg 2>/dev/null | grep -iE 'm2-mt6330|RF/modem power-control' | tail -5
else
	echo "WARN: $DRV missing (unexpected kernel?)"
fi

# --- already healthy? ---
st=$(/usr/sbin/telstra-state 2>/dev/null || echo 0)
wan=$(wan_dev)
if [ "$st" = 4 ] && [ -n "$wan" ]; then
	echo "Modem is already up (state 4, default via $wan). Nothing to fix."
	exit 0
fi
if [ "$CHECK" = 1 ]; then
	echo "CHECK: modem not up. Re-run without --check to try recovery."
	exit 0
fi

# --- 2. restart the modem stack cleanly ---
echo "-- stopping stuck setup helpers"
for p in $(ps w 2>/dev/null | awk '/telstra\.sh telstra setup|telstra-cli|mipc-at|mipc_cli/ && !/awk/ {print $1}'); do
	kill "$p" 2>/dev/null || true
done
/etc/init.d/telstra-modem stop >/dev/null 2>&1 || true
sleep 2
for n in ccci_mdinit ccci_fsd mtk_netagent thermal_core mipc-at mipc_cli; do
	killall "$n" 2>/dev/null || true
done
sleep 1

echo "-- starting modem stack"
/etc/init.d/telstra-modem start >/dev/null 2>&1 || true

i=0
st=0
while [ "$i" -lt 60 ]; do
	st=$(/usr/sbin/telstra-state 2>/dev/null || echo 0)
	[ "$st" = 4 ] && break
	sleep 2
	i=$((i + 1))
done
echo "modem state after check $i: $st"

if [ "$st" = 4 ]; then
	echo "-- bringing WAN back up"
	/etc/init.d/network reload >/dev/null 2>&1 || true
	sleep 8
	wan=$(wan_dev)
	if [ -n "$wan" ]; then
		echo "SUCCESS: modem up, default route via $wan"
		ip -4 addr show "$wan" 2>/dev/null | grep 'inet ' || true
		ping -c 1 -W 3 1.1.1.1 >/dev/null 2>&1 && echo "ping 1.1.1.1: OK" || echo "ping 1.1.1.1: failed (check APN/SIM/data)"
		exit 0
	fi
	echo "Modem state 4 but no default route; reloading WAN once more"
	ubus call network.interface.wan down >/dev/null 2>&1 || true
	ubus call network.interface.wan up >/dev/null 2>&1 || true
	sleep 12
	wan=$(wan_dev)
	if [ -n "$wan" ]; then
		echo "SUCCESS: WAN up via $wan"
		exit 0
	fi
fi

# --- 3. still failing: report and cold-boot guidance ---
echo
echo "STILL FAILING: modem MD did not come up (HS1/serdes assert)."
echo "Recent MD errors:"
dmesg 2>/dev/null | grep -iE 'MD exception|md_boot_stats|serdes|fatal error code' | tail -10
echo
echo "Do a FULL COLD POWER CYCLE now:"
echo "  1. unplug the router power adapter"
echo "  2. wait 30 seconds"
echo "  3. plug it back in and wait 2-3 minutes"
if [ "$POWEROFF" = 1 ]; then
	echo "Powering off now (sync; poweroff). Unplug power for 30 s, then power on."
	sync
	sleep 2
	poweroff
else
	echo "Or run this script again with --poweroff to shut down cleanly first."
fi
