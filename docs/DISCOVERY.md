# 0.6.0 · Wired discovery and pairing

Use this on an existing, initialized mesh with a published profile. The controller and APs stay in their current roles. Keep usteer running. Pairing is independent of the roaming trial.

**No mesh packages on the new AP?** Follow the [installation guide](INSTALL.md) for a new AP or a completely new controller. The commands below upgrade existing nodes only.

## Upgrade existing nodes

Use a wired management connection. Wait for any rollout to finish. Back up the existing configuration and keep the previous packages. The four development APKs are unsigned. Check them against a trusted build before using `--allow-untrusted`. The new mesh-sync uses the OpenWrt packages ucode-mod-socket and ucode-mod-digest. The commands below install those from your configured feeds first.

Run in PowerShell in the extracted ZIP folder after replacing the three addresses. Upgrade the controller first. Version 0.6 reads all previous streams. Older controllers reject the new bridge records.

```powershell
$Flint = '192.0.2.1'
$Hall = '192.0.2.2'
$Floor1 = '192.0.2.3'
foreach ($Node in @($Flint,$Hall,$Floor1)) {
    $Packages = @('mesh-agent','mesh-sync')
    if ($Node -eq $Flint) { $Packages += @('mesh-controller','luci-app-mesh') }
    $Files = @($Packages | ForEach-Object { "$_-0.7.0-r1.apk" })
    $Remote = ($Files | ForEach-Object { "/tmp/$_" }) -join ' '
    scp -O @Files "root@${Node}:/tmp/"
    if ($LASTEXITCODE) { throw "Copy failed on $Node" }
    $Cmd = "apk update && apk add ucode-mod-socket ucode-mod-digest ucode-mod-uloop && apk add --allow-untrusted $Remote && /etc/init.d/meshsync restart"
    if ($Node -eq $Flint) { $Cmd += ' && /etc/init.d/meshmon restart && /etc/init.d/rpcd restart' }
    ssh "root@$Node" $Cmd
    if ($LASTEXITCODE) { throw "Check $Node before continuing" }
}
ssh "root@$Flint" '/etc/init.d/meshmon restart && mesh-sync status'
```

The last restart opens new streams with the upgraded remote agents. Refresh LuCI after two samples. Leave the existing keys, sync revision and targets alone. The topology and pairing code never changes wireless settings. Restarting mesh-sync resumes normal reconciliation of any pending published profile.

## Add the attic WR3000H

1. Set up the new device as a bridged AP with a stable LAN IPv4 address. Keep the existing Archer outside the group. Install the two AP packages as above. Run `mesh-sync list` and select only the named, enabled main Wi-Fi interfaces. Use the [target setup](SYNC.md#2-select-the-exact-targets) with ID `attic` and start the receiver. Check actual section names on the new AP. Exclude every hidden recovery SSID.
2. On the Flint open **Network → Mesh Wi-Fi** over trusted HTTPS. The page passively lists IPv4 peers reported by usteer. Peers using DNS aliases may appear as IP addresses. These hints never grant access. Click **Start discovery**.
3. On the AP run `mesh-sync pair` in a trusted terminal. Leave it open. It prints a temporary code and advertises the AP for up to three minutes on the management LAN. Press Ctrl+C to stop before approval. The AP and the Flint must share an IPv4 subnet and broadcast domain.
4. Select the matching ID and address in LuCI. Set the label and actual wired parent. Use floor1 for the cascade or flint for a direct cable. Leave the port blank if uncertain. Paste the code and click **Pair and check AP**. This grants restricted monitoring and sync access. A dummy preview checks the receiver before the household password is sent.
5. Check every target in the review dialog. **Enroll AP** adds the AP to the controller and reconciles the published profile. Changed settings may reload Wi-Fi. Cancel leaves the restricted trust in place without enrolling the AP. To resume, use **New paired AP** and **Check AP** with its verified ID and address.
6. Confirm the AP reports telemetry and verifies the intended revision. Check client association and DHCP. Check the learned ports after normal traffic has passed.

## What the map means

**Status → Mesh topology** keeps the configured path separate from **Learned wired paths**. The latter uses recent entries from Linux bridge forwarding tables. Both the root and AP must have learned each other's management MACs. An intermediate AP must see the root and child on different live ports. Only a consistent nearest upstream managed AP is displayed. The comparison flags different saved parents or ports and never rewrites UCI.

| Evidence | Meaning |
| --- | --- |
| Inferred | The observations support this upstream path. There may be an invisible switch. |
| Ambiguous | More than one path is plausible, a peer is missing, or observations disagree. |
| Unknown or no table | Missing fresh evidence. Check for older agents, an inactive link, bridge offload or a missing brforward file. |

A shared port alone cannot prove a cascade. The learned path may lag a cable move until the bridge learns the new location. Check both Ethernet rates separately. If the M3000 negotiates 100 Mbps, the existing low-rate alert still applies.

## Trust and recovery

- The AP sends a bounded advertisement to UDP 45791 on its LAN device. The Flint listens only during the requested window. Both endpoints require local IPv4 addressing. No firewall rules are added. Keep this traffic inside the trusted management LAN.
- Each attempt uses a new random code and session. HMAC-SHA256 covers the offer, the controller challenge with both restricted public keys, and the AP acknowledgement. The code stays out of UDP, URLs, history and telemetry. LuCI sends it to the privileged worker through its private temporary job queue. A successful exchange consumes the window. An offer disappears after 12 seconds without an update.
- The AP requires its default Dropbear Ed25519 host key. The controller needs the existing distinct Ed25519 monitoring and sync keys. The agent appends only forced commands to /etc/dropbear/authorized_keys. The controller pins the AP public key in /root/.ssh/known_hosts and keeps strict checking enabled. Conflicting pins or conflicting mesh keys require manual review. Preserve unrelated administrator entries.
- If the exchange is interrupted, check both ends. An acknowledgement can be lost after the AP has already installed the restricted keys. Repeat pairing with a fresh code and the same keys. For a manually pinned alias or a different SSH setup, use the [manual workflow](LUCI.md#enroll-a-paired-ap).
- To revoke access, remove the node from controller monitoring and sync, changing the canary first if needed. Remove only the two matching forced-command entries on the AP. Review the obsolete address pin separately before reusing an address. This leaves the AP's Wi-Fi configuration in place.
- Tests cover loopback broadcast, code verification, conflicts, expiry, synthetic wired topologies and browser workflows. Physical Cudy and Flint bridge visibility, firewall behaviour and pairing still require device verification.
