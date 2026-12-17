# Home mesh handout · v0.7.0

**17 December 2026 · OpenWrt 25.12.6 · [Installed baseline source](https://github.com/miercolesv/mesh-code/commit/be255b4d3f8c6ed00981c2d21766fa0df6222912)**

**[Upgrade and pair the new AP](INSTALL.md) independently of walk testing.** Keep usteer enabled. Mesh roaming runs in shadow mode. It records which moves it would suggest and watches for subsequent associations. It sends no steering requests.

## What has been verified

- **Latest check, 17 December** — the new attic WR3000H is installed physically and has no mesh packages yet. The Flint reports 0.4.0 for the controller, agent and LuCI, with mesh-sync 0.3.1. All three original nodes report telemetry. Revision 1 shows floor1 verified, hall inactive and flint queued. Only the 2.4 GHz radio appeared on hall. All three were excluded from the roaming evaluation. [Check hall before enrollment](INSTALL.md#1-check-the-existing-mesh).

- **Initial baseline** — all three managed nodes reported live telemetry. The first shared Wi-Fi profile was published as revision 1. All three returned `verified` with no changes needed. That establishes a baseline. A password change, automatic rollback and offline catch-up still need hardware trials.
- **In development** — v0.4.0 passed 38 automated tests and desktop and mobile LuCI checks with synthetic data. The operator reported the 0.4.0 update installed. The walk test is pending. The [0.5.0 lab trial](TRIAL.md) is optional and has no hardware validation yet.

- **0.6.0** adds temporary pairing, passive usteer peer visibility and wired path inference. The hardware rollout is pending.
- **0.7.0** (local, not yet installed) stops an inactive AP such as hall from queueing the Flint. It names the failing interface, adds `mesh-diag`, channel surveys, central 802.11r/k/v and opt-in active steering. [Upgrade guide](UPGRADE.md). Run `mesh-diag` on hall first. It shows why wifinet3 is not serving.

## Layout and Wi-Fi ownership

The Flint 2 routes traffic, runs the controller and provides Wi-Fi. All other APs use wired backhaul in bridge mode. There is no separate switch.

| Node | Location and device | Upstream path | Managed Wi-Fi sections |
| --- | --- | --- | --- |
| `flint` | Ground floor, living room · Flint 2 | Root | `default_radio0`, `default_radio1` |
| `hall` | Ground floor, entrance hall · M3000 | Direct to Flint | `wifinet2`, `wifinet3` |
| `floor1` | First floor, near the middle · WR3000H | Direct to Flint, 2.5 Gbps observed | `wifinet2`, `wifinet3` |
| `attic` | Second WR3000H, attic | Confirm direct Flint cable or cascade via `floor1` | Inspect locally before enrollment |

Only the main dual-band network is shared. Each current node has a separate hidden emergency network. Keep those sections outside sync. On hall and floor1 the emergency section is `wifinet4`. Check the attic device separately. On the Flint it is `wifinet2`. **Never copy the Flint's section list to the Cudys.** A radio reload can briefly interrupt every SSID on the radio.

The latest hall sample shows 1 Gbps full duplex on inferred eth0. Earlier samples included 100 Mbps and 2.5 Gbps. Record its speed before each test. Check the cable and terminations if it drops again. A future direct attic cable would free up a different layout, with the hall on a gigabit port. Update the configured parent only after physically moving a cable. Verify the replacement AP's SSH identity and local target names before [pairing it](DISCOVERY.md#add-the-attic-wr3000h).

## Before the walk

1. On each device run `apk info -v | grep -E '^(mesh-|luci-app-mesh-)'` to check versions. The walk test works with 0.4.0 or later. Follow the [0.7.0 upgrade guide](UPGRADE.md). The development APKs are unsigned.
2. On the Flint run the checks below. Expect each managed node to verify the same desired revision. Confirm three reporting nodes before enrollment and four afterwards and review any excluded APs. An old agent can still report basic telemetry.
3. In **LuCI → Status → Mesh topology → Clients**, identify the test phone using the MAC it uses for this network. Open **Roaming** on a second device so the results stay visible.

```sh
mesh-sync status
ubus call meshmon status
ubus call meshmon roaming
```

## Walk test

Connect the phone to the main SSID. Keep a continuous ping to the Flint's LAN address running on the phone if possible. Walk slowly from the living room to the hall, then upstairs and back. Pause for 20–30 seconds at each stop. Repeat in the reverse direction without changing radio settings.

| Stop | Serving AP and RSSI | Suggested AP and gain | Actual next AP | Lost pings or interruption | Returned within 60 s? |
| --- | --- | --- | --- | --- | --- |
| Living room | | | | | |
| Entrance hall | | | | | |
| First floor | | | | | |
| Return | | | | | |

- **Would suggest** — the policy saw sustained weakness or load and at least 6 dB of improvement in three qualifying same-band observations. The suggested move is hypothetical.
- **Need fresh paired reports** — the phone may have reported only neighboring APs. A weak serving signal alone cannot identify a better target. Inspect `ubus call usteer connected_clients` on the serving AP.
- **Excluded** — check agent version, revision, telemetry age and the physical uplink. A link at 100 Mbps is still connected. A down link excludes its branch.
- **Association changed** — the phone appeared on another AP. Use the ping record to assess interruption. The observed move alone cannot identify its cause.

Keep raw output private because it includes device identifiers. Share a sanitized table for review. [Trace capture and replay](ROAMING.md#walk-test-and-replay) are available for closer analysis.

## Operating the network

Use **Network → Mesh Wi-Fi** on the Flint for [preview, apply and rollback](LUCI.md). Use wired administration and verify the target list first. A failed confirmation triggers local recovery after roughly 90 seconds. A working but unwanted password can still pass verification. Check association, DHCP and connectivity with a real client. To restore the preceding shared profile, use **Rollback** or run `mesh-sync rollback` on the Flint.

For the next development session, compare the walk results against the [M4 and M5 criteria](https://github.com/miercolesv/mesh-system/blob/main/docs/MASTER_IMPLEMENTATION_PLAN.md) with [walk_report.py](TOOLS.md#walk-test-reports). Then turn fast roaming on for the house and try [active steering](STEERING.md#active-steering) on one AP pair before enabling it everywhere. Keep a single steering authority: `mesh-sync steering active` stops usteer on that node and `mesh-sync steering shadow` restores it.
