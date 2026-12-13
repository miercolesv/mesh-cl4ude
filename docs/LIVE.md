# Live monitoring on OpenWrt 25.12.6

**Upgrading an existing mesh to 0.6.0?** Use the [controller-first instructions](DISCOVERY.md#upgrade-existing-nodes) for the new dependencies and startup order.

Run mesh-agent on every AP, including the Flint 2. Install mesh-controller and luci-app-mesh only on the Flint. Each configured node has its own procd worker. Local sampling runs directly. Remote workers use one persistent Dropbear SSH connection per AP. No extra TCP listener, Python runtime on the router or changes to usteer are needed.

## Upgrade from 0.2.0

Only the Flint needs new packages. Keep all existing agents, SSH keys and UCI settings. Copy the two unsigned APKs from a trusted build to /tmp. On the Flint run

```sh
apk add --allow-untrusted /tmp/mesh-controller-0.6.0-r1.apk /tmp/luci-app-mesh-0.6.0-r1.apk &&
/etc/init.d/meshmon restart &&
/etc/init.d/rpcd restart
```

Refresh LuCI with Ctrl+F5 after two samples. Monitoring reconnects and history restarts. No Wi-Fi restart is required.

## Reading alerts

- Each AP card flags associations at or below −75 dBm. This is a per-sample warning, with no automatic steering. Counts include stations beyond the 64 shown in the detail view.
- A connected uplink below 1000 Mbps is flagged by default. To flag anything below 2.5 Gbps for a node, run `uci set meshmon.hall.min_mbps='2500'` followed by `uci commit meshmon`. Change it back to 1000 when intentionally using a gigabit port. The threshold affects display only.
- On a Cudy M3000 with a missing wan interface or no specified port, the dashboard marks the sole active eth0 or eth1 as inferred. Multiple live links require a manual choice. Once the cable is verified, use `uci set meshmon.hall.port='eth0'` and `uci commit meshmon` to pin that port. This also lets the dashboard distinguish a down port from an unknown one.
- Interfaces sharing a PHY and frequency appear together with one utilization reading. The association total remains unknown if any member has missing client data. Selecting a node shows the individual station interface names.

## Fresh install

Build the [monitoring packages](../README.md#packages) from this checkout. Copy the relevant APKs to /tmp on each device using your existing trusted administration channel. These are unsigned development builds. Check the SHA-256 values against your own build before allowing local installation. Use an image with LuCI on the Flint and matching package repositories for missing dependencies.

On each remote AP run

```sh
apk add --allow-untrusted /tmp/mesh-agent-0.6.0-r1.apk
```

On the Flint run

```sh
apk add --allow-untrusted /tmp/mesh-agent-0.6.0-r1.apk /tmp/mesh-controller-0.6.0-r1.apk /tmp/luci-app-mesh-0.6.0-r1.apk
/etc/init.d/rpcd restart
```

Restarting rpcd may require signing in again. The package supplies no configuration or automatic activation. Start with only the local section below to verify LuCI before adding peers.

## Configure the wiring

Create /etc/config/meshmon on the Flint. Replace the illustrative DNS names with resolvable hostnames or IPv4 addresses. Use named sections with up to 32 ASCII letters, digits or underscores starting with a letter or digit. The host value local is reserved for the controller. Use each physical AP once.

```uci
config node 'flint'
    option host 'local'
    option label 'Living room · Flint 2'

config node 'hall'
    option host 'hall.lan'
    option label 'Entrance hall · M3000'
    option parent 'flint'
    option port 'wan'

config node 'floor1'
    option host 'floor1.lan'
    option label 'First floor · WR3000H'
    option parent 'flint'
    option port 'wan'

config node 'attic'
    option host 'attic.lan'
    option label 'Attic · Archer C7'
    option parent 'floor1'
```

Each parent is a configured cable path. Port is the **child's** actual upstream interface. Verify the example wan values against the cables and the Ethernet section in LuCI. Leave it unset when uncertain. A CPU link can report a speed unrelated to the cable.

When replacing the attic Archer with a WR3000H, install its agent and verify its SSH identity again. Update its label, host and port. Change its parent to flint only after moving to a direct cable. Moving the M3000 to a gigabit port needs no speed override. The UI displays the measured negotiated rate. Leave an unused Archer out of the config.

## Enroll remote readers manually

On the Flint generate a dedicated key once and display only the public portion.

```sh
umask 077
test -e /etc/meshmon.key || dropbearkey -t ed25519 -f /etc/meshmon.key
dropbearkey -y -f /etc/meshmon.key | grep '^ssh-'
```

Append one restricted public key line to /etc/dropbear/authorized_keys on each remote AP. Preserve existing administration keys. Replace hall with that node's section name and replace the example public key with the full public line. Keep the private key on the Flint.

```text
command="/usr/bin/mesh-agent hall stream",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty ssh-ed25519 REPLACE_WITH_PUBLIC_KEY
```

From the Flint, connect interactively once to each exact host with the dedicated key. Verify the offered host fingerprint against that AP through a separate trusted channel before accepting it into root's known_hosts. Stop the test with Ctrl+C after two records. If prompted for a password, check the key setup.

```sh
dbclient -T -i /etc/meshmon.key root@hall.lan /usr/bin/mesh-agent hall stream
```

Workers require known hosts and use batch mode. After hardware replacement verify the new fingerprint before updating the relevant entry. Do not publish keys or raw captures.

## Run and verify

```sh
/etc/init.d/meshmon enable
/etc/init.d/meshmon restart
ubus call meshmon status
logread -e meshmon
```

Open **LuCI → Status → Mesh topology**. Restart meshmon after editing the config. The page polls every three seconds. Each stream waits five seconds between collections. The first valid survey pair establishes utilization. A dash means unavailable. Station rates are PHY readings, not application throughput. Association counts cover each BSS separately. Details show at most 64 stations per AP.

- **Waiting** means no accepted snapshot is cached.
- **Online** means a recent snapshot has no collector warnings.
- **Partial** means recent telemetry has gaps. Select the AP for warnings.
- **Stale** begins 30 seconds after the last accepted sample. The UI hides old readings. Age uses the controller's monotonic receipt time and excludes transport delay.

Disconnect one test AP and check that other cards continue updating. Restore connectivity and check that utilization waits for another pair of readings. SSH uses 10-second keepalives and a 35-second idle setting. After EOF retries back off from one to 30 seconds. A controller restart clears in-memory ordering and survey baselines.

The local read-only meshmon.status RPC exposes station MACs to authorized users. Keep LuCI access restricted. Atomic files in /var/run/meshmon hold the last sample and up to 30 utilization samples per node in RAM. They omit SSIDs and boot IDs. Stopping the service leaves these private files until reboot or manual removal. To stop monitoring run

```sh
/etc/init.d/meshmon stop
/etc/init.d/meshmon disable
```

To remove access, also remove the dedicated public key line on each AP. No radio, DHCP or bridge settings need restoring.
