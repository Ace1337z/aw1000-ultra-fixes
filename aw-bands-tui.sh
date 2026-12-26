#!/bin/sh
# AW1000 Ultra — terminal version of the updated LuCI Bands page
# (/cgi-bin/luci/admin/modem/bands). Same modes, shared NR list, per-band
# selection and same backend call (ubus luci.mipc-modem bands_set).
#
#   sh aw-bands-tui.sh          interactive menu
#   sh aw-bands-tui.sh --show   print current state and exit
set -u

BGET='ubus call luci.mipc-modem bands_get'
jf() { jsonfilter -e "@.$1" 2>/dev/null; }
norm() { printf '%s\n' "$1" | tr ' ' '\n' | grep -E '^[0-9]+$' | sort -n | uniq | tr '\n' ' ' | sed 's/ $//'; }
has() { case " $1 " in *" $2 "*) return 0 ;; *) return 1 ;; esac; }
addb() { # list band -> add if missing
	has "$1" "$2" || printf '%s %s' "$1" "$2" | sed 's/^ //'
}
delb() { # list band -> remove
	for x in $1; do [ "$x" = "$2" ] || printf '%s ' "$x"; done | sed 's/ $//'
}
toggle() { # list band -> toggled list
	if has "$1" "$2"; then delb "$1" "$2"; else addb "$1" "$2"; fi
}

load_state() {
	g=$($BGET 2>/dev/null)
	ok=$(printf '%s' "$g" | jf ok)
	hmode=$(printf '%s' "$g" | jf mode)
	he5=$(printf '%s' "$g" | jf e5g)
	hrat=$(printf '%s' "$g" | jf rat_mode)
	hlte=$(norm "$(printf '%s' "$g" | jf lte)")
	hnr=$(norm "$(printf '%s' "$g" | jf nr)")
	supL=$(norm "$(printf '%s' "$g" | jf lte_supported)")
	supN=$(norm "$(printf '%s' "$g" | jf nr_supported)")
	case "$hmode" in
		LTE) wmode=LTE ;;
		NR5G) wmode=SA ;;
		LTE:NR5G) wmode=NSA ;;
		*) wmode=NSA ;;
	esac
	wlte=$hlte; wnr=$hnr
	if [ "$wmode" = NSA ]; then
		[ -n "$wlte" ] || wlte=$supL
		[ -n "$wnr" ] || wnr=$supN
	fi
}

set_mode() {
	wmode=$1
	case $wmode in
		LTE) [ -n "$wlte" ] || wlte=$supL; wnr="" ;;
		SA) wlte=""; [ -n "$wnr" ] || wnr=$supN ;;
		NSA) [ -n "$wlte" ] || wlte=$supL; [ -n "$wnr" ] || wnr=$supN ;;
	esac
}

mode_label() {
	case "$1" in
		LTE) echo "LTE only" ;;
		SA) echo "5G SA only" ;;
		NSA) echo "LTE + 5G NSA" ;;
	esac
}
cur_label() {
	case "$hmode" in
		LTE) echo "LTE only" ;;
		NR5G) echo "5G SA only" ;;
		LTE:NR5G) echo "LTE + 5G NSA" ;;
		*) echo "${hmode:-unknown} (rat ${hrat:-?}, E5GOPT ${he5:-?})" ;;
	esac
}
bands_text() { # list prefix(e.g. B/n) -> B1+B3
	out=""
	for b in $1; do
		if [ -z "$out" ]; then out="${2}${b}"; else out="$out+${2}${b}"; fi
	done
	printf '%s' "$out"
}

show_plan() {
	echo
	echo "  Current modem mode : $(cur_label)"
	echo "  Current LTE bands  : $(bands_text "$hlte" B || true)"
	echo "  Current 5G NR bands: $(bands_text "$hnr" n || true)"
	echo "  ------------------------------------------------------------"
	echo "  Target mode        : $(mode_label "$wmode")"
	echo "  Target LTE bands   : $(bands_text "$wlte" B || true)"
	echo "  Target 5G NR bands : $(bands_text "$wnr" n || true)"
	echo "  Target count       : $(printf '%s %s\n' "$wlte" "$wnr" | wc -w | tr -d ' ') band(s)"
	if [ "$wmode" = LTE ]; then
		echo "  Summary            : LTE only — only the selected LTE bands are allowed."
	elif [ "$wmode" = SA ]; then
		echo "  Summary            : 5G SA only — LTE is disabled; only selected 5G NR bands are used."
	else
		echo "  Summary            : LTE + 5G NSA — only selected LTE and 5G NR bands are used."
	fi
}

edit_group() { # kind
	kind=$1
	if [ "$kind" = LTE ]; then sup=$supL; else sup=$supN; fi
	echo
	echo "  Available ${kind} bands:"
	for b in $sup; do
		if [ "$kind" = LTE ]; then cur=$wlte; else cur=$wnr; fi
		if has "$cur" "$b"; then mark="[x]"; else mark="[ ]"; fi
		printf '  %s %s' "$mark" "$b"
	done
	echo
	printf '  Toggle %s band numbers (space separated), "all", "none", Enter=back: ' "$kind"
	IFS= read -r ans || return
	[ -n "$ans" ] || return
	case "$ans" in
		all) if [ "$kind" = LTE ]; then wlte=$supL; else wnr=$supN; fi; return ;;
		none) if [ "$kind" = LTE ]; then wlte=""; else wnr=""; fi; return ;;
	esac
	cur=""
	[ "$kind" = LTE ] && cur=$wlte || cur=$wnr
	for b in $ans; do
		case " $sup " in
			*" $b "*) cur=$(toggle "$cur" "$b") ;;
			*) echo "  ignoring unsupported $kind band: $b" ;;
		esac
	done
	if [ "$kind" = LTE ]; then wlte=$(norm "$cur"); else wnr=$(norm "$cur"); fi
}

apply_plan() {
	if [ "$wmode" = LTE ]; then
		[ -n "$wlte" ] || { echo "  Select at least one LTE band for LTE only."; return; }
		mode=LTE; nrmode=0; lte=$wlte; nr=""
	elif [ "$wmode" = SA ]; then
		[ -n "$wnr" ] || { echo "  Select at least one 5G NR band for 5G SA only."; return; }
		mode=NR5G; nrmode=2; lte=""; nr=$wnr
	else
		{ [ -n "$wlte" ] && [ -n "$wnr" ]; } || { echo "  LTE + 5G NSA needs at least one LTE band AND one 5G NR band."; return; }
		mode=LTE:NR5G; nrmode=1; lte=$wlte; nr=$wnr
	fi
	echo "  Applying: $(mode_label "$wmode") LTE=[$lte] NR=[$nr] ..."
	res=$(ubus call luci.mipc-modem bands_set "{\"mode\":\"$mode\",\"nrmode\":\"$nrmode\",\"lte\":\"$lte\",\"nr\":\"$nr\"}" 2>&1)
	printf '%s\n' "$res"
	case "$res" in
		*'"code": 0'*|*'"code":0'*)
			echo "  Applied. Modem redials WAN in the background (~15-30 s)."
			sleep 3
			load_state
			;;
		*)
			echo "  Apply failed; check modem state (telstra-state) and try again."
			;;
	esac
}

show_serving() {
	echo
	echo "  Serving cell:"
	ubus call telstra-cell status 2>/dev/null | tr -d '\r\n\t' | sed 's/  */ /g' | cut -c1-400; echo
	echo "  Carrier aggregation:"
	ubus call luci.mipc-modem ca 2>/dev/null | grep -E '"(label|band)"' | tr -d '\r\n\t' | sed 's/  */ /g' | cut -c1-400; echo
}

load_state
if [ "${1:-}" = --show ]; then
	show_plan
	exit 0
fi
if [ "$ok" != 1 ]; then
	echo "No reply from modem (telstra-state=$(telstra-state 2>/dev/null || echo 0)). Fix modem/WAN first."
	exit 1
fi

while :; do
	show_plan
	echo
	echo "  l) LTE only           s) 5G SA only        n) LTE + 5G NSA"
	echo "  b) toggle LTE bands   r) toggle 5G NR bands"
	echo "  p) Apply              u) Undo (reload current)   i) serving cell/CA"
	echo "  q) Quit"
	printf '  Choice: '
	IFS= read -r ch || break
	case "$ch" in
		l) set_mode LTE ;;
		s) set_mode SA ;;
		n) set_mode NSA ;;
		b) edit_group LTE ;;
		r) edit_group NR ;;
		p) apply_plan ;;
		u) load_state; echo "  Reverted to current modem bands." ;;
		i) show_serving ;;
		q|Q) break ;;
		"") ;;
		*) echo "  Unknown choice: $ch" ;;
	esac
done
