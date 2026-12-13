import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'tools/observe.py'


class CLI(unittest.TestCase):
    def run_cli(self, *args, env=None):
        return subprocess.run([sys.executable, SCRIPT, *args], env=env, text=True,
                              capture_output=True, timeout=10)

    def test_demo(self):
        r = self.run_cli('--demo')
        self.assertEqual(r.returncode, 0)
        self.assertIn('busy=31.0%', r.stdout)
        self.assertIn('weakest=-65 dBm', r.stdout)
        self.assertNotIn('02:00:', r.stdout)
        self.assertNotIn('Lab A', r.stdout)

    def test_arguments(self):
        for args in [[], ['hall=-V'], ['x;id=host'], ['hall=a','hall=b'],
                     ['--demo','x=host'], ['--count','0','x=host']]:
            self.assertEqual(self.run_cli(*args).returncode, 2)

    def test_ssh_stdin_and_partial_failure(self):
        with tempfile.TemporaryDirectory() as d:
            ssh = Path(d) / 'ssh'
            ssh.write_text("""#!/bin/sh
set -eu
while [ "$#" -gt 4 ]; do shift; done
[ "$1" = root@ok ] || exit 255
[ "$2" = ucode ] && [ "$3" = - ] || exit 2
exec "${UCODE:-ucode}" -L "$MOCKS/*.uc" - "$4"
""")
            ssh.chmod(0o755)
            env = dict(os.environ, PATH=d+':'+os.environ['PATH'],
                       MOCKS=str(ROOT/'tests/mocks'))
            r = self.run_cli('--count','1','--jsonl','floor1=root@ok','hall=offline',env=env)
            self.assertEqual(r.returncode, 1, r.stderr)
            event = json.loads(r.stdout)
            self.assertEqual(event['node_id'], 'floor1')
            self.assertEqual(event['data']['links'][1]['speed_mbps'], 2500)
            self.assertIn('hall: capture failed',r.stderr)
