# Roaming in 0.4.0

**Upgrading an existing mesh to 0.6.0?** Use the [controller-first instructions](DISCOVERY.md#upgrade-existing-nodes) for the new dependencies and startup order.

This release implements the [M4 shadow policy](https://github.com/miercolesv/mesh-system/blob/main/docs/MASTER_IMPLEMENTATION_PLAN.md). Keep usteer running. The Flint compares client measurements, records decisions and watches subsequent associations. The roaming worker has no radio control path. It never requests a scan, sends a transition, disconnects a station or changes Wi-Fi configuration. Existing sync operations remain independent.

## Upgrade from 0.3.1

The controller accepts older snapshots for monitoring. Roaming needs the new agent on every participating AP, including the Flint. Use the existing verified monitoring and sync setup. The mesh-sync package has no functional changes in this release. For first-time installations follow [monitoring](LIVE.md) and [sync](SYNC.md).

Use a trusted copy of the unsigned APKs. Compare SHA256SUMS against your own build. Start in the extracted ZIP folder in PowerShell, replacing the example addresses.

```powershell
$Flint = "192.168.1.1"
$M3000 = "192.168.1.2"
$WR3000H = "192.168.1.3"
scp -O mesh-agent-0.6.0-r1.apk mesh-controller-0.6.0-r1.apk luci-app-mesh-0.6.0-r1.apk "root@${Flint}:/tmp/"
ssh "root@$Flint" "apk add --allow-untrusted /tmp/mesh-agent-0.6.0-r1.apk /tmp/mesh-controller-0.6.0-r1.apk /tmp/luci-app-mesh-0.6.0-r1.apk"
foreach ($AP in @($M3000,$WR3000H)) {
    scp -O mesh-agent-0.6.0-r1.apk "root@${AP}:/tmp/"
    if ($LASTEXITCODE -ne 0) { break }
    ssh "root@$AP" "apk add --allow-untrusted /tmp/mesh-agent-0.6.0-r1.apk"
    if ($LASTEXITCODE -ne 0) { break }
}
```

Check for install errors before restarting monitoring. On the Flint run

```sh
/etc/init.d/meshmon restart
/etc/init.d/rpcd restart
sleep 15
ubus call meshmon roaming
```

Sign back into LuCI, refresh with Ctrl+F5 and open **Status → Mesh topology → Roaming**. No new key, SSID publish or usteer restart is required. If the controller role was enabled after starting monitoring, restart meshmon once so procd starts the worker.

## Interpret the results

- **Current decisions** show authorized stations on the selected, synchronized Wi-Fi interfaces. The serving signal is the median of up to five AP-side RSSI samples. Candidate gain compares two client-side RCPI beacon reports. Neither reading is a distance estimate.
- **Would suggest** means a same-band AP on another node cleared the thresholds. No transition was sent. The client can still roam independently or follow usteer.
- **Need fresh paired reports** means no usable comparison was available, including when the client reports only neighboring BSSIDs. The engine cannot infer a stronger AP from a weak source signal alone. Check `ubus call usteer connected_clients`, `local_info` and `remote_info` on the serving AP. These outputs contain client identifiers. A quiet or unsupported client may never produce a pair.
- **Excluded** covers stale or missing telemetry, older agents, an unverified profile revision, a down or unknown cable path, or maintenance. Confirm the parent and physical uplink on each node. A single active eth0 or eth1 can be inferred for an M3000 with no matching wan. A 100 Mbps link still counts as connected. Losing the link excludes that branch. A node under maintenance can be excluded with `uci set meshmon.hall.roam_disabled=1` then `uci commit meshmon`. Delete that option to include it again.
- **Recent outcomes** hold 64 observations in RAM. A new profile revision or worker restart clears history. BTM responses in the live usteer summary lack dialog tokens. A subsequent association does not establish who caused it or whether DHCP and traffic recovered. A return within 60 seconds is recorded separately.

## Policy and limits

The controller polls cached samples every two seconds. Each new stream sequence counts once. Eligible snapshots are at most 12 seconds old. Sync must have verified the desired revision within 90 seconds. Both radios must be enabled managed interfaces with matching SSID and encryption. Repeated BSSIDs, overlapping associations and stale paths cannot supply recommendations. An agent includes up to 64 usteer station records and 16 reports per station. The controller tracks at most 64 authorized stations per AP, 256 output rows and 512 recent station histories.

Evaluation starts after three weak readings below −70 dBm or three periods of at least 80% busy time with traffic. Load-only advice requires a less busy target. Reports must be at most ten seconds old and at most five seconds apart. A new pair must advance both report timestamps by more than one second. Three consecutive gains of at least 6 dB with a rolling median at least 6 dB are required. Lower busy time breaks ties. Missing byte deltas defer advice. During transfers of at least 5 Mbps a gain below 12 dB is deferred. After moves there is a 30-second cooldown. Observed BTM refusals back off for 60, 120, 240 and then 300 seconds. Silence does not count as refusal.

## Walk test and replay

Keep one test phone on the managed SSID. Walk between two floors and back. Compare the source AP, measured gain and actual association in LuCI. Keep the existing steering settings unchanged for a baseline.

For a short local trace on the Flint, check free RAM first. The file contains private station MACs and BSSIDs. Use only trusted input for replay.

```sh
umask 077
for i in $(seq 1 24); do mesh-roam sample; sleep 5; done > /tmp/mesh-walk.jsonl
mesh-roam replay < /tmp/mesh-walk.jsonl
```

Each line contains controller monotonic seconds, profile revision and normalized node data. Replay uses the same policy as live operation. Imported test traces can optionally add an events array with request or response records keyed by mac, source BSSID and dialog token. Requests specify target and responses specify code. The optional correlator uses five seconds for responses and ten seconds for authorization, including association before response. The live sampler never fabricates these exact events. See [the synthetic tests](../tests/test_roam.py).
