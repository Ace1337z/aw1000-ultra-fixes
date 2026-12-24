# AW1000 Ultra — fixes

Small, standalone patch scripts for Telstra 5G Modem 2 / Arcadyne AW1000 Ultra
routers running the `byteultraV2` firmware.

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
