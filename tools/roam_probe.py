#!/usr/bin/env python3
"""Measure round-trip packet gaps on a private test LAN with a wired echo host."""
import argparse
import ipaddress
import json
import math
import secrets
import select
import socket
import statistics
import struct
import time
from pathlib import Path

PACKET = struct.Struct('!4s8sBI')
RATES = (5, 20)
MAGIC = b'MSH5'


def endpoint(value):
    ip = ipaddress.IPv4Address(value)
    if not any(ip in ipaddress.ip_network(net) for net in
               ['10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '127.0.0.0/8']):
        raise argparse.ArgumentTypeError('use a private LAN or loopback IPv4 address')
    return str(ip)


def echo(addr):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind(addr)
        print('Listening on', addr, flush=True)
        while True:
            data, peer = sock.recvfrom(PACKET.size + 1)
            if len(data) == PACKET.size and data.startswith(MAGIC):
                sock.sendto(data, peer)


def measure(addr, seconds):
    token = secrets.token_bytes(8)
    streams = {str(rate): [] for rate in RATES}
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.connect(addr)
        start = time.monotonic_ns()
        clock = lambda: (time.monotonic_ns() - start) / 1e6
        due = {rate: 0 for rate in RATES}
        end = seconds * 1000
        while clock() < end + 1000:
            now = clock()
            for rate in RATES:
                if now >= end or due[rate] > now:
                    continue
                rows = streams[str(rate)]
                sock.send(PACKET.pack(MAGIC, token, rate, len(rows)))
                rows.append([round(now, 3), None])
                # Record scheduling stalls, never burst to catch up.
                due[rate] = max(due[rate] + rate, now + rate / 2)
            deadline = min(due.values()) if now < end else end + 1000
            if not select.select([sock], [], [], max(0, deadline - clock()) / 1000)[0]:
                continue
            data = sock.recv(PACKET.size + 1)
            arrived = clock()
            if len(data) != PACKET.size:
                continue
            magic, nonce, rate, seq = PACKET.unpack(data)
            if magic != MAGIC or nonce != token or rate not in RATES:
                continue
            rows = streams[str(rate)]
            if seq < len(rows) and rows[seq][1] is None:
                rows[seq][1] = round(arrived, 3)
    return streams


def gaps(times):
    return [b-a for a, b in zip(times, times[1:])]


def summarize(streams, baseline, windows):
    base = baseline * 1000
    received = sorted(t for _, t in streams['5'] if t is not None)
    baseline_gaps = gaps([t for t in received if t < base])
    if len(baseline_gaps) < 10:
        raise ValueError('Insufficient baseline replies')
    normal = statistics.median(baseline_gaps)
    result = {'baseline_median_ms': round(normal, 2), 'streams': {}, 'windows': []}
    for rate, rows in streams.items():
        rx = sorted(t for _, t in rows if t is not None)
        result['streams'][rate] = {
            'sent': len(rows), 'missing': len(rows) - len(rx),
            'max_send_gap_ms': round(max(gaps([s for s, _ in rows]), default=0), 2),
            'max_receive_gap_ms': round(max(gaps(rx)), 2) if len(rx) > 1 else None}
    excess = []
    for left, right in windows:
        lo, hi = left * 1000, right * 1000
        if not base <= lo < hi or hi > streams['5'][-1][0]:
            raise ValueError('Window must follow baseline and fit inside recording')
        # Include gaps crossing the boundary. An unbounded outage is unknown.
        bounded = received[0] <= lo and received[-1] >= hi
        gap = max((b-a for a, b in zip(received, received[1:]) if b > lo and a < hi), default=0)
        send = [t for t, _ in streams['5']]
        stall = max((b-a for a, b in zip(send, send[1:]) if b > lo and a < hi), default=0)
        loss = [r for s, r in streams['20'] if lo <= s < hi]
        value = round(max(0, gap-normal), 2) if bounded else None
        if value is not None and stall <= 10:
            excess.append(value)
        result['windows'].append(dict(seconds=[left, right], excess_ms=value,
                                      missing_20ms=loss.count(None) if loss else None,
                                      sender_stall=stall > 10))
    result['valid_windows'] = len(excess)
    result['p95_excess_ms'] = sorted(excess)[math.ceil(.95*len(excess))-1] if excess else None
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    cmd = parser.add_subparsers(dest='command', required=True)
    for kind in ['echo', 'walk']:
        p = cmd.add_parser(kind)
        p.add_argument('wired_ip', type=endpoint)
        p.add_argument('--port', type=int, default=48940)
    p.add_argument('--seconds', type=int, default=120)
    p.add_argument('--out', type=Path, required=True)
    report = cmd.add_parser('report')
    report.add_argument('file', type=Path)
    report.add_argument('--baseline', type=float, default=10)
    report.add_argument('--window', nargs=2, action='append', type=float, default=[])
    args = parser.parse_args()
    if args.command == 'echo':
        return echo((args.wired_ip, args.port))
    if args.command == 'walk':
        if not 15 <= args.seconds <= 1800 or args.out.exists():
            parser.error('Choose 15–1800 seconds and a new output file')
        print('Recording. Stay still for the first 10 seconds.', flush=True)
        data = measure((args.wired_ip, args.port), args.seconds)
        with args.out.open('x') as out:
            json.dump(data, out)
        print(json.dumps(summarize(data, 10, []), indent=2))
    else:
        print(json.dumps(summarize(json.loads(args.file.read_text()), args.baseline,
                                   args.window), indent=2))


if __name__ == '__main__':
    main()
