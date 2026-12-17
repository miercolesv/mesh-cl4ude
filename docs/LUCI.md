# Mesh Wi-Fi management

**Upgrading an existing mesh to 0.7.0?** Use the [upgrade guide](UPGRADE.md). It lists the new dependency and the controller-first order.

## Enable the management page on an initialized 0.3.0 controller

For the complete 0.4.0 roaming upgrade also follow [the roaming instructions](ROAMING.md).

Use a wired administrative connection to the Flint 2. Wait for any pending rollout to finish and check `mesh-sync status`. Keep your current keys, node configuration and desired revision. The existing remote 0.3.0-r2 receivers and monitoring agents remain compatible. For a first installation follow [monitoring](LIVE.md) and [profile setup](SYNC.md).

The APKs are unsigned development builds. Verify them against your trusted build or SHA256SUMS before allowing local installation. From PowerShell in the extracted directory, replace the example address.

```powershell
$Flint = "192.168.1.1"
scp -O mesh-sync-0.7.0-r1.apk luci-app-mesh-0.7.0-r1.apk "root@${Flint}:/tmp/"
ssh "root@$Flint"
```

On the Flint run

```sh
apk add --allow-untrusted /tmp/mesh-sync-0.7.0-r1.apk /tmp/luci-app-mesh-0.7.0-r1.apk &&
/etc/init.d/meshsync restart &&
/etc/init.d/rpcd restart
```

Sign back into LuCI and refresh with Ctrl+F5. If the new menu does not appear, clear LuCI's generated menu cache with `rm -f /tmp/luci-indexcache*` and sign in again. Check `ubus call meshsync summary` for the current desired revision. Restarting the service resumes reconciliation of the existing profile. There is no need to reinitialize or republish it.

## Monitor

**Status → Mesh topology** shows the configured wired path, link rate, last sync result and age for each node. Select an AP for its radios, recent airtime samples, Ethernet links and associated stations. **Clients** combines reporting APs and sorts by weakest RSSI first. Rates are AP-relative PHY rates. A station can appear more than once during a roam. The existing limit is 64 displayed associations per AP.

Both pages use the installed LuCI theme's controls, tables, tabs and dialogs. No theme stylesheet is installed or overridden.

## Manage one shared profile

Open **Network → Mesh Wi-Fi** over a trusted HTTPS connection. Use a wired management path while changing Wi-Fi. Only the locally selected sections on each AP are managed. Hidden recovery networks remain independent when excluded from that list. A wireless reload can briefly interrupt other interfaces on the same radio.

1. Edit the SSID or encryption. Leave both password fields blank to retain the current published passphrase. Enter a replacement twice to rotate it. The controller never sends the saved password to the browser. Choose **Fast roaming** to switch 802.11r/k/v on or off for every managed AP, or leave it to each AP. See [STEERING.md](STEERING.md).
2. Select **Preview**. Check the first AP, the interface names, the list of changes and offline peers. Canceling leaves the active configuration alone. Re-enter a new password if you preview again.
3. Select **Apply** in the dialog within five minutes. The controller rechecks the proposal, then tries the first AP before the others. If the revision, target set or check results change, run Preview again. An offline non-canary can catch up later.
4. Check **Synchronization** and test real client association, DHCP and connectivity. Verification checks the management path and hostapd. A functional but unwanted password still passes these checks.

**Rollback** confirms restoration of the previous shared profile as a higher revision. The existing per-AP 90-second watchdog remains independent. **Revision history** retains the last 20 desired revisions, including CLI updates, from the first 0.3.1 change onward. The current pre-upgrade revision becomes the baseline. Older credentials are unavailable for arbitrary restore. The history describes controller intent. Individual AP results show whether deployment has completed.

## Enroll a paired AP

The controller can register an additional wired AP without manually editing meshmon. The AP must first have an agent, an enabled receiver with a unique ID and selected targets, and both restricted public keys. Verify its SSH fingerprint on the Flint using the exact host you will enter. See [restricted monitor key](LIVE.md#enroll-remote-readers-manually) and [restricted sync key](SYNC.md#3-provision-a-separate-restricted-key). Use the same ID in the monitoring command, receiver config and LuCI. Do not copy private keys to an AP.

1. Under **Enroll an access point**, select a monitored AP or choose **New paired AP**. Enter the matching ID, verified host, display name, parent and optional physical uplink. Existing monitored APs retain their wiring details.
2. Click **Check AP**. The controller sends a dummy preview through the pinned sync connection. It checks the remote identity and local targets without sharing the household passphrase.
3. Verify the target names, then select **Enroll AP**. The Flint rechecks the targets, registers the node, reloads monitoring and reconciles the latest published revision. Verify both telemetry and sync status. The probe checks the sync receiver. A separate monitoring-key issue can still leave telemetry waiting.

No network scanning, router passwords, host-key bypass or remote software installation is involved. Once enrolled, reconnect synchronization runs independently of the browser.

## Permissions and troubleshooting

The meshmon status ACL remains read-only. The separate luci-app-mesh-admin ACL grants summary access under read and job submission and results under write. Restrict changes to trusted administrators. Commands run in the controller service so long radio restarts do not block rpcd. Only one web job can be queued at a time. A busy response means another task is running. A browser timeout does not cancel a running deployment. Check status before retrying.

If the worker is unavailable, check `/etc/init.d/meshsync status` and the installed mesh-sync version. The worker rejects unstarted jobs older than two minutes. Review files are private in RAM and expire for use after five minutes. The CLI and web UI share the same controller lock and revision history. A successful web publish replaces the CLI draft.
