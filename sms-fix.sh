#!/bin/sh
# AW1000 Ultra SMS auto-fix: finds SMS blockers, fixes them in place, re-checks.
#   - AT/MIPC channel dead / modem crashed -> restart telstra-modem, verify AT;
#     if MD exception (HS1/serdes) or still dead -> cold power cycle required
#   - SMS storage full      -> delete oldest stored SMS until a slot is free
#   - SMSC missing          -> set Telstra/Yes MY SMSC (+60183005208,145)
#   - CNMI not enabled      -> AT+CNMI=2,1,0,0,0 (new-SMS indication)
#   - RAT locked 5G SA only -> apply LTE + 5G NSA with all supported bands
#   - LuCI read < stored    -> restart rpcd
# Usage: sh sms-fix.sh          diagnose + fix
#        sh sms-fix.sh --wait   fix, then wait 120 s for a test SMS
set -u

WAIT=0; SECS=120
if [ "${1:-}" = "--wait" ]; then
	WAIT=1
	[ -n "${2:-}" ] && SECS=$2
fi

if [ -x /usr/bin/mipc-at ]; then MIPCAT=/usr/bin/mipc-at
elif [ -x /opt/telstra/bin/mipc-at ]; then MIPCAT=/opt/telstra/bin/mipc-at
elif [ -x /usr/bin/telstra-at ]; then MIPCAT=/usr/bin/telstra-at
else MIPCAT=$(command -v mipc-at 2>/dev/null || true)
fi
[ -n "$MIPCAT" ] || { echo "STOP: mipc-at not found (old/incomplete firmware?)"; exit 1; }
mkdir -p /tmp/telstra
LOCK=/tmp/telstra/cli.lock

S() { LD_LIBRARY_PATH=/opt/telstra/lib flock "$LOCK" "$MIPCAT" "$1" 2>&1 | tr -d '\000\r'; }
at_ok() { S 'AT' | grep -q 'OK'; }
used_tot() { S 'AT+CPMS?' | awk -F'[ ,]+' '/\+CPMS/{print $3" "$4;exit}'; }
count_sms() { S 'AT+CMGL="ALL"' | grep -c '^+CMGL:'; }
rat_mode() { ubus call luci.mipc-modem bands_get 2>/dev/null | jsonfilter -e '@.mode' 2>/dev/null; }

echo "== AW1000 SMS AUTO-FIX =="
echo "AT tool: $MIPCAT"
fix=""

# 0. Is the modem AT/MIPC channel actually alive?
if ! at_ok; then
	echo "CHECK: AT/MIPC channel is NOT ANSWERING (modem/MIPC not responding)."
	exc=$((dmesg 2>/dev/null | grep -c 'MD exception') + 0)
	if [ "$exc" -gt 0 ]; then
		echo "CHECK: modem MD exception detected in dmesg (HS1/serdes crash)."
		echo "       A cold power cycle is required (unplug power 30 s)."
	fi
	if ! ubus list luci.mipc-modem >/dev/null 2>&1; then
		echo "CHECK: ubus luci.mipc-modem missing (firmware UI/backend too old - reflash latest byteultraV2)."
	fi
	echo "FIX: restarting telstra-modem and waiting for AT channel..."
	killall telstra-cli mipc-at mipc_cli 2>/dev/null
	/etc/init.d/telstra-modem stop >/dev/null 2>&1
	sleep 2
	/etc/init.d/telstra-modem start >/dev/null 2>&1
	i=0
	while [ "$i" -lt 60 ]; do
		at_ok && break
		sleep 2; i=$((i + 1))
	done
	if ! at_ok; then
		echo "RESULT: SMS NOT WORKING - modem AT/MIPC not responding (state=$(telstra-state 2>/dev/null || echo '?'), MD exceptions=$exc)"
		echo "        Do a FULL COLD POWER CYCLE: unplug power adapter 30 s, plug in, wait 2-3 min."
		echo "        If it still fails: run fix-no-signal-modem.sh; if still failing it is a unit modem fault."
		exit 1
	fi
	fix="$fix modem-restart;"
	echo "     AT channel OK after restart"
fi

# 1. modem state check (informational; AT works)
st=$(telstra-state 2>/dev/null || echo 0)

# 2. SMS storage full -> free slots by deleting oldest
set -- $(used_tot); n=${1:-}; m=${2:-}
if [ -n "$m" ] && [ "$n" -ge "$m" ]; then
	echo "FIX: SMS storage full ($n/$m) -> deleting oldest messages until a slot is free"
	del=0
	while :; do
		set -- $(used_tot); n=${1:-}; m=${2:-}
		[ -n "$m" ] && [ "$n" -lt "$m" ] && break
		idx=$(S 'AT+CMGL="ALL"' | sed -n 's/^+CMGL: *\([0-9]*\),.*/\1/p' | head -1)
		[ -n "$idx" ] || break
		S "AT+CMGD=$idx" >/dev/null
		del=$((del + 1))
		[ "$del" -ge 20 ] && break
	done
	fix="$fix storage-cleared($del);"
	set -- $(used_tot); n=${1:-}; m=${2:-}
	echo "     storage: ${n:-?}/${m:-?}"
fi

# 3. SMSC missing
if [ "$(S 'AT+CSCA?' | grep -c '^+CSCA:.*"')" != 1 ]; then
	echo "FIX: SMSC missing -> setting Telstra/Yes MY SMSC (+60183005208,145)"
	S 'AT+CSCA="+60183005208",145' >/dev/null
	fix="$fix smsc-set;"
fi

# 4. CNMI new-SMS indication
cnmi=$(S 'AT+CNMI?' | sed -n 's/^+CNMI: *//p' | head -1 | tr -d ' ')
case "$cnmi" in
	2,1,*|1,1,*) ;;
	*)
		echo "FIX: CNMI [$cnmi] -> AT+CNMI=2,1,0,0,0"
		out=$(S 'AT+CNMI=2,1,0,0,0')
		case "$out" in *OK*) fix="$fix cnmi-set;";; esac
		;;
esac

# 5. RAT locked 5G SA only -> switch to LTE + 5G NSA all supported bands
mode=$(rat_mode)
if [ "$mode" = "NR5G" ]; then
	echo "FIX: RAT MODE is 5G SA only -> switching to LTE + 5G NSA (all supported bands)"
	g=$(ubus call luci.mipc-modem bands_get 2>/dev/null)
	L=$(printf '%s' "$g" | jsonfilter -e '@.lte_supported' 2>/dev/null)
	N=$(printf '%s' "$g" | jsonfilter -e '@.nr_supported' 2>/dev/null)
	out=$(ubus call luci.mipc-modem bands_set "{\"mode\":\"LTE:NR5G\",\"nrmode\":\"1\",\"lte\":\"$L\",\"nr\":\"$N\"}" 2>&1)
	echo "$out" | tr -d '\r' | sed 's/^/     /'
	case "$out" in *'"code": 0'*|*'"code":0'*) fix="$fix sa-to-nsa;";; esac
	echo "     waiting for modem redial..."
	i=0
	while [ "$i" -lt 40 ]; do
		st=$(telstra-state 2>/dev/null || echo 0)
		[ "$st" = 4 ] && break
		sleep 2; i=$((i + 1))
	done
	sleep 5
fi

# 6. LuCI backend read mismatch -> restart rpcd
if ubus list luci.mipc-modem >/dev/null 2>&1; then
	k=$(count_sms)
	r=$(timeout 10 ubus call luci.mipc-modem sms_read 2>/dev/null | grep -c '"index"')
	if [ "$k" -gt 0 ] && [ "$r" -lt "$k" ]; then
		echo "FIX: LuCI read ($r) < stored ($k) -> restarting rpcd"
		/etc/init.d/rpcd restart >/dev/null 2>&1
		sleep 3
		fix="$fix rpcd-restart;"
	fi
fi

# --- final check ---
echo "-- final status"
t=$(telstra-state 2>/dev/null || echo 0)
at_ok || echo "AT channel: STILL DEAD"
set -- $(used_tot); n=${1:-}; m=${2:-}
csca=$(S 'AT+CSCA?' | grep -c '^+CSCA:.*"')
cops=$(S 'AT+COPS?' | sed -n 's/^+COPS: *//p' | head -1)
q=$(S 'AT+CSQ' | awk -F'[ :,]+' '/\+CSQ/{print $2;exit}')
cnmi=$(S 'AT+CNMI?' | sed -n 's/^+CNMI: *//p' | head -1)
mode=$(rat_mode)
k=$(count_sms)
r=0
ubus list luci.mipc-modem >/dev/null 2>&1 && r=$(timeout 10 ubus call luci.mipc-modem sms_read 2>/dev/null | grep -c '"index"')
ap=$(S 'AT'); ap=$(printf '%s' "$ap" | tr -d '\r\n'); [ "$ap" = "OK" ] || ap=DEAD
echo "MODEM: state=$t; AT=$ap"
echo "STORAGE: ${n:-?}/${m:-?}"
echo "SMSC: $([ "$csca" = 1 ] && echo OK || echo MISSING)"
echo "OPERATOR: $cops"
echo "SIGNAL: CSQ=$q"
echo "CNMI: $cnmi"
echo "RAT MODE: ${mode:-?}"
echo "SMS stored: $k (LuCI read: $r)"
echo "FIXES APPLIED: ${fix:-none}"

bad=""
[ "$t" = 4 ] || bad="$bad modem=$t;"
[ -n "$m" ] && [ "$n" -ge "$m" ] && bad="$bad storage-full($n/$m);"
[ "$csca" = 1 ] || bad="$bad no-smsc;"
case "$cops" in *'"'*) ;; *) bad="$bad no-reg;" ;; esac
[ -n "$q" ] && [ "$q" != 99 ] || bad="$bad no-signal;"

if [ -n "$bad" ]; then
	echo "RESULT: SMS NOT WORKING -$bad"
	echo "If AT=DEAD or modem state is not 4: cold power cycle (unplug power 30 s)."
	exit 1
fi

if [ "$WAIT" = 0 ]; then
	echo "RESULT: SMS FIXED/READY - send a test SMS and Refresh LuCI;"
	echo "        for a real delivery check run: sh $0 --wait"
	exit 0
fi

echo "== WAIT: send a test SMS from a phone to this router's SIM now (${SECS}s) =="
i=0
while [ "$i" -lt "$SECS" ]; do
	sleep 2; i=$((i + 2))
	nn=$(count_sms)
	if [ "$nn" -gt "$k" ]; then
		echo "NEW SMS RECEIVED (stored $k -> $nn)"
		echo "RESULT: SMS WORKING (delivery confirmed)"
		exit 0
	fi
done
echo "RESULT: NO NEW SMS RECEIVED (stored count stayed $k after ${SECS}s)"
echo "Remaining causes: carrier/SIM SMS provisioning, sender number/SMSC mismatch,"
echo "or network not delivering SMS. Test the SIM in a phone or contact carrier."
exit 1
