#!/bin/sh
# AW1000 Ultra SMS check.
#   sh sms-check.sh              config/health check
#   sh sms-check.sh --wait       wait for a new incoming SMS (default 120 s)
#   sh sms-check.sh --wait 60    same, 60 s timeout
set -u

WAIT=0; SECS=120
if [ "${1:-}" = "--wait" ]; then
	WAIT=1
	[ -n "${2:-}" ] && SECS=$2
fi

S() { LD_LIBRARY_PATH=/opt/telstra/lib flock /tmp/telstra/cli.lock /usr/bin/mipc-at "$1" 2>&1 | tr -d '\000\r'; }

b=""
echo "== AW1000 SMS CHECK =="

t=$(telstra-state 2>/dev/null || echo 0)
[ "$t" = 4 ] && echo "MODEM: OK (state 4)" || { echo "MODEM: NOT UP (telstra-state=$t)"; b="$b modem=$t;"; }

p=$(S 'AT+CPMS?')
u=$(printf '%s\n' "$p" | awk -F'[ ,]+' '/\+CPMS/{print $3"/"$4;exit}')
n=${u%/*}; m=${u#*/}
if [ -z "$m" ]; then
	echo "STORAGE: no reply to AT+CPMS?"
	b="$b no-modem-reply;"
elif [ "$n" -ge "$m" ]; then
	echo "STORAGE: FULL $u - delete old SMS first"
	b="$b storage-full;"
else
	echo "STORAGE: OK $u"
fi

c=$(S 'AT+CSCA?' | grep -c '^+CSCA:.*"')
[ "$c" = 1 ] && echo "SMSC: OK" || { echo "SMSC: MISSING (CSCA empty)"; b="$b no-smsc;"; }

cops=$(S 'AT+COPS?' | sed -n 's/^+COPS: *//p' | head -1)
creg=$(S 'AT+CREG?' | sed -n 's/^+CREG: *//p' | head -1)
cereg=$(S 'AT+CEREG?' | sed -n 's/^+CEREG: *//p' | head -1)
c5g=$(S 'AT+C5GREG?' | sed -n 's/^+C5GREG: *//p' | head -1)
case "$cops" in
	*'"'*) echo "OPERATOR: OK ($cops)";;
	*) echo "OPERATOR: NOT REGISTERED ($cops)"; b="$b no-reg;";;
esac
echo "REGISTRATION: CREG=[$creg] CEREG=[$cereg] C5GREG=[$c5g]"

q=$(S 'AT+CSQ' | awk -F'[ :,]+' '/\+CSQ/{print $2;exit}')
if [ -n "$q" ] && [ "$q" != 99 ]; then
	echo "SIGNAL: OK (CSQ=$q)"
else
	echo "SIGNAL: NONE (CSQ=$q)"
	b="$b no-signal;"
fi

cnmi=$(S 'AT+CNMI?' | sed -n 's/^+CNMI: *//p' | head -1)
csms=$(S 'AT+CSMS?' | sed -n 's/^+CSMS: *//p' | head -1)
echo "CNMI: [$cnmi]  CSMS: [$csms]"

mode=$(ubus call luci.mipc-modem bands_get 2>/dev/null | jsonfilter -e '@.mode' 2>/dev/null)
[ -n "$mode" ] && echo "RAT MODE: $mode"
if [ "$mode" = "NR5G" ]; then
	echo "WARNING: 5G SA only mode - some carriers do not deliver SMS over SA;"
	echo "         switch to LTE + 5G NSA (all bands) and retest if SMS is missing."
fi

k=$(S 'AT+CMGL="ALL"' | grep -c '^+CMGL:')
r=$(timeout 10 ubus call luci.mipc-modem sms_read 2>/dev/null | grep -c '"index"')
echo "SMS stored: $k (LuCI backend read: $r)"

if [ -z "$b" ]; then
	echo "CONFIG: OK (storage/SMSC/registration/signal look healthy)"
else
	echo "RESULT: SMS NOT WORKING -$b"
	exit 1
fi

if [ "$WAIT" = 0 ]; then
	echo "RESULT: SMS CONFIG OK (delivery not tested)"
	echo "To test real delivery: run this again with --wait, then send an SMS to the SIM:"
	echo "  sh $0 --wait"
	exit 0
fi

echo "== WAIT: send a test SMS from a phone to this router's SIM now (${SECS}s) =="
i=0
while [ "$i" -lt "$SECS" ]; do
	sleep 2
	i=$((i + 2))
	nn=$(S 'AT+CMGL="ALL"' | grep -c '^+CMGL:')
	if [ "$nn" -gt "$k" ]; then
		echo "NEW SMS RECEIVED (stored count $k -> $nn)"
		echo "RESULT: SMS WORKING (delivery confirmed)"
		exit 0
	fi
done
echo "RESULT: NO NEW SMS RECEIVED (count stayed $k after ${SECS}s)"
echo "Possible causes: carrier/SIM SMS provisioning, empty/wrong SMSC, sender number,"
echo "                 RAT locked to 5G SA only, or SIM SMS storage rejected."
echo "If RAT MODE is NR5G: switch Bands to LTE + 5G NSA (all bands) and retest."
exit 1
