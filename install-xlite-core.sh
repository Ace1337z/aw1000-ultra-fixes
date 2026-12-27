#!/bin/sh
# Install the xlite Xray core as /usr/bin/xray for passwall2 (AW1000 Ultra,
# aarch64). Backs up the existing strx core to /usr/bin/xray.strx.bak.
#
#   sh install-xlite-core.sh             install xlite
#   sh install-xlite-core.sh --rollback  restore the strx backup
set -u

REPO=Ace1337z/aw1000-ultra-fixes
TAG=xlite-core
ASSET=xlite-aarch64
URL="https://github.com/$REPO/releases/download/$TAG/$ASSET"
URL2="https://raw.githubusercontent.com/$REPO/main/$ASSET"
SHA=64f41cdeac40e4a1445becc7cb70bd5852d7370521c536da8a9b854a0e3276f6
SIZE=28311736
BIN=/usr/bin/xray
BAK=/usr/bin/xray.strx.bak

die() { echo "STOP: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root on the router"

if [ "${1:-}" = --rollback ]; then
	[ -x "$BAK" ] || die "no backup at $BAK"
	cp -a "$BIN" "$BIN.xlite.bak" 2>/dev/null || true
	cp -a "$BAK" "$BIN" && chmod 755 "$BIN"
	echo "restored: $($BIN version 2>&1 | head -1)"
	if uci -q get passwall2.@global_app[0] >/dev/null 2>&1; then
		uci -q set passwall2.@global_app[0].xray_file="$BIN"; uci -q commit passwall2
	fi
	[ "$(uci -q get passwall2.@global[0].enabled 2>/dev/null || echo 0)" = 1 ] && /etc/init.d/passwall2 restart
	exit 0
fi

echo "== downloading xlite core"
wget -qO /tmp/xray.xlite "$URL" || wget -qO /tmp/xray.xlite "$URL2" || die "download failed"
sz=$(wc -c < /tmp/xray.xlite)
[ "$sz" = "$SIZE" ] || die "wrong size: $sz (expected $SIZE)"
sum=$(sha256sum /tmp/xray.xlite | cut -d' ' -f1)
[ "$sum" = "$SHA" ] || die "sha256 mismatch: $sum"
chmod 755 /tmp/xray.xlite
/tmp/xray.xlite version >/dev/null 2>&1 || die "xlite binary does not run on this router"
echo "new: $(/tmp/xray.xlite version 2>&1 | head -1)"

if [ -e "$BIN" ] && [ ! -e "$BAK" ]; then
	cp -a "$BIN" "$BAK"
	echo "backup saved: $BAK"
fi
cp /tmp/xray.xlite "$BIN.new" && chmod 755 "$BIN.new" && mv "$BIN.new" "$BIN"
rm -f /tmp/xray.xlite

if uci -q get passwall2.@global_app[0] >/dev/null 2>&1; then
	uci -q set passwall2.@global_app[0].xray_file="$BIN"
	uci -q commit passwall2
fi

echo "installed: $($BIN version 2>&1 | head -1)"
if [ "$(uci -q get passwall2.@global[0].enabled 2>/dev/null || echo 0)" = 1 ]; then
	echo "restarting passwall2 to use xlite"
	/etc/init.d/passwall2 restart
else
	echo "passwall2 is currently disabled; xlite will be used when it starts"
fi
echo "rollback with: sh install-xlite-core.sh --rollback"
