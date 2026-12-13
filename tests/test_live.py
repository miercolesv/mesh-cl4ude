"""Exercise the streaming pipeline with temporary paths and a scripted SSH peer."""
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest

from test_observer import FIX, MOCKS, ROOT, invoke

AGENT = ROOT / 'packages/mesh-agent/files/mesh-agent'
WORKER = ROOT / 'packages/mesh-controller/files/mesh-controller'
UI = ROOT / 'packages/luci-app-mesh/files'


def command(path, *args):
    cmd = [os.getenv('UCODE', 'ucode'), '-L', str(MOCKS / '*.uc')]
    if os.getenv('UCLIB'):
        cmd += ['-L', str(Path(os.environ['UCLIB']) / '*.so')]
    return [*cmd, str(path), *args]


def frame(event):
    line = json.dumps(event).encode()
    return line + b' ' * (4095 - len(line) % 4096) + b'\n'


def wait_for(predicate, proc):
    end = time.monotonic() + 5
    while time.monotonic() < end:
        if proc.poll() is not None:
            raise AssertionError(proc.stderr.read())
        if predicate():
            return
        time.sleep(.025)
    raise AssertionError('timed out waiting for worker')


class Live(unittest.TestCase):
    def test_bad_arguments(self):
        for args in [('watch', '../a', 'local'), ('watch', 'abc', 'host;echo')]:
            self.assertEqual(invoke('mesh-controller', *args).returncode, 2)

    def test_stream(self):
        with tempfile.TemporaryDirectory() as tmp:
            script = Path(tmp) / 'agent'
            script.write_text(AGENT.read_text().replace('sleep(5000)', 'sleep(100)'))
            with subprocess.Popen(command(script, 'hall', 'stream'),
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE) as p:
                try:
                    import select
                    records = []
                    for _ in range(2):
                        self.assertTrue(select.select([p.stdout], [], [], 3)[0])
                        block = p.stdout.read(4096)
                        self.assertEqual(len(block), 4096, p.stderr.read() if not block else '')
                        records.append(json.loads(block))
                    self.assertGreater(records[1]['seq'], records[0]['seq'])
                finally:
                    p.terminate()

    def test_reconnect(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            script, peer, cache = d / 'worker', d / 'peer', d / 'hall.json'
            script.write_text(WORKER.read_text().replace('/var/run/meshmon', tmp)
                              .replace('/usr/bin/dbclient', str(peer)))
            events = list(map(json.loads, FIX.read_text().splitlines()))
            (d / 'one').write_bytes(frame(events[1]) + frame(events[0]) + frame(events[4]))
            (d / 'two').write_bytes(frame(events[4]) + frame(dict(events[4], seq=11000)))
            peer.write_text("""#!/bin/sh
echo "$@" >> log
if [ -f once ]; then
    cat two
    sleep 10
else
    touch once
    cat one
fi
""")
            peer.chmod(0o700)
            cmd = command(script, 'watch', 'hall', 'ap.lan')
            # Only the agent needs mock fs. The worker uses real files and pipes.
            del cmd[1:3]
            with subprocess.Popen(cmd, cwd=d, stderr=subprocess.PIPE, start_new_session=True) as p:
                try:
                    wait_for(lambda: cache.exists() and len(json.loads(cache.read_text())['history']) == 2, p)
                    s = json.loads(cache.read_text())
                    self.assertEqual(s['radios'][1]['busy_pct'], 31)
                    self.assertNotIn('Lab A', cache.read_text())
                    wait_for(lambda: len(json.loads(cache.read_text())['history']) == 1, p)
                    self.assertIsNone(json.loads(cache.read_text())['radios'][1]['busy_pct'])
                    self.assertEqual((d / 'log').read_text().count('root@ap.lan /usr/bin/mesh-agent hall stream'), 2)
                    self.assertFalse((d / 'flint.json').exists())
                finally:
                    if p.poll() is None:
                        os.killpg(p.pid, signal.SIGTERM)
            self.check_rpc(d, s)

    def check_rpc(self, d, sample):
        rpc = d / 'rpc'
        code = (UI / 'meshmon').read_text().replace('/var/run/meshmon', str(d))
        rpc.write_text(code.replace('return { meshmon:', 'let api = { meshmon:') +
                       '\nprint(sprintf("%J", api.meshmon.status.call({})));')
        (d / 'uci.uc').write_text("""return { cursor: () => ({
            foreach: (file, kind, cb) => cb({'.name':'hall',host:'ap.lan',port:'wan'})
        }) };""")
        cmd = command(rpc)
        cmd[2] = str(d / '*.uc')
        for age, expected in [(0, 'partial'), (30, 'stale'), (None, 'waiting')]:
            cache = d / 'hall.json'
            if age is None:
                cache.unlink()
            else:
                cache.write_text(json.dumps(dict(sample, seen=sample['seen']-age)))
            status = json.loads(subprocess.check_output(cmd))['nodes'][0]
            self.assertEqual(status['state'], expected)
            self.assertNotIn('host', status)
            self.assertEqual('clients' in status, age == 0)
