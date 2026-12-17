# Diagnostics and workstation tools · 0.7.0

## mesh-diag

Installed with mesh-agent on every node. It is read-only and prints no SSIDs, passwords, keys or MAC addresses, so the output can be shared.

```sh
mesh-diag                # summary
mesh-diag --cpu 60       # also measure CPU of mesh processes over 60 s
mesh-diag --json         # machine-readable
```

It reports:

- Board, release, memory and free overlay space. It warns below 1 MiB, because a pending change needs room for the wireless backup.
- Installed mesh packages with their size, plus ucode, usteer, DAWN, wpad and dropbear.
- Which of meshmon, meshsync, usteer, DAWN and rpcd are running, and a warning when two steering daemons run at once.
- Each radio's band, channel, mode and netifd state.
- Each sync target as `serving` (with frequency) or `PROBLEM` with the same reason token as `mesh-sync status`, plus a hint.
- Mesh processes with PSS (or RSS where the kernel lacks smaps_rollup) and, with `--cpu`, CPU as a percentage of one core. The total supports the [resource targets](https://github.com/miercolesv/mesh-system/blob/main/docs/MASTER_IMPLEMENTATION_PLAN.md#8-validation-release-and-rollback): controller with local agent below 32 MiB, agent below 8 MiB.

## Walk-test reports

`tools/walk_report.py` combines `roam_probe.py report` output and `mesh-roam replay` output (or roaming snapshots collected over time) per label. It prints the plan's metrics: transitions, median, p95 and worst excess gap, missed 20 ms probes, observed moves, returns within 60 seconds, suggestions, moves to the suggested or a different target, BTM refusals and accepted-without-move.

```sh
python3 tools/walk_report.py usteer=walk1.json usteer=walk1-roam.jsonl \
                             active=walk2.json active=walk2-roam.jsonl
```

With fewer than ten transitions per label it says to show individual trials rather than rely on p95. Use `--json` for machine-readable output.

## Share traces safely

`tools/sanitize.py` pseudonymizes JSON and JSON Lines before you share them. MAC addresses, including inside longer strings, become stable locally administered addresses. SSIDs become `ssid-XXXXXX` and boot IDs become fake UUIDs. Fields named key, password, psk, token, code and similar are removed. Text that is not JSON is refused.

```sh
python3 tools/sanitize.py --key-file mesh.key captures/*.local.jsonl --out-dir shared/
```

Keep the key file private. It keeps pseudonyms consistent across files. With the key, a pseudonym can be traced back to the original by brute force. Without `--key-file` a random key is used and thrown away.

## Host build and tests

```sh
sudo apt-get install build-essential cmake meson ninja-build pkg-config libjson-c-dev \
    libssl-dev zlib1g-dev libzstd-dev libmd-dev fakeroot openssh-client
PREFIX=$HOME/mesh-host tools/build-host-tools.sh
export PATH=$HOME/mesh-host/bin:$PATH LD_LIBRARY_PATH=$HOME/mesh-host/lib UCLIB=$HOME/mesh-host/lib/ucode
python3 -m unittest discover -s tests
APK=$HOME/mesh-host/bin/apk tools/build-apk.sh && tools/bundle.sh
```

`build-host-tools.sh` builds libubox, uci, ucode at the OpenWrt 25.12.6 pin (with the uci, socket and digest modules) and apk-tools 3.0.8. The GitHub workflow runs the same steps, plus shellcheck and the LuCI check in Chromium, and attaches the APKs and ZIP to each run.
