# Upgrade to mesh-code 0.7.0

0.7.0 adds central management of the fast-roaming settings, an opt-in active steering mode, per-AP diagnostics and channel surveys. **Shadow mode stays the default after the upgrade.** No Wi-Fi setting changes until you publish a new profile.

| Area | What changes |
| --- | --- |
| AP management | An AP that already matches the profile but has a radio down reports `inactive` with its reason, e.g. `hall inactive wifinet3:radio-down`. It no longer blocks the APs after it, so the Flint verifies and roaming evaluation continues for the rest of the house. |
| Fast roaming | The shared profile can carry 802.11r (with one mobility domain), 802.11k and 802.11v for every managed interface. See [STEERING.md](STEERING.md). |
| Active steering | Optional. The controller becomes the only steering authority and sends voluntary 802.11v requests. Each AP measures its own clients with beacon requests, so usteer is stopped on the APs that take part. See [STEERING.md](STEERING.md#active-steering). |
| Diagnostics | `mesh-diag` on any node reports radio, hostapd, sync, service and resource state. The output is safe to share. See [TOOLS.md](TOOLS.md). |
| Channels | `mesh-radio survey` measures one radio. LuCI then compares channels for that AP automatically. See [RADIO.md](RADIO.md). |
| Packaging | The agent depends on `ucode-mod-uloop`. luci-app-mesh clears the LuCI menu cache and reloads rpcd after install. mesh-controller restarts monitoring after an upgrade, which is read-only. mesh-sync has no hook, because restarting its watchdog during a confirmation window would roll the change back. |

## Order

Upgrade the Flint first, then each AP, then restart monitoring once. Use wired management and wait until `mesh-sync status` shows no rollout in progress. The APKs are unsigned development builds. Check them against SHA256SUMS from your own trusted build.

**Windows PowerShell** in the extracted mesh-0.7.0 folder. Replace the addresses and drop any AP you don't have.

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

Restarting meshsync is safe once no change is pending. It runs the same check as before. Refresh LuCI with Ctrl+F5.

## Verify

On the Flint:

```sh
mesh-sync status
ubus call meshmon roaming | jsonfilter -e '@.mode' -e '@.sources' -e '@.excluded'
```

Expect every AP to be `verified` at the current revision and the mode to be `shadow`. Any AP that reports `inactive` names the interface and reason. Run `mesh-diag` on that AP. Existing keys, targets, revisions and the canary carry over. No re-pairing or republishing is needed.

## Roll back

Reinstall the 0.6.0 APKs in the same order. A 0.6.0 receiver refuses a profile that carries roaming options with `invalid-request`, so the rollout stops visibly instead of half-applying them. Before downgrading an AP, run `mesh-sync roaming unmanaged`, then `mesh-sync preview` and `mesh-sync publish` on the Flint, and run `mesh-sync steering shadow` on every node that uses active mode.
