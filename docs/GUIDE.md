# mesh-code 0.7.0: install and use guide

17 December 2026 · OpenWrt 25.12.6

## Before you start

mesh-code makes the Flint 2 the controller for every wired OpenWrt AP in the house. It keeps one Wi-Fi profile on all of them, shows the whole network in LuCI, and coordinates roaming. Nothing changes on your Wi-Fi until you publish a profile or turn on active steering.

| Node | Packages | Role |
| --- | --- | --- |
| Flint 2 (router) | mesh-agent, mesh-sync, mesh-controller, luci-app-mesh | Controller and AP |
| Each Cudy AP (M3000, WR3000H) | mesh-agent, mesh-sync | Managed AP |

You need:

- OpenWrt 25.12.6 on every node, with root SSH and working package feeds.
- Each Cudy already set up as a bridged (dumb) AP with its own fixed LAN IPv4 address, cabled to the Flint and on the same subnet. The packages do not convert a router into a dumb AP.
- The Flint as the only router and DHCP server.
- A wired computer for administration, so a Wi-Fi reload cannot cut you off.
- The mesh-0.7.0.zip bundle: four APKs, SHA256SUMS, INSTALL.md, UPGRADE.md and three helper scripts.

Save a private backup of each router first (System → Backup / Flash firmware). Backups and /etc/mesh-sync can hold Wi-Fi keys, so never post them.

The commands below use example addresses: Flint `192.0.2.1`, hall `192.0.2.2`, floor1 `192.0.2.3`, attic `192.0.2.4`. Replace them with yours.

## Upgrade an existing house

Use this when the Flint already has a published profile, for example revision 1. Keep your IDs, keys, targets and canary. Don’t reinitialize or republish. Wait until `mesh-sync status` shows no rollout in progress.

1. Open PowerShell in the extracted mesh-0.7.0 folder.
2. Paste the block below, with your addresses. It checks each APK against SHA256SUMS and copies the files. It installs the new dependency, then installs the packages. It upgrades the Flint first, because older controllers reject newer agent streams.

```powershell
$Flint = '192.0.2.1'
$APs = @('192.0.2.2', '192.0.2.3', '192.0.2.4')
foreach ($Node in @($Flint) + $APs) {
    $Packages = @('mesh-agent', 'mesh-sync')
    if ($Node -eq $Flint) { $Packages += @('mesh-controller', 'luci-app-mesh') }
    $Files = @($Packages | ForEach-Object { "$_-0.7.0-r1.apk" })
    foreach ($File in $Files) {
        $Hash = (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLower()
        if ((Get-Content ./SHA256SUMS) -notcontains "$Hash  $File") { throw "Check $File" }
    }
    scp -O @Files "root@${Node}:/tmp/"
    if ($LASTEXITCODE) { throw "Copy failed on $Node" }
    $Remote = ($Files | ForEach-Object { "/tmp/$_" }) -join ' '
    ssh "root@$Node" "apk update && apk add ucode-mod-uloop && apk add --allow-untrusted $Remote && /etc/init.d/meshsync restart"
    if ($LASTEXITCODE) { throw "Check $Node before continuing" }
}
ssh "root@$Flint" '/etc/init.d/meshmon restart && mesh-sync status'
```

3. Refresh LuCI with Ctrl+F5.
4. On the Flint, check the result:

```sh
mesh-sync status
ubus call meshmon roaming | jsonfilter -e '@.mode' -e '@.excluded'
```

Expect each AP to be `verified` at the current revision and the mode to be `shadow`. An AP that shows `inactive` names its interface and reason, for example `hall inactive wifinet3:radio-down`. The others carry on. To fix it, see Troubleshooting below.

The APKs are unsigned development builds, so `--allow-untrusted` is needed. Use it only with files you built or checked against SHA256SUMS.

## Install in a new house

A new controller needs one AP set up by hand (the canary, the first AP to receive each change) and one published profile. After that, the remaining APs join through LuCI (next section). The example uses floor1 as the first AP.

**1. Install the packages.** Run the upgrade block above without the final `meshsync restart` steps, or copy the APKs by hand and run `apk add --allow-untrusted /tmp/*.apk` on each node after `apk update && apk add ucode-mod-socket ucode-mod-digest ucode-mod-uloop`.

**2. Pick the Wi-Fi sections on the first AP.** On floor1 run `mesh-sync list`. Choose the two main AP sections, one per band, that are enabled, not hidden and protected with WPA2 or WPA3. Leave out guest and hidden recovery networks. Then, replacing the two names:

```sh
ID=floor1; BAND_A=wifinet2; BAND_B=wifinet3
touch /etc/config/meshsync
uci set meshsync.local=sync
uci set meshsync.local.id="$ID"
uci add_list meshsync.local.target="$BAND_A"
uci add_list meshsync.local.target="$BAND_B"
uci commit meshsync
/etc/init.d/meshsync enable && /etc/init.d/meshsync restart
```

**3. Set up the controller.** On the Flint, replacing the address and the AP’s uplink port:

```sh
FIRST_IP=192.0.2.3; FIRST_PORT=wan
umask 077; touch /etc/config/meshmon /etc/config/meshsync
uci set meshmon.flint=node; uci set meshmon.flint.host=local
uci set meshmon.floor1=node; uci set meshmon.floor1.host="$FIRST_IP"
uci set meshmon.floor1.parent=flint; uci set meshmon.floor1.port="$FIRST_PORT"
uci set meshmon.floor1.sync=1; uci commit meshmon
uci set meshsync.local=sync; uci set meshsync.local.id=flint
uci set meshsync.local.controller=1; uci set meshsync.local.canary=floor1
uci add_list meshsync.local.target=default_radio0
uci add_list meshsync.local.target=default_radio1
uci commit meshsync
mkdir -p /etc/mesh-sync; chmod 700 /etc/mesh-sync
dropbearkey -t ed25519 -f /etc/meshmon.key >/dev/null
dropbearkey -t ed25519 -f /etc/mesh-sync/key >/dev/null
for f in /etc/meshmon.key /etc/mesh-sync/key; do dropbearkey -y -f $f | awk '/^ssh-ed25519 / {print $1, $2}'; done
```

**4. Trust the two keys on floor1.** Paste the two public lines printed by the Flint, monitoring key first. Never copy a private key.

```sh
MON='ssh-ed25519 PASTE_FIRST_LINE'; SYNC='ssh-ed25519 PASTE_SECOND_LINE'
AUTH=/etc/dropbear/authorized_keys; umask 077; touch $AUTH
printf 'command="/usr/bin/mesh-agent floor1 stream",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty %s\n' "$MON" >> $AUTH
printf 'command="/usr/bin/mesh-sync receive",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty %s\n' "$SYNC" >> $AUTH
dropbearkey -y -f /etc/dropbear/dropbear_ed25519_host_key | grep Fingerprint
```

**5. Pin floor1’s host key.** On the Flint, connect once and accept the fingerprint only if it matches the one floor1 printed. Stop with Ctrl+C after two lines of output.

```sh
dbclient -T -i /etc/meshmon.key root@192.0.2.3 /usr/bin/mesh-agent floor1 stream
```

**6. Start and publish.** On the Flint:

```sh
/etc/init.d/meshmon enable && /etc/init.d/meshmon restart
/etc/init.d/meshsync enable && /etc/init.d/meshsync restart
mesh-sync init default_radio0
mesh-sync preview
```

Check that floor1 and flint report `ready` and that the interface names are right. Then run `mesh-sync publish` and `mesh-sync status`. Once both show `verified`, add hall and attic as described in the next section.

## Add an AP

This adds a Cudy AP such as the attic WR3000H to a house that already has a published profile. It needs no key copying.

1. Install mesh-agent and mesh-sync on the new AP, as in the upgrade block above.
2. On the new AP run `mesh-sync list` and pick its two main sections. Then run the step 2 block from “Install in a new house” with `ID=attic` and those names.
3. On the Flint open **LuCI → Network → Mesh Wi-Fi** over HTTPS and select **Start discovery**. The window stays open for three minutes.
4. On the new AP run `mesh-sync pair` and leave the terminal open. It prints a one-time code. Keep it private.
5. In LuCI, select the offer with the matching ID and address. Set the display name and the wired parent: **flint** for a direct cable, **floor1** if it is cabled through the first WR3000H. Enter the AP’s uplink port (usually `wan`) if you know it.
6. Paste the code and select **Pair and check AP**. The Flint checks the AP with a dummy profile. Your Wi-Fi password is not sent at this stage.
7. Check the interface list in the dialog. Cancel if a guest or recovery network appears. Otherwise select **Enroll AP**. The AP receives the current profile, which may briefly reload its Wi-Fi.
8. After 30–60 seconds, run `mesh-sync status` on the Flint. Expect all APs `verified`.

If no offer appears, check that the receiver is running (`/etc/init.d/meshsync status`) on the AP. Both devices must be on the same subnet, and UDP 45791 broadcasts must reach the Flint.

## Everyday use in LuCI

There are two pages, both on the Flint.

| Page | Tab | What it shows |
| --- | --- | --- |
| Status → Mesh topology | Topology | Each AP with its configured path, uplink port and negotiated speed, status, sync result and alerts. Select an AP to see its radios, airtime, Ethernet links and clients. **Learned wired paths** shows what the bridges observed, next to your saved wiring. |
|  | Clients | Every associated device, weakest signal first. Rates are PHY rates, not throughput. |
|  | Roaming | The mode (shadow or active), the decision for each client, transition requests sent and moves observed. |
|  | Radio advice | Channels and airtime per AP, APs on the same channel, and channel rankings from surveys. |
| Network → Mesh Wi-Fi | — | Shared profile, sync result per AP, revision history, discovery and enrollment. |

How to read the alerts:

- **Below 1000 Mbps** — the uplink negotiated a lower speed. Check the cable. To expect 2.5 Gb/s on a node, run `uci set meshmon.floor1.min_mbps=2500 && uci commit meshmon`.
- **Check uplink port** — the saved port doesn’t exist on that AP. Set the right one with `uci set meshmon.attic.port=wan`, then `uci commit meshmon` and `/etc/init.d/meshmon restart`.
- **Weak signal** — a client at or below −75 dBm.
- **Sync: inactive · wifinet3: radio down** — that interface isn’t serving. See Troubleshooting.
- **Stale** — no telemetry for 30 seconds. Check the AP is up and reachable.

From the command line on the Flint: `mesh-sync status`, `ubus call meshmon status` and `ubus call meshmon roaming`.

## Change the Wi-Fi name, password or fast roaming

Every change goes to the first AP, then to the others, then to the Flint. Each AP keeps a private copy of its old settings. If the controller can’t confirm the change within 90 seconds, the AP restores the old settings by itself. APs that are offline catch up when they return.

**In LuCI** (Network → Mesh Wi-Fi), over a wired connection:

1. Edit the SSID or encryption. To change the password, type it twice. To keep it, leave both fields blank.
2. Under **Fast roaming (802.11r/k/v)** choose **Keep**, **On for all managed APs**, **Off for all managed APs** or **Leave to each AP**. Leave the mobility domain blank to derive one from the SSID.
3. Select **Preview** and check the first AP, the interface names and the changes. The dialog says when the password or roaming settings will change.
4. Select **Apply** within five minutes.
5. Test a real phone on each band: it should connect, get an address and browse. Verification checks hostapd and the management path, not a client.

**On the command line** (Flint):

```sh
mesh-sync edit            # SSID, security, password (hidden input)
mesh-sync roaming on      # or: off | unmanaged | set key=value
mesh-sync roaming         # show the managed roaming options
mesh-sync preview
mesh-sync publish
mesh-sync status
```

`roaming on` sets 802.11r with one shared mobility domain, FT key generation on the AP, 802.11k neighbour and beacon reports, and 802.11v BSS transition, on every managed interface. Changing 802.11r restarts hostapd once, so clients reconnect.

**Undo the last change:** select **Rollback** in LuCI or run `mesh-sync rollback`. This restores the previous SSID and security as a new revision and keeps the current roaming settings.

## Active steering

In active mode the controller is the only steering authority. Each AP asks its weak clients (below −65 dBm) for 802.11k beacon reports. When a client would clearly do better on another AP, the controller has the current AP send one voluntary 802.11v transition request, never a forced disconnect. The policy requires:

- three weak readings,
- three paired reports showing at least 6 dB gain,
- a same-band target on another AP,
- no transfer of 5 Mbit/s or more unless the gain is at least 12 dB.

After any move there is a 30-second cooldown. After a refusal the controller waits 60 to 300 seconds before asking that client again. The default is shadow mode: decisions are recorded, nothing is sent, and usteer stays in charge.

**Before enabling:** all nodes on 0.7.0, fast roaming published and verified, and a usteer baseline recorded (see the walk test below). Start with one pair of APs.

**Enable**, on the Flint and on every AP that takes part:

```sh
mesh-sync steering active
```

The command refuses if 802.11k/v are off on a target or DAWN is running. It records whether usteer was enabled, then stops and disables usteer on that node. Then on the Flint:

```sh
/etc/init.d/meshmon restart
ubus call meshmon roaming | jsonfilter -e '@.mode'    # expect: active
```

**Watch it** under Status → Mesh topology → Roaming. **Transition requests** shows each request and its result. `submitted` means the AP sent the request; a refusal reason such as `source-station-cooldown` means it did not. **Recent outcomes** shows whether the client actually moved, and flags a return within 60 seconds.

**Go back to shadow mode**, on every node:

```sh
mesh-sync steering shadow
```

This re-enables usteer if it was enabled before. Restart meshmon on the Flint afterwards. Fast-roaming settings stay as published.

**Walk test.** Measure each mode the same way, using the helper scripts from the bundle:

1. On a wired PC run `python3 roam_probe.py echo <PC address>`.
2. On a laptop or phone with Python, run `python3 roam_probe.py walk <PC address> --seconds 120 --out walk.local.json`. Stand still for the first 10 seconds, then walk between floors and note when you change AP.
3. Turn each move into a report: `python3 roam_probe.py report walk.local.json --window 30 36 --window 71 77 > walk1.json`. Use one window around each move.
4. On the Flint, during the walk, capture decisions: `for i in $(seq 1 24); do mesh-roam sample; sleep 5; done > /tmp/walk.jsonl`, then `mesh-roam replay < /tmp/walk.jsonl > /tmp/walk1-roam.jsonl`.
5. Compare: `python3 walk_report.py usteer=walk1.json usteer=walk1-roam.jsonl active=walk2.json active=walk2-roam.jsonl`.

Captures contain device addresses. Run them through `python3 sanitize.py` before sharing.

## Channel surveys

A survey measures every channel for one radio. LuCI then ranks the alternatives. Nothing changes your channels automatically.

On the AP, off-peak, one radio at a time:

```sh
mesh-radio list                      # AP interfaces with frequency and width
mesh-radio survey phy1-ap0 --yes     # scan once (a few seconds off-channel)
```

The survey streams to the Flint for 15 minutes. Open **Status → Mesh topology → Radio advice**. Under **Measured surveys** each survey ends with **Hold** or **Review candidate … MHz**, followed by its table.

| Column | Meaning |
| --- | --- |
| Busy | Airtime used on the busiest 20 MHz part of that block during the scan |
| Weighted overlap | How much neighbouring radios cover the block; stronger signals count more |
| Cost | 0.5 × busy + 0.4 × overlap, plus 0.10 for changing. Lower is better |

Advice changes only when the best block is at least 0.10 better and nothing else ties with it. DFS channels are listed but not suggested. To act on a candidate, change the channel for that radio in Network → Wireless on that AP. Let it settle, then survey the other APs again before changing them. Supported widths: 20 MHz on 2.4 GHz, and 20 to 160 MHz on 5 GHz.

## Troubleshooting

Start with `mesh-diag` on the node in question. It changes nothing and leaves out SSIDs, passwords and MAC addresses, so you can share its output. `mesh-diag --cpu 60` also measures CPU use over 60 seconds. `--json` gives machine-readable output.

It shows packages, running services, each radio’s state, and each sync target as `serving` or `PROBLEM <reason>`. A **Check** list at the end explains what to do.

| Reason | What to do |
| --- | --- |
| radio-down | The radio is not up: switched off with `wifi down`, failed to start, or missing a driver. Run `logread -e netifd -e hostapd`, then `wifi up`. |
| radio-disabled | Enable the radio in Network → Wireless. |
| radio-pending | netifd is still starting it. Wait a minute and repeat. |
| hostapd-dfs | A radar check is running on a DFS channel. This can take 60 seconds or more. |
| ssid-mismatch | hostapd serves another SSID than the profile. Check for a local edit. Publish again to overwrite it. |
| not-configured | The section is disabled, renamed or not attached to a radio. Check Network → Wireless and `uci get meshsync.local.target`. |

Other common cases:

- **`local-drift`** — someone changed a managed setting on the AP. Review it, then publish a new revision to overwrite it.
- **`busy`** — another pass holds the controller. Wait a few seconds and repeat.
- **AP shows `offline`** — SSH from the Flint failed. Check the AP’s address and that `/etc/init.d/meshsync status` shows it running. The AP catches up automatically once it is back.
- **AP shows `stale` or `waiting` in Topology** — the monitoring stream is down. Run `logread -e meshmon` on the Flint.
- **A change was rolled back** — the AP restored its old settings because confirmation timed out. Run `mesh-sync status`, check the AP’s Wi-Fi, then publish again or roll back.
- **Emergency stop** — on the Flint run `/etc/init.d/meshsync stop`. Wi-Fi keeps its last confirmed settings.

## Roll back or uninstall

Uninstalling leaves your Wi-Fi as it was last applied. Only the management and monitoring stop.

**Back to 0.6.0.** First run `mesh-sync roaming unmanaged`, `mesh-sync preview` and `mesh-sync publish` on the Flint. Run `mesh-sync steering shadow` on every node that used active mode. Then install the 0.6.0 APKs in the same order as an upgrade: Flint first. A 0.6.0 AP refuses a profile that carries roaming options, so the rollout stops visibly instead of half-applying them.

**Remove completely.** On every node, in this order:

```sh
mesh-sync steering shadow 2>/dev/null           # restores usteer if needed
/etc/init.d/meshmon stop 2>/dev/null; /etc/init.d/meshmon disable 2>/dev/null
/etc/init.d/meshsync stop; /etc/init.d/meshsync disable
apk del luci-app-mesh mesh-controller mesh-sync mesh-agent
```

On each AP, remove the two restricted keys, and keep your own administration keys:

```sh
grep -v -e '/usr/bin/mesh-agent ' -e '/usr/bin/mesh-sync receive' /etc/dropbear/authorized_keys > /tmp/ak \
  && cat /tmp/ak > /etc/dropbear/authorized_keys && rm /tmp/ak
```

Optionally delete the leftover state: `/etc/config/meshsync`, `/etc/mesh-sync`, plus `/etc/config/meshmon` and `/etc/meshmon.key` on the Flint. These may contain the Wi-Fi password, so delete them instead of keeping copies. On the Flint, run `/etc/init.d/rpcd restart` and refresh LuCI.

Further reading in the repository’s docs folder: INSTALL.md, UPGRADE.md, STEERING.md, RADIO.md and TOOLS.md.
