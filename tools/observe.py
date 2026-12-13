#!/usr/bin/env python3
"""Run the read-only agent over SSH or display synthetic home telemetry."""
import argparse
import concurrent.futures
import json
from pathlib import Path
import re
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
AGENT = ROOT / "packages/mesh-agent/files/mesh-agent"
DEMO = ROOT / "tests/fixtures/home.jsonl"


def target(value):
    name, sep, host = value.partition("=")
    if not sep or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,31}", name):
        raise argparse.ArgumentTypeError("expected NODE=SSH_HOST")
    if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.@:-]*", host):
        raise argparse.ArgumentTypeError("use an SSH alias or user@address")
    return name, host


def fetch(pair):
    name, host = pair
    cmd = ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=6",
           "-o", "StrictHostKeyChecking=yes", host, "ucode", "-", name]
    result = subprocess.run(cmd, input=AGENT.read_bytes(), capture_output=True,
                            timeout=15, check=True)
    obj = json.loads(result.stdout)
    if obj["node_id"] != name or obj["v"] != 1 or obj["kind"] != "snapshot":
        raise ValueError("unexpected snapshot")
    return obj


def display(event, previous):
    d = event["data"]
    node = event["node_id"]
    old = previous.get(node)
    if old and old["boot_id"] == event["boot_id"] and old["seq"] >= event["seq"]:
        return
    previous[node] = event
    ports = [f'{p["dev"]}={p["speed_mbps"]}Mb/s' for p in d["links"]
             if p["speed_mbps"] is not None]
    print(node, d["board"] or "unknown board", *ports)
    for b in d["bss"]:
        busy = "?"
        s = b["survey"]
        if (old and old["boot_id"] == event["boot_id"] and s and b["phy"]
                and event["seq"] - old["seq"] <= 30000
                and max(old["age_ms"], event["age_ms"]) <= 5000):
            for a in old["data"]["bss"]:
                if any(a[k] != b[k] for k in ("bssid", "phy", "frequency_mhz")):
                    continue
                before = a["survey"]
                if before and all(0 <= t["busy_ms"] <= t["active_ms"] for t in (s, before)):
                    active = s["active_ms"] - before["active_ms"]
                    used = s["busy_ms"] - before["busy_ms"]
                    if active > 0 and 0 <= used <= active:
                        busy = f"{1000 * used // active / 10:.1f}%"
        clients = b["clients"]
        count = "?" if clients is None else len(clients)
        signals = [c["signal_dbm"] for c in (clients or []) if c["signal_dbm"] is not None]
        weakest = f"{min(signals)} dBm" if signals else "?"
        print(f'  {b["dev"]}  {b["frequency_mhz"]} MHz  clients={count}  '
              f'busy={busy}  weakest={weakest}')
    if d["warnings"]:
        print("  unavailable:", ", ".join(d["warnings"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("nodes", type=target, nargs="*", metavar="NODE=SSH_HOST")
    parser.add_argument("--demo", action="store_true", help="no network access")
    parser.add_argument("--jsonl", action="store_true", help="include raw MACs and SSIDs")
    parser.add_argument("--count", type=int, default=2)
    args = parser.parse_args()
    if args.demo == bool(args.nodes):
        parser.error("choose --demo or supply at least one node")
    if not 1 <= args.count <= 120 or len(args.nodes) > 32:
        parser.error("use 1–120 samples and at most 32 nodes")
    if len(dict(args.nodes)) != len(args.nodes):
        parser.error("duplicate node name")
    previous = {}

    def emit(event):
        if args.jsonl:
            print(json.dumps(event, separators=(",", ":")), flush=True)
        else:
            display(event, previous)
            sys.stdout.flush()

    if args.demo:
        for line in DEMO.read_text().splitlines():
            emit(json.loads(line))
        return 0
    failed = False
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        for i in range(args.count):
            if i:
                time.sleep(5)
            jobs = {pool.submit(fetch, pair): pair[0] for pair in args.nodes}
            for job in concurrent.futures.as_completed(jobs):
                try:
                    emit(job.result())
                except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
                    failed = True
                    print(f"{jobs[job]}: capture failed. Check SSH trust, key login and ucode.",
                          file=sys.stderr)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
