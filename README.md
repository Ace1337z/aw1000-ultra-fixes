# AW1000 Ultra — fixes

Small, standalone patch scripts for Telstra 5G Modem 2 / Arcadyne AW1000 Ultra
routers running the `byteultraV2` firmware.

## `fix-2.5g-lan.sh`
Fixes the 2.5G port (`eth0`, labelled **WAN/LAN**) when a cable plugged into it
links up but has no internet: on OpenWrt 25.12 / byteultra firmware netifd
keeps `eth0` as a WAN/backup-WAN interface, so it is not bridged to LAN.
This script disables the `eth0` WAN interface, removes the `eth0` device from
`/etc/config/network`, and installs a persistent hotplug hook
(`/etc/hotplug.d/iface/10-eth0-lan`) that adds `eth0` to `br-lan` at every LAN
ifup. It keeps a backup at `/root/network.sebelum-baiki` and refuses to run if
the 2.5G port is currently up as an upstream internet WAN.
**Do not use this fix if the 2.5G port is your upstream internet cable**
(for example a fibre modem). After the fix, do not add or edit `eth0` in the
Network menu; that recreates the WAN interface and breaks the port again.

One-liner for other users (run in the router shell / ttyd as root; reboots
automatically):
```sh
wget -qO /tmp/fix-2.5g-lan.sh https://raw.githubusercontent.com/Ace1337z/aw1000-ultra-fixes/main/fix-2.5g-lan.sh && sh /tmp/fix-2.5g-lan.sh --reboot
```
Read-only check:
```sh
wget -qO /tmp/fix-2.5g-lan.sh https://raw.githubusercontent.com/Ace1337z/aw1000-ultra-fixes/main/fix-2.5g-lan.sh && sh /tmp/fix-2.5g-lan.sh --check
```
Undo the fix (restores saved network config and removes the hotplug hook):
```sh
sh /tmp/fix-2.5g-lan.sh --undo
```
## `fix-wan-flowoffload.sh`

Fixes slow web browsing / devices reporting "no internet" while speed tests
still look fine: the firewall4 template excluded flow offload only for the
literal interface `ccmni1`, but the cellular WAN interface number changes
(`ccmni0/1/2/3...`). When the WAN is `ccmni2` etc., cellular flows are added to
the software flowtable and stall browsing.

Also fixes the `byte-performance` WAN watchdog that referenced `ccmni1`.

Run on the router as root (idempotent, creates a backup under `/root/aw1000-flowfix-*`):

```sh
wget -qO /tmp/fix-wan-flowoffload.sh https://raw.githubusercontent.com/Ace1337z/aw1000-ultra-fixes/main/fix-wan-flowoffload.sh && sh /tmp/fix-wan-flowoffload.sh
```

Read-only check:

```sh
sh /tmp/fix-wan-flowoffload.sh --check
```

After running, the script reloads the firewall and prints the active flow rule
(it must contain `ccmni*`) and the count of offloaded conntrack entries (should
be 0 for new connections).

## `fix-no-signal-modem.sh`

For units with **no signal and no internet** on byteultraV2 (6.12.118): the
modem MD fails its HS1 handshake (`drv_serdes_l1p5.c:469` assert,
`md_boot_stats0/1 = 0x5443000C / 0x53320000`, no `ccmni*` interface).

It re-binds the MT6330 PMIC LP driver (re-applies stock RF/modem power control),
restarts the telstra modem stack, reloads WAN, and checks for a default route.
If the modem still does not come up it reports the MD errors and tells you to do
a full cold power cycle (unplug power 30 s); `--poweroff` runs `sync; poweroff`
for you. `--check` only reports (no changes).

Run on the router as root:

```sh
wget -qO /tmp/fix-no-signal-modem.sh https://raw.githubusercontent.com/Ace1337z/aw1000-ultra-fixes/main/fix-no-signal-modem.sh && sh /tmp/fix-no-signal-modem.sh
```

Report-only / poweroff variants:

```sh
sh /tmp/fix-no-signal-modem.sh --check
sh /tmp/fix-no-signal-modem.sh --poweroff
```

No internet? Copy the script to the router by USB or paste it into the router
shell and run `sh fix-no-signal-modem.sh`.

## `aw-bands-tui.sh`

Terminal version of the updated LuCI Bands page, for units whose web UI is not
updated. Same three lock modes (LTE only / 5G SA only / LTE + 5G NSA), shared
5G NR list, individual band toggles, and the same backend call
(`ubus call luci.mipc-modem bands_set`). Shows current modem mode/bands and
target lock, serving cell/CA, Apply and Undo.

Run on the router as root:

```sh
sh aw-bands-tui.sh           # interactive
sh aw-bands-tui.sh --show    # print current state
```

## `install-xlite-core.sh`

Replace the passwall2 `xray` core (strx_ws_0.1.5) with the **xlite** core
(Xray 25.10.15.3 Custom, aarch64). Downloads the binary from the
`xlite-core` release of this repo, verifies sha256
`64f41cdeac40e4a1445becc7cb70bd5852d7370521c536da8a9b854a0e3276f6`, saves the
old core as `/usr/bin/xray.strx.bak`, installs xlite as `/usr/bin/xray`, sets
`passwall2.@global_app[0].xray_file=/usr/bin/xray`, and restarts passwall2 if
it is enabled.

Run on the router as root:

```sh
wget -qO /tmp/install-xlite.sh https://raw.githubusercontent.com/Ace1337z/aw1000-ultra-fixes/main/install-xlite-core.sh && sh /tmp/install-xlite.sh
```

Rollback to the old strx core:

```sh
sh /tmp/install-xlite.sh --rollback
```

Direct file: [`xlite-aarch64`](xlite-aarch64) (28,311,736 B, sha256 `64f41cdeac40e4a1445becc7cb70bd5852d7370521c536da8a9b854a0e3276f6`), also attached to the [`xlite-core` release](https://github.com/Ace1337z/aw1000-ultra-fixes/releases/tag/xlite-core).

## `sms-check.sh`

SMS verdict check plus real delivery watch. Prints MODEM / STORAGE / SMSC /
REGISTRATION (CREG/CEREG/C5GREG) / SIGNAL / CNMI / RAT MODE and stored SMS count
vs LuCI backend read. Default mode checks config only (`RESULT: SMS CONFIG OK
(delivery not tested)`). Use `--wait` to really test reception:

```sh
sh /tmp/sms-check.sh --wait
```

It waits up to 120 s for the stored SMS count to increase; `RESULT: SMS WORKING
(delivery confirmed)` when a new SMS arrives, otherwise `NO NEW SMS RECEIVED`.
Warns when the router is locked to 5G SA only (`RAT MODE: NR5G`) - some carriers
do not deliver SMS over SA; switch Bands to LTE + 5G NSA.

```sh
wget -qO /tmp/sms-check.sh https://raw.githubusercontent.com/Ace1337z/aw1000-ultra-fixes/main/sms-check.sh && sh /tmp/sms-check.sh
```

## `sms-fix.sh`

Auto-diagnose and fix SMS blockers in place: detects dead AT/MIPC channel (modem crash / MIPC down) and restarts the modem stack (reports MD exception/cold-power-cycle if dead), restarts modem if down, frees full
SIM SMS storage (deletes oldest messages), sets SMSC if missing, enables
`AT+CNMI=2,1,0,0,0`, switches 5G-SA-only band lock to LTE + 5G NSA (all bands),
restarts rpcd if LuCI read lags, re-checks and prints `RESULT: SMS FIXED/READY`
or `RESULT: SMS NOT WORKING -<reasons>`.

```sh
wget -qO /tmp/sms-fix.sh https://raw.githubusercontent.com/Ace1337z/aw1000-ultra-fixes/main/sms-fix.sh && sh /tmp/sms-fix.sh
# real delivery test (waits 120 s for a test SMS):
wget -qO /tmp/sms-fix.sh https://raw.githubusercontent.com/Ace1337z/aw1000-ultra-fixes/main/sms-fix.sh && sh /tmp/sms-fix.sh --wait
```
