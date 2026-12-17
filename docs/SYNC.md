# Centralized SSID sync · 0.3.1

**Upgrading an existing mesh to 0.7.0?** Use the [upgrade guide](UPGRADE.md). It lists the new dependency and the controller-first order.

For an existing 0.3.0 deployment use the [LuCI upgrade guide](LUCI.md). These instructions cover first-time setup.

One protected personal Wi-Fi profile can cover several existing AP interfaces on the Flint 2 and its wired APs. The controller CLI edits the SSID, security mode and passphrase. LuCI → Status → Mesh topology shows the last sync result, revision and age. Monitoring and its key stay independent.

**Use wired administration and start with a test SSID.** Publishing reloads wireless on changed nodes and can disconnect clients. Confirmation checks the AP management path and hostapd. It cannot prove a phone can authenticate, get DHCP or reach the internet. Check those manually before using this for the main network. An unwanted but functioning password can pass automatic checks.

## 1. Install without enabling changes

Keep your existing meshmon configuration. This upgrade works with existing 0.2.x monitoring agents. A fresh deployment needs [monitoring](LIVE.md) first. Leave the attic out until it is ready.

Extract the development ZIP. Use trusted builds and verify SHA256SUMS. Replace the three addresses here in PowerShell.

```powershell
$Flint = "192.168.1.1"
$Hall = "192.168.1.2"
$Floor1 = "192.168.1.3"
scp -O mesh-sync-0.7.0-r1.apk mesh-controller-0.7.0-r1.apk luci-app-mesh-0.7.0-r1.apk "root@${Flint}:/tmp/"
scp -O mesh-sync-0.7.0-r1.apk "root@${Hall}:/tmp/"
scp -O mesh-sync-0.7.0-r1.apk "root@${Floor1}:/tmp/"
```

On the Flint run

```sh
apk add --allow-untrusted /tmp/mesh-sync-0.7.0-r1.apk /tmp/mesh-controller-0.7.0-r1.apk /tmp/luci-app-mesh-0.7.0-r1.apk &&
/etc/init.d/meshmon restart &&
/etc/init.d/rpcd restart
mesh-sync list
```

On each Cudy run

```sh
apk add --allow-untrusted /tmp/mesh-sync-0.7.0-r1.apk
mesh-sync list
```

List reports section names, SSIDs, radios and encryption without keys. Take a private backup of each router's wireless config. Use stable named, enabled AP sections with psk2, psk2+ccmp, sae-mixed or sae and an 8–63 printable ASCII passphrase. Anonymous sections, enterprise, open and multi-key configurations are outside this version. The SSID must be 1–32 bytes. Keep existing PMF, roaming and authentication options compatible. Avoid concurrent LuCI changes and other Wi-Fi configuration writers during rollout. Channel, width, transmit power, network bindings, VLANs, bridges, DHCP and usteer are outside the sync profile.

## 2. Select the exact targets

On each device run the block below once. Set ID to flint on the controller, hall on the M3000, or floor1 on the first WR3000H. Replace the two example section names with that device's chosen sections from the list. For one test interface include only one name. Do not select guest or IoT interfaces unless they are the intended profile.

```sh
ID=flint
TARGETS="default_radio0 default_radio1"
touch /etc/config/meshsync
uci set meshsync.local=sync
uci set meshsync.local.id="$ID"
uci -q delete meshsync.local.target
for section in $TARGETS; do
    uci add_list meshsync.local.target="$section"
done
if [ "$ID" = flint ]; then
    uci set meshsync.local.controller=1
    uci set meshsync.local.canary=floor1
fi
uci commit meshsync
/etc/init.d/meshsync enable
/etc/init.d/meshsync restart
```

The stable floor1 link makes it the first AP to test. No revisions are active yet. The local watchdog runs every three seconds. Keep this service enabled on every participating node.

## 3. Provision a separate restricted key

On the Flint generate the key once. The existing monitoring key cannot apply changes.

```sh
umask 077
mkdir -p /etc/mesh-sync
chmod 700 /etc/mesh-sync
test -e /etc/mesh-sync/key || dropbearkey -t ed25519 -f /etc/mesh-sync/key
dropbearkey -y -f /etc/mesh-sync/key | awk '/^ssh-ed25519 / { print $1, $2 }'
```

On each Cudy replace the quoted public key placeholder with the two fields printed on the Flint. Use only the public key. Preserve existing administration and monitoring entries.

```sh
PUB='ssh-ed25519 REPLACE_WITH_PUBLIC_DATA'
AUTH=/etc/dropbear/authorized_keys
umask 077
touch "$AUTH"
chmod 600 "$AUTH"
grep -qF "$PUB" "$AUTH" || printf '\ncommand="/usr/bin/mesh-sync receive",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty %s\n' "$PUB" >> "$AUTH"
```

The receiver checks its own node ID and only manages local target sections. Use the same verified root known_hosts entries as monitoring. Never bypass fingerprint checking. Protect /etc/mesh-sync and backups as credentials. The directory holds the key on the controller, profile history, agent state and the wireless backup during a pending change. No password is returned in sync replies or dashboard data.

## 4. Preview on the Flint

Replace default_radio0 with a selected Flint section holding the baseline you want to go back to. Initialization runs once and copies that profile into a private draft. Existing AP-specific differences are protected during unconfirmed transactions. A later fleet rollback restores the previous **shared** profile.

```sh
uci set meshmon.floor1.sync=1
uci set meshmon.hall.sync=1
uci commit meshmon
mesh-sync init default_radio0
mesh-sync preview
```

Check the proposed SSID and the target and changed section names. Expect floor1, hall and flint to report ready for first enrollment. Resolve offline nodes first. No wireless settings change during preview. To change the draft run `mesh-sync edit` on the Flint, then preview again. Blank answers keep existing values and the passphrase prompt hides input.

## 5. Publish and verify

```sh
mesh-sync publish
mesh-sync status
```

Publish stores the new desired revision before the first transfer. It tries floor1 first, then other enrolled APs, then the local Flint. A fresh SSH command confirms each changed remote AP after netifd reports its mapped interfaces up and hostapd reports enabled BSSs with the requested SSID. The local Flint uses the same receiver locally. After a successful deployment check client association and DHCP on each band. Refresh LuCI with Ctrl+F5 to see sync state.

An AP whose settings already match but whose target is not serving reports `inactive` with the section and reason, e.g. `hall inactive wifinet3:radio-down`. Nothing is written to it, so it does not stop the pass. The first AP still has to verify before the others. See [diagnosing an inactive AP](INSTALL.md#if-an-ap-reports-inactive).

The controller reconciles about 30 seconds after each pass. It sends only the latest desired revision to returning APs. An offline first AP blocks a new revision until it verifies. Other offline peers catch up later. Failure during verification stops further changes in that pass. Already confirmed nodes retain their revision. A repeated matching revision causes no reload. A local change at the same revision reports local-drift. Review it and publish a fresh revision to overwrite it intentionally.

For subsequent changes run on the Flint

```sh
mesh-sync edit
mesh-sync preview
```

Review the result before running `mesh-sync publish`. A busy response means another pass owns the controller lock. Retry after that pass finishes. The status dashboard shows the last recorded result even during a pass.

## Fast-roaming options

From 0.7.0 the profile can also carry 802.11r/k/v for every managed interface: `mesh-sync roaming on`, then preview and publish. See [STEERING.md](STEERING.md).

## Rollback and recovery

- A changed AP saves a private snapshot before installing the staged file. If confirmation misses the 90-second deadline, its local watchdog restores the prior settings on the next tick. Boot with a pending transaction also triggers recovery. A failed revision is blocked on that AP. Keep sufficient writable overlay space.
- To restore the previous shared profile across the fleet run **mesh-sync rollback** on the Flint. This creates a higher revision with the previous values and replaces the draft. The same first-AP and retry rules apply. If the first AP is unavailable, restore connectivity before expecting the fleet to advance.
- To cancel a pending local change use `mesh-sync abort` on that device. For emergency maintenance stop the controller service first, then stop the affected receiver service with `/etc/init.d/meshsync stop`. Check the wireless configuration and service logs before resuming.
- To remove an AP from future passes, delete its sync flag on the Flint, for example `uci delete meshmon.hall.sync && uci commit meshmon`. Change the canary first if necessary. Remove the restricted sync key on the retired AP. Replacing the controller's epoch requires manual re-enrollment. Do not delete state during a pending change.
- After the attic WR3000H arrives, verify its SSH host key, add monitoring, select its local targets and start its watchdog before enabling its sync flag. Enabling sync on an existing controller with a published profile opts that AP into the next automatic pass.
