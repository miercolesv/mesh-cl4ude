# mesh-code

One controller for every OpenWrt access point in the house. The main router (here a GL.iNet Flint 2) manages the dumb wired APs (Cudy M3000 and WR3000H) and coordinates roaming between them. It runs on vanilla OpenWrt 25.12.6: no cloud, no reflashing and no extra daemons on the APs beyond a few ucode scripts. This repository implements the [mesh-system plan](https://github.com/miercolesv/mesh-system/blob/main/docs/MASTER_IMPLEMENTATION_PLAN.md).

**→ [Install and use guide](docs/GUIDE.md)**: from installation to everyday use, roaming, channel surveys, troubleshooting and removal.

![Mesh topology in LuCI, sample data](docs/img/topology.png)

## What it does

| Area | What you get |
| --- | --- |
| Manage APs | One shared SSID, security and 802.11r/k/v profile for every AP. Preview, then roll out to a first AP before the rest. Each AP restores its old settings by itself if a change isn't confirmed within 90 s. Revision history, rollback, and catch-up for APs that were offline. |
| Set up and add APs | All in LuCI: choose each node's networks, make the router the controller, discover and pair APs with a one-time code. Each AP gets two restricted keys and no shell access. |
| Monitor | Live topology, negotiated link speeds, wired paths learned from the bridges, clients, airtime. Alerts for slow links, weak clients and APs that aren't serving. |
| Roam | Shadow mode (default) records what the policy would do while usteer stays in charge. Opt-in active mode makes the controller the only steering authority: APs measure their clients with beacon reports, the controller sends voluntary 802.11v transitions and keeps 802.11k neighbour lists in step. |
| Channels | `mesh-radio survey` measures a radio. LuCI ranks the channels for that AP and never changes them itself. |
| Diagnose | `mesh-diag` shows radio, hostapd, sync, service and resource state, and is safe to share. |

## Quick start

From a Linux or macOS computer with OpenSSH, in the extracted release folder (`mesh-0.7.0.zip`):

```sh
sh install-node.sh --controller 192.0.2.1   # the router: controller, agent, LuCI
sh install-node.sh 192.0.2.2                # each AP: agent and sync receiver
```

`install-node.sh` checks every APK against SHA256SUMS, copies it with `scp -O` and installs it with its dependencies from the signed OpenWrt feeds. The rest happens in LuCI:

1. On each node, **Network → Mesh node**: choose its ID and main Wi-Fi networks.
2. On the router, **Network → Mesh Wi-Fi**: **Set up this router as controller**.
3. Start discovery there, select **Start pairing** on an AP, paste its code and enroll it. The first AP receives the router's settings as revision 1.

The [guide](docs/GUIDE.md) walks through it.

![Mesh node page on an AP, sample data](docs/img/node.png) Already on 0.6.0? See [UPGRADE.md](docs/UPGRADE.md).

The APKs are unsigned development builds, installed with `--allow-untrusted`. Use only packages you built yourself or checked against SHA256SUMS.

## Documentation

| Guide | Covers |
| --- | --- |
| [GUIDE.md](docs/GUIDE.md) | Install and use, start to finish |
| [UPGRADE.md](docs/UPGRADE.md) | Upgrading from 0.6.0, what changed, rolling back |
| [INSTALL.md](docs/INSTALL.md) | Detailed install, adding the attic AP, bootstrapping a new house |
| [STEERING.md](docs/STEERING.md) | Fast-roaming profile and active steering |
| [RADIO.md](docs/RADIO.md) | Channel surveys and advice |
| [TOOLS.md](docs/TOOLS.md) | `mesh-diag`, walk-test reports, trace sanitizer, host build |
| [SYNC.md](docs/SYNC.md) · [LUCI.md](docs/LUCI.md) · [DISCOVERY.md](docs/DISCOVERY.md) | Profile sync, LuCI management, pairing |
| [LIVE.md](docs/LIVE.md) · [ROAMING.md](docs/ROAMING.md) · [TRIAL.md](docs/TRIAL.md) | Monitoring, shadow policy, one-client trial |
| [SNAPSHOT.md](docs/SNAPSHOT.md) | Agent stream format v1–v4 |
| [HANDOUT.md](docs/HANDOUT.md) | Deployment status, AP layout, walk-test worksheet |

## Packages

| Package | Installed on | Contents |
| --- | --- | --- |
| mesh-agent | Every node | [mesh-agent](packages/mesh-agent/files/mesh-agent) telemetry stream (and beacon-report measurement in active mode), [mesh-diag](packages/mesh-agent/files/mesh-diag), [mesh-radio](packages/mesh-agent/files/mesh-radio) |
| mesh-sync | Every node | [Profile controller and AP receiver](packages/mesh-sync/files/main.uc): preview, publish, verify, roll back, pairing, steering requests, neighbour lists |
| mesh-controller | Router | [Stream validator and cache](packages/mesh-controller/files/mesh-controller), [roaming policy](packages/mesh-controller/files/mesh-roam) |
| luci-app-mesh | Router | [Topology, clients, roaming and radio views](packages/luci-app-mesh/files/mesh.js), [management page](packages/luci-app-mesh/files/manage.js), rpcd backends |
| luci-app-mesh-ap | Every node | [Mesh node page](packages/luci-app-mesh-ap/files/node.js): node ID and networks, pairing, steering mode, survey, diagnostics; [rpcd backend](packages/luci-app-mesh-ap/files/meshnode) |

Dependencies come from the standard OpenWrt feeds: ucode with the fs, ubus, uci, nl80211, uloop, socket and digest modules, plus dropbear, LuCI and rpcd-mod-ucode.

![Roaming in active mode, sample data](docs/img/roaming.png)

## Try it without hardware

```sh
python3 tools/observe.py --demo                     # replay synthetic agent snapshots
python3 tools/preview.py && open build/demo.html    # offline LuCI preview (xdg-open on Linux)
```

The preview runs the production LuCI views against simulated data. To read a real AP over SSH without installing anything, run `python3 tools/observe.py hall=root@192.0.2.2`. Raw captures (`--jsonl`) contain SSIDs and MAC addresses. Pass them through `tools/sanitize.py` before sharing.

## Build and test

On Linux (Debian or Ubuntu packages listed in [TOOLS.md](docs/TOOLS.md#host-build-and-tests)):

```sh
PREFIX=$HOME/mesh-host tools/build-host-tools.sh    # libubox, uci, ucode at the 25.12.6 pin, apk-tools
export PATH=$HOME/mesh-host/bin:$PATH LD_LIBRARY_PATH=$HOME/mesh-host/lib UCLIB=$HOME/mesh-host/lib/ucode
python3 -m unittest discover -s tests                # mocks only, never contacts a router
APK=$HOME/mesh-host/bin/apk tools/build-apk.sh       # noarch APKs into dist/
tools/bundle.sh                                      # dist/mesh-0.7.0.zip
APK_DIR=dist tools/install-node.sh --controller 192.0.2.1
```

`python3 tools/check-ui.py` drives the offline preview in Chromium with Playwright on desktop and phone widths. Set `LUCI_THEME` to a LuCI theme directory for a styled preview. The [workflow](.github/workflows/ci.yml) runs the same steps on every push.

## Status

The code is tested by the automated suite, offline in a browser, and on an emulated OpenWrt 25.12.6 router with simulated radios and real hostapd. On the real Flint and Cudys: monitoring and revision 1 of the profile are verified. Active steering, channel surveys and the resource budget still need measurements on the hardware. See the [plan's progress table](https://github.com/miercolesv/mesh-system/blob/main/docs/MASTER_IMPLEMENTATION_PLAN.md).
