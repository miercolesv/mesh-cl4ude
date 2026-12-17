# mesh-code

**[Start here · Install from scratch or add a new WR3000H](docs/INSTALL.md)** · Copy-and-paste commands for the Flint 2 and wired Cudy APs, including how to diagnose an inactive sync target.

**[0.6.0 · Upgrade, discover and pair APs](docs/DISCOVERY.md)** · Native LuCI discovery, one-time pairing and learned wired paths. Upgrade the Flint first. Existing APs keep their keys.

**[0.5.0 · Voluntary roaming trial and radio advice](docs/TRIAL.md)** — isolated one-client test, measured packet gaps, and native LuCI channel comparisons. Installation leaves normal roaming in shadow mode.

**[Home mesh handout](docs/HANDOUT.md)** · Deployment status, AP layout, upgrade checklist, walk-test worksheet and recovery steps.

Wi-Fi and Ethernet monitoring with optional SSID synchronization for vanilla OpenWrt 25.12.6. This is the first working slice of the [mesh-system plan](https://github.com/miercolesv/mesh-system/blob/main/docs/MASTER_IMPLEMENTATION_PLAN.md).

**[Upgrade to 0.4.0 and evaluate roaming](docs/ROAMING.md)** in LuCI under Status → Mesh topology → Roaming. The shadow policy compares fresh client reports and records observed moves while usteer remains in control.

**[Set up live monitoring on the Flint 2](docs/LIVE.md)** to see the wired topology, reporting state, negotiated rates, stations and channel utilization under LuCI → Status → Mesh topology. The controller maintains an SSH stream to each remote agent. The local agent runs directly. Monitoring leaves Wi-Fi, bridges and usteer unchanged.

**[Use native LuCI management](docs/LUCI.md)** for profile preview, apply, rollback, revision history, trusted AP enrollment and the combined client list.

**[Enable centralized SSID sync](docs/SYNC.md)** to publish one profile from the Flint, check a first AP, recover unconfirmed changes and catch up after reconnect. Existing monitoring keys remain read-only. You explicitly select targets. Pairing provisions a separate restricted sync key. Use a wired management session for changes.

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
| [mesh-roam](packages/mesh-controller/files/mesh-roam) | Passive candidate evaluation, outcome history and local replay. Included in mesh-controller. |
| [mesh-sync](packages/mesh-sync/files/main.uc) | Optional controller and AP receiver. Preview, publish, verify, reconcile and roll back a shared SSID profile. |
| [mesh-agent](packages/mesh-agent/files/mesh-agent) | One v1 snapshot or a continuous stream. Reads system board, hostapd status and clients, nl80211 survey, and Ethernet sysfs. |
| [mesh-controller](packages/mesh-controller/files/mesh-controller) | Validates v1 and v2 input in replay or supervised live mode. Keeps recent telemetry in RAM. |
| [luci-app-mesh](packages/luci-app-mesh/files/mesh.js) | Native LuCI topology and client views plus separate administration RPCs and profile controls. |
| [observe.py](tools/observe.py) | Workstation convenience command for concurrent SSH samples and a human-readable summary. |

Build unsigned, architecture-independent test APKs on Linux with the official OpenWrt 25.12.6 SDK unpacked. The build uses the SDK's own fakeroot and APK v3 tools.

```sh
export STAGING_DIR_HOST=/absolute/path/to/openwrt-sdk/staging_dir/host
./tools/build-apk.sh
```

Outputs go to `dist/`. The agent package declares ucode, fs, UCI, ubus and nl80211 dependencies. The live controller uses Dropbear and the dashboard requires LuCI and rpcd with ucode. These test builds have no installation hooks, signing key or production feed. Package integrity checks do not establish publisher trust. Use the SSH path for early testing.

## Development

```sh
python3 -m unittest discover -s tests -v
ucode packages/mesh-controller/files/mesh-controller < tests/fixtures/home.jsonl
```

Tests require Python 3.9+ and ucode with fs. Set `UCODE` to an alternate executable and `UCLIB` to a directory of native modules when testing a local build. The suite supplies mock ubus, nl80211, sysfs and SSH. It never contacts a real AP.

See the [snapshot contract](docs/SNAPSHOT.md) for units, rejection rules and limits. Next steps are checking real board capabilities, comparing driver counters with hostapd data and measuring resource use. Autonomous steering remains future work. The isolated trial requires local authorization on both APs.

Pairing tests use ucode-mod-socket, ucode-mod-digest, ssh-keygen, and broadcast confined to loopback. The sync integration suite requires ucode-mod-uci. It runs the production transaction code against temporary UCI files, with simulated SSH, hostapd and netifd. Check for skipped tests on host builds without libuci.

Set `LUCI_THEME` to an extracted LuCI theme directory containing cascade.css and mobile.css when generating a styled offline preview. With Python Playwright and Chromium installed, run `python3 tools/check-ui.py` after generating the preview. Set `CHROMIUM` to select an alternate browser binary. The preview uses simulated RPC responses and does not contact a router.
