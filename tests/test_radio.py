"""Operator-run survey, v4 stream records and the LuCI channel ranking."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

from test_observer import ROOT, invoke, sample

RADIO = ROOT / 'packages/mesh-agent/files/mesh-radio'
AGENT = ROOT / 'packages/mesh-agent/files/mesh-agent'
VIEW = ROOT / 'packages/luci-app-mesh/files/mesh.js'
UC = os.getenv('UCODE', 'ucode')


def ie(kind, *data):
    return dict(type=kind, data=''.join(map(chr, data)))


# Synthetic scan: one 80 MHz neighbour broadcasting two SSIDs, one weak
# 20 MHz neighbour, our own BSS, a stale entry and an entry on another band.
SCAN = [
    dict(bss=dict(bssid='02:00:00:00:00:bb', frequency=5180, signal_mbm=-2000, seen_ms_ago=10)),
    dict(bss=dict(bssid='06:11:22:33:44:50', frequency=5180, signal_mbm=-5500, seen_ms_ago=100,
                  information_elements=[ie(61, 36, 5), ie(192, 1, 42, 0)])),
    dict(bss=dict(bssid='06:11:22:33:44:51', frequency=5180, signal_mbm=-5700, seen_ms_ago=100,
                  information_elements=[ie(61, 36, 5), ie(192, 1, 42, 0)])),
    dict(bss=dict(bssid='0a:00:00:00:00:01', frequency=5745, signal_mbm=-8500, seen_ms_ago=200)),
    dict(bss=dict(bssid='0a:00:00:00:00:02', frequency=5500, signal_mbm=-6000, seen_ms_ago=999999)),
    dict(bss=dict(bssid='0a:00:00:00:00:03', frequency=2412, signal_mbm=-4000, seen_ms_ago=100)),
]
FREQS = [5180, 5200, 5220, 5240, 5260, 5280, 5300, 5320, 5745, 5765, 5785, 5805]
# Busy and active milliseconds added during the scan.
DELTA = {5180: (2000, 800), 5200: (100, 50), 5220: (100, 30), 5240: (100, 40),
         5260: (100, 10), 5280: (100, 10), 5300: (100, 10), 5320: (100, 10),
         5745: (100, 5), 5765: (100, 5), 5785: (100, 5), 5805: (100, 5)}

MOCK = """
const C = { NL80211_CMD_GET_INTERFACE:5, NLM_F_DUMP:768, NL80211_IFTYPE_AP:3, NL80211_CMD_GET_SURVEY:50,
    NL80211_CMD_GET_WIPHY:1, NL80211_CMD_GET_REG:31, NL80211_CMD_TRIGGER_SCAN:33,
    NL80211_CMD_NEW_SCAN_RESULTS:34, NL80211_CMD_SCAN_ABORTED:35, NL80211_CMD_GET_SCAN:32 };
let scanned = false;
const freqs = @FREQS@, delta = @DELTA@;
return {
    const: C,
    error: () => null,
    waitfor: (cmds, ms) => ({ cmd:C.NL80211_CMD_NEW_SCAN_RESULTS, msg:{} }),
    request: function(cmd, flags, a) {
        if (cmd == C.NL80211_CMD_GET_INTERFACE) return [
            { ifname:'phy1-ap0', iftype:3, wiphy:1, wiphy_freq:5180, channel_width:3,
              center_freq1:5210, mac:'02:00:00:00:00:BB' },
            { ifname:'phy0-ap0', iftype:3, wiphy:0, wiphy_freq:2412, channel_width:1,
              center_freq1:2412, mac:'02:00:00:00:00:AA' },
            { ifname:'wlan0', iftype:2, wiphy:1, wiphy_freq:5180 }];
        if (cmd == C.NL80211_CMD_GET_WIPHY)
            return { wiphy_bands:[null, { freqs:map(freqs, f => f >= 5260 && f <= 5320 ?
                { freq:f, radar:true, no_ir:true } : { freq:f }) }] };
        if (cmd == C.NL80211_CMD_GET_REG) return { reg_alpha2:'IE' };
        if (cmd == C.NL80211_CMD_TRIGGER_SCAN) {
            if (a.scan_flags != 4 || a.dev != 'phy1-ap0') die('bad scan');
            scanned = true;
            return true;
        }
        if (cmd == C.NL80211_CMD_GET_SURVEY)
            return map(freqs, f => ({ survey_info:{ frequency:f,
                time:1000 + (scanned ? delta[f][0] : 0), busy:400 + (scanned ? delta[f][1] : 0) } }));
        if (cmd == C.NL80211_CMD_GET_SCAN) return scanned ? @SCAN@ : [];
        return null;
    }
};
"""


class Radio(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = Path(tmp.name)
        mocks = self.d / 'mocks'
        mocks.mkdir()
        (mocks / 'nl80211.uc').write_text(MOCK.replace('@FREQS@', json.dumps(FREQS))
                                          .replace('@DELTA@', json.dumps({str(k): v for k, v in DELTA.items()}))
                                          .replace('@SCAN@', json.dumps(SCAN)))
        self.run_dir = self.d / 'run'
        self.script = self.d / 'mesh-radio'
        self.script.write_text(RADIO.read_text().replace('/var/run/mesh-radio/', str(self.run_dir) + '/'))
        self.cmd = [UC, '-L', str(mocks / '*.uc')]
        if os.getenv('UCLIB'):
            self.cmd += ['-L', str(Path(os.environ['UCLIB']) / '*.so')]

    def radio(self, *args, status=0):
        r = subprocess.run(self.cmd + [str(self.script), *args], capture_output=True, text=True,
                           timeout=20, env=dict(os.environ, POSIXLY_CORRECT='1'))
        self.assertEqual(r.returncode, status, r.stderr)
        return r

    def test_requires_consent(self):
        r = self.radio('survey', 'phy1-ap0', status=1)
        self.assertIn('--yes', r.stderr)
        self.assertFalse(self.run_dir.exists())
        self.radio('survey', 'wlan0', '--yes', status=1)
        self.radio('survey', '../x', '--yes', status=2)
        self.assertIn('phy1-ap0', self.radio('list').stdout)

    def survey(self):
        out = json.loads(self.radio('survey', 'phy1-ap0', '--yes').stdout)
        self.assertEqual(json.loads((self.run_dir / 'phy1-ap0.json').read_text()), out)
        return out

    def test_survey(self):
        s = self.survey()
        self.assertEqual((s['dev'], s['country'], s['primary'], s['width']), ('phy1-ap0', 'IE', 5180, 80))
        self.assertNotIn('bssid', json.dumps(s))
        # Own BSS, stale, other-band and duplicate SSIDs removed.
        self.assertEqual(s['neighbors'], [dict(primary=5180, center=5210, width=80, dbm=-55),
                                          dict(primary=5745, center=5745, width=20, dbm=-85)])
        blocks = {c['center']: c for c in s['channels']}
        self.assertEqual(sorted(blocks), [5210, 5290, 5775])
        self.assertEqual(blocks[5210], dict(primary=5180, center=5210, width=80, busy=50.0,
                                            allowed=True, dfs=False))
        self.assertTrue(blocks[5290]['dfs'])
        self.assertEqual(blocks[5775]['busy'], 5.0)

    def rank(self, survey, nodes):
        src = VIEW.read_text()
        fn = src[src.index('function rankSurvey'):src.index('function showSurvey')]
        js = fn + '\nconsole.log(JSON.stringify(rankSurvey(%s, %s, %d)));' % (
            json.dumps(survey), json.dumps(nodes), int(time.time()))
        return json.loads(subprocess.check_output(['node', '-e', js], text=True))

    @unittest.skipUnless(shutil.which('node'), 'requires node for the LuCI ranking')
    def test_luci_ranking(self):
        s = dict(self.survey(), node='hall')
        nodes = [dict(id='hall', radios=[dict(dev='phy1-ap0', devices=['phy1-ap0', 'phy1-ap1'],
                                              frequency_mhz=5180)])]
        result = self.rank(s, nodes)
        self.assertTrue(result['change'])
        self.assertEqual(result['choice'], 5745)
        # Two other blocks with equal cost hold the current channel.
        tie = dict(s, channels=s['channels'] + [dict(primary=5500, center=5530, width=80, busy=5.0,
                                                     allowed=True, dfs=False)], neighbors=[])
        tie['channels'][-2]['busy'] = 5.0
        self.assertFalse(self.rank(tie, nodes)['change'])

    def test_agent_v4_and_controller(self):
        s = self.survey()
        # The agent stream picks up the survey for a matching interface.
        mocks = ROOT / 'tests/mocks'
        agent = self.d / 'agent'
        fs_mock = (mocks / 'fs.uc').read_text()
        mockdir = self.d / 'agentmocks'
        mockdir.mkdir()
        for f in ('ubus.uc', 'nl80211.uc'):
            shutil.copy(mocks / f, mockdir / f)
        survey_text = json.dumps(dict(s, extra='ignored'))
        (mockdir / 'fs.uc').write_text(fs_mock.replace(
            "lsdir: (path) =>", "lsdir: (path) => path == '/var/run/mesh-radio/' ? ['phy1-ap0.json','x.txt'] :")
            .replace("readfile: (path) => values[path]",
                     "readfile: (path) => path == '/var/run/mesh-radio/phy1-ap0.json' ? SURVEY : values[path]")
            .replace('const values', 'const SURVEY = %s;\nconst values' % json.dumps(survey_text)))
        agent.write_text(AGENT.read_text().replace('sleep(5000)', 'exit(0)'))
        cmd = [UC, '-L', str(mockdir / '*.uc')]
        if os.getenv('UCLIB'):
            cmd += ['-L', str(Path(os.environ['UCLIB']) / '*.so')]
        out = subprocess.run(cmd + [str(agent), 'hall', 'stream'], capture_output=True, text=True, timeout=10)
        event = json.loads(out.stdout)
        self.assertEqual(event['v'], 4, out.stderr)
        rf = event['data']['rf'][0]
        self.assertNotIn('extra', rf)
        self.assertEqual(rf['neighbors'], s['neighbors'])
        self.assertLessEqual(rf['age_s'], 5)
        self.assertIsNone(event['data']['roam'])
        # The controller accepts it and rejects malformed survey fields.
        event.update(seq=1000, age_ms=0)
        ok = invoke('mesh-controller', data=json.dumps(event) + '\n')
        self.assertEqual(ok.returncode, 0, ok.stderr)
        for change in (dict(width=30), dict(country='ie'), dict(dev='phy9-ap0'),
                       dict(channels=[dict(s['channels'][0], busy=101)]),
                       dict(neighbors=[dict(s['neighbors'][0], dbm=5)])):
            bad = json.loads(json.dumps(event))
            bad['data']['rf'][0].update(change)
            self.assertEqual(invoke('mesh-controller', data=json.dumps(bad) + '\n').returncode, 1, change)

    def test_agent_without_survey_unchanged(self):
        r = invoke('mesh-agent', 'hall', mocks=True)
        event = json.loads(r.stdout)
        event.update(seq=1000, age_ms=0)
        self.assertEqual(event, sample())


if __name__ == '__main__':
    unittest.main()
