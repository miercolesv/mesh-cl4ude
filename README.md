# mesh-code

One controller for every OpenWrt access point in the house. The Flint 2 manages the dumb wired APs and coordinates roaming between them on vanilla OpenWrt 25.12.6. It is the working implementation of the [mesh-system plan](https://github.com/miercolesv/mesh-system/blob/main/docs/MASTER_IMPLEMENTATION_PLAN.md).

**[Install and use guide](docs/GUIDE.md)** · One walkthrough from installation to everyday use, roaming, channel surveys, troubleshooting and removal.

**[Start here · Install from scratch or add a new WR3000H](docs/INSTALL.md)** · Copy-and-paste commands for the Flint 2 and wired Cudy APs, including how to diagnose an inactive AP.

**[0.7.0 · Upgrade](docs/UPGRADE.md)** · Fast-roaming settings managed centrally, optional active steering, `mesh-diag`, channel surveys. An AP with a radio down no longer blocks the others. Shadow mode stays the default.

**[Fast roaming and active steering](docs/STEERING.md)** · Set 802.11r/k/v on every AP from one profile. Optionally make the controller the only steering authority: each AP measures its clients and the controller sends voluntary 802.11v transitions.

**[Channel surveys](docs/RADIO.md)** · `mesh-radio survey` on an AP, channel comparison in LuCI. **[Diagnostics and tools](docs/TOOLS.md)** · `mesh-diag`, walk-test reports, trace sanitizer, host build.

**[Home mesh handout](docs/HANDOUT.md)** · Deployment status, AP layout, upgrade checklist, walk-test worksheet and recovery steps.

| What | Where |
| --- | --- |
| Manage APs | One shared SSID, security and fast-roaming profile with preview, canary, per-AP watchdog rollback, revision history and offline catch-up. [SYNC](docs/SYNC.md) · [LuCI](docs/LUCI.md) |
| Add APs | Discovery and one-time pairing in LuCI, restricted forced-command keys. [DISCOVERY](docs/DISCOVERY.md) |
| Monitor | Live topology, negotiated link rates, learned wired paths, stations, airtime. [LIVE](docs/LIVE.md) |
| Roam | Shadow policy, outcome history and replay ([ROAMING](docs/ROAMING.md)), one-client lab trial ([TRIAL](docs/TRIAL.md)), active steering ([STEERING](docs/STEERING.md)). |

## Try it without hardware

Run from the checkout with Python 3.9 or later. No Python packages are needed.

```sh
python3 tools/observe.py --demo
```

This replays two rounds from four **synthetic** nodes. The first round has no prior survey, so busy time shows as `?`. The second shows 31%, 25%, 45% and 12% on the simulated 5 GHz radios. The incomplete 2.4 GHz data is deliberate. These are sample inputs, not measurements of the deployment.

For a clickable offline preview of the LuCI view run `python3 tools/preview.py` and open `build/demo.html`. It uses the same synthetic fixture.

## Observe OpenWrt over SSH

Use trusted OpenSSH aliases or user@address values with working noninteractive key login and known host keys. The following aliases are examples. Start with one AP, then add others. This works from a workstation with Python and the OpenSSH client. On Windows use `py -3` in place of `python3`.

```sh
python3 tools/observe.py hall=root@hall
python3 tools/observe.py flint=root@flint hall=root@hall floor1=root@floor1 attic=root@attic
```

The helper streams the agent to `ucode -` through SSH. No SCP, package installation or address discovery is needed. It samples twice by default, waiting five seconds between rounds. Use `--count 5` for a longer run. A failed host sets a nonzero exit code while working hosts continue.

The router needs ucode and its fs module. The ubus module provides board and hostapd data. The optional nl80211 module provides survey counters. Missing facilities produce warnings. SSH access must allow those reads. Unknown readings stay unknown. Reported port names include eth interfaces, which can be internal CPU links. A speed alone cannot identify the upstream neighbor.

Normal output omits SSIDs and MACs. **Raw snapshots contain SSIDs, MAC addresses and boot IDs.** Keep them private. Only use `--jsonl` when you need them. On a Linux workstation with ucode and its fs module, replay a capture as follows.

```sh
umask 077
mkdir -p captures
python3 tools/observe.py --jsonl hall=root@hall > captures/hall.local.jsonl
ucode packages/mesh-controller/files/mesh-controller < captures/hall.local.jsonl
```

## Packages

| Component | Current behavior |
| --- | --- |
| [mesh-roam](packages/mesh-controller/files/mesh-roam) | Candidate evaluation, outcome history and local replay. In active mode it queues voluntary transitions. Included in mesh-controller. |
| [mesh-sync](packages/mesh-sync/files/main.uc) | Controller and AP receiver. Preview, publish, verify, reconcile and roll back a shared SSID, security and fast-roaming profile. Executes steering requests and keeps 802.11k neighbour lists in step. |
| [mesh-agent](packages/mesh-agent/files/mesh-agent) | One v1 snapshot or a continuous stream. Reads system board, hostapd status and clients, nl80211 survey, Ethernet sysfs and bridge forwarding. In active mode it requests and collects beacon reports itself. |
| [mesh-diag](packages/mesh-agent/files/mesh-diag), [mesh-radio](packages/mesh-agent/files/mesh-radio) | Read-only node diagnostics. Operator-run channel survey. Both in mesh-agent. |
| [mesh-controller](packages/mesh-controller/files/mesh-controller) | Validates v1 and v2 input in replay or supervised live mode. Keeps recent telemetry in RAM. |
| [luci-app-mesh](packages/luci-app-mesh/files/mesh.js) | Native LuCI topology and client views plus separate administration RPCs and profile controls. |
| [observe.py](tools/observe.py) | Workstation convenience command for concurrent SSH samples and a human-readable summary. |

Build unsigned, architecture-independent test APKs on Linux, either with the official OpenWrt 25.12.6 SDK unpacked (`STAGING_DIR_HOST=/path/to/sdk/staging_dir/host`) or with the apk-tools built by [tools/build-host-tools.sh](docs/TOOLS.md#host-build-and-tests) (`APK=/path/to/apk`). `tools/bundle.sh` then assembles the release ZIP.

```sh
APK=$HOME/mesh-host/bin/apk ./tools/build-apk.sh
./tools/bundle.sh
```

Outputs go to `dist/`. The agent package declares ucode, fs, UCI, ubus and nl80211 dependencies. The live controller uses Dropbear and the dashboard requires LuCI and rpcd with ucode. These test builds have no signing key or production feed. The LuCI and controller packages carry small hooks that reload rpcd and monitoring. Package integrity checks do not establish publisher trust. Use the SSH path for early testing.

## Development

```sh
python3 -m unittest discover -s tests -v
ucode packages/mesh-controller/files/mesh-controller < tests/fixtures/home.jsonl
```

Tests require Python 3.9+ and ucode with fs. `tools/build-host-tools.sh` builds a matching ucode, uci and apk-tools. Set `UCODE` to an alternate executable and `UCLIB` to a directory of native modules when testing a local build. The suite supplies mock ubus, nl80211, sysfs and SSH. It never contacts a real AP.

See the [snapshot contract](docs/SNAPSHOT.md) for units, rejection rules and limits. Next steps on hardware: run `mesh-diag --cpu 60` against the resource budget, check mt76 survey counters with `mesh-radio`, and run paired usteer-versus-active walks before enabling active steering house-wide. Active steering needs an opt-in on every node. The isolated trial still requires local authorization on both APs.

Pairing tests use ucode-mod-socket, ucode-mod-digest, ssh-keygen, and broadcast confined to loopback. The sync integration suite requires ucode-mod-uci. It runs the production transaction code against temporary UCI files, with simulated SSH, hostapd and netifd. Check for skipped tests on host builds without libuci.

Set `LUCI_THEME` to an extracted LuCI theme directory containing cascade.css and mobile.css when generating a styled offline preview. With Python Playwright and Chromium installed, run `python3 tools/check-ui.py` after generating the preview. Set `CHROMIUM` to select an alternate browser binary. The preview uses simulated RPC responses and does not contact a router.
