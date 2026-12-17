"""mesh-diag against a synthetic /proc, apk database and UCI tree."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
DIAG = ROOT / 'packages/mesh-agent/files/mesh-diag'
UC = os.getenv('UCODE', 'ucode')

UBUS = """
return { connect: () => ({ call: function(obj, method) {
    if (obj == 'system') return { board_name:'cudy,m3000-v2-yt8821', model:'Cudy M3000 v2',
        kernel:'6.6.0', release:{ version:'25.12.6', revision:'r0-test' } };
    if (obj == 'service') return { meshsync:{ instances:{ watchdog:{ running:true } } },
        usteer:{ instances:{ usteer:{ running:true } } } };
    if (obj == 'network.wireless') return {
        radio0:{ up:true, pending:false, interfaces:[{ section:'wifinet2', ifname:'phy0-ap0' },
            { section:'wifinet4', ifname:'phy0-ap1' }] },
        radio1:{ up:false, pending:false, retry_setup_failed:true,
            interfaces:[{ section:'wifinet3' }] } };
    if (obj == 'hostapd.phy0-ap0') return { status:'ENABLED', ssid:'Secret SSID',
        bssid:'02:00:00:00:00:aa', freq:2462, channel:11 };
    return null;
} }) };
"""

WIRELESS = """config wifi-device 'radio0'
 option band '2g'
 option channel '11'
 option htmode 'HE20'
config wifi-device 'radio1'
 option band '5g'
 option channel '36'
 option htmode 'HE80'
config wifi-iface 'wifinet2'
 option device 'radio0'
 option mode 'ap'
 option ssid 'Secret SSID'
 option encryption 'psk2'
 option key 'secret-key'
config wifi-iface 'wifinet3'
 option device 'radio1'
 option mode 'ap'
 option ssid 'Secret SSID'
 option encryption 'psk2'
 option key 'secret-key'
"""


class Diag(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = r = Path(tmp.name) / 'root'
        mocks = Path(tmp.name) / 'mocks'
        mocks.mkdir()
        (mocks / 'ubus.uc').write_text(UBUS)
        files = {
            'proc/uptime': '3600.12 100.0\n',
            'proc/meminfo': 'MemTotal:         493000 kB\nMemFree: 1 kB\nMemAvailable:     301234 kB\n',
            'proc/stat': 'cpu  100 0 100 800 0 0 0 0 0 0\ncpu0 1 1 1 1\n',
            'proc/41/cmdline': '/usr/bin/ucode\0/usr/bin/mesh-agent\0hall\0stream\0',
            'proc/41/status': 'Name:\tucode\nVmRSS:\t    2400 kB\n',
            'proc/41/smaps_rollup': 'Rss: 2400 kB\nPss:                1300 kB\n',
            'proc/41/stat': '41 (ucode) S 1 1 1 0 -1 0 0 0 0 0 7 3 0 0 20 0 1 0 1 0 0\n',
            'proc/42/cmdline': '/bin/sh\0/usr/bin/mesh-sync\0guard-loop\0',
            'proc/42/status': 'VmRSS:\t     900 kB\n',
            'proc/42/stat': '42 (sh) S 1 1 1 0 -1 0 0 0 0 0 1 1 0 0 20 0 1 0 1 0 0\n',
            'proc/43/cmdline': '/usr/sbin/dropbear\0-F\0',
            'proc/43/status': 'VmRSS:\t     700 kB\n',
            'lib/apk/db/installed': 'P:mesh-agent\nV:0.7.0-r1\nI:40960\n\nP:mesh-sync\nV:0.7.0-r1\nI:61440\n\n'
                                    'P:busybox\nV:1.37\nI:999999\n\nP:usteer\nV:2025\nI:100\n',
            'etc/config/wireless': WIRELESS,
            'etc/config/meshsync': "config sync 'local'\n option id 'hall'\n list target 'wifinet2'\n"
                                   " list target 'wifinet3'\n",
            'etc/mesh-sync/agent.json': json.dumps(dict(epoch='e', revision=1,
                                                        profile=dict(ssid='Secret SSID', key='secret-key'))),
            'overlay_free_kb': '512\n',
        }
        for name, body in files.items():
            path = r / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(body)
        self.cmd = [UC, '-L', str(mocks / '*.uc')]
        if os.getenv('UCLIB'):
            self.cmd += ['-L', str(Path(os.environ['UCLIB']) / '*.so')]
        self.cmd.append(str(DIAG))

    def run_diag(self, *args, status=0):
        r = subprocess.run(self.cmd + list(args), capture_output=True, text=True, timeout=20,
                           env=dict(os.environ, MESH_DIAG_ROOT=str(self.root),
                                    POSIXLY_CORRECT='1'))  # musl getopt never permutes
        self.assertEqual(r.returncode, status, r.stderr)
        for private in ('Secret SSID', 'secret-key', '02:00:00:00:00:aa'):
            self.assertNotIn(private, r.stdout + r.stderr)
        return r.stdout

    def test_json(self):
        d = json.loads(self.run_diag('--json'))
        self.assertEqual(d['system']['board'], 'cudy,m3000-v2-yt8821')
        self.assertEqual(d['system']['mem_available_kb'], 301234)
        self.assertEqual(d['system']['uptime_s'], 3600)
        targets = {t['section']: t for t in d['sync']['targets']}
        self.assertIsNone(targets['wifinet2']['problem'])
        self.assertTrue(targets['wifinet2']['ssid_matches_profile'])
        self.assertEqual(targets['wifinet2']['hostapd']['frequency_mhz'], 2462)
        self.assertEqual(targets['wifinet3']['problem'], 'radio-down')
        self.assertEqual([p['name'] for p in d['packages']], ['mesh-agent', 'mesh-sync', 'usteer'])
        self.assertEqual(d['budget']['installed_bytes'], 102400)
        names = sorted(p['name'] for p in d['processes'])
        self.assertEqual(names, ['mesh-agent', 'mesh-sync'])
        self.assertEqual(d['budget']['pss_kb'], 1300 + 900)
        self.assertEqual(d['services']['meshsync'], dict(instances=1, running=1))
        self.assertIsNone(d['services']['meshmon'])
        radio1 = next(r for r in d['radios'] if r['radio'] == 'radio1')
        self.assertEqual((radio1['band'], radio1['up'], radio1['retry_setup_failed']), ('5g', False, True))
        text = ' '.join(d['warnings'])
        self.assertIn('wifinet3: radio-down', text)
        self.assertIn('overlay below 1 MiB', text)
        self.assertIn('radio1 is not up', text)

    def test_text_and_cpu(self):
        out = self.run_diag('--cpu', '1')
        self.assertIn('wifinet3', out)
        self.assertIn('PROBLEM radio-down', out)
        self.assertIn('serving 2462 MHz', out)
        self.assertIn('CPU 0', out)
        self.assertIn('of one core over 1 s', out)

    def test_usage(self):
        self.run_diag('--bogus', status=2)


if __name__ == '__main__':
    unittest.main()
