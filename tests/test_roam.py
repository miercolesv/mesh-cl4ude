"""Deterministic, synthetic shadow-policy traces with no network or radio access."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from test_observer import ROOT, sample, invoke

A, B, C = ['02:00:00:00:ab:0' + str(i) for i in range(3)]
MAC = '02:00:00:00:00:ff'
SCRIPT = ROOT / 'packages/mesh-controller/files/mesh-roam'


def frame(i, serving=A, signal=-78, gain=10, age=100, code=None, transfer=100):
    now = 100 + i * 5
    nodes = {}
    for j, (name, bssid) in enumerate(zip(['flint', 'hall', 'floor1'], [A, B, C])):
        reports = [dict(bssid=A, age=age, rcpi=66), dict(bssid=B, age=age, rcpi=66+gain*2)]
        obs = dict(capable=True, reports=reports, code=code, age=100 if code is not None else None,
                   state='IDLE')
        c = dict(mac=MAC, signal=signal, tx=transfer*i, rx=10, obs=obs)
        b = dict(bssid=bssid, freq=5180, busy=25, clients=[c] if serving == bssid else [])
        nodes[name] = dict(id=name, local=j == 0, parent='flint', up=True, ready=True,
                           seen=now, seq=now*1000, available=True, radios=[b])
    return dict(now=now, revision=1, nodes=nodes)


def replay(*frames):
    cmd = [os.getenv('UCODE', 'ucode')]
    if os.getenv('UCLIB'):
        cmd += ['-L', os.environ['UCLIB'] + '/*.so']
    r = subprocess.run(cmd + [SCRIPT, 'replay'], input=''.join(json.dumps(f)+'\n' for f in frames),
                       text=True, capture_output=True, timeout=5)
    assert r.returncode == 0, r.stderr
    return list(map(json.loads, r.stdout.splitlines()))


class Roam(unittest.TestCase):
    def test_gain_and_cooldown(self):
        rows = replay(*[frame(i) for i in range(3)], frame(3, B), frame(4), frame(5))
        self.assertEqual([x['clients'][0]['reason'] for x in rows[:3]], ['sampling']*2+['would suggest'])
        self.assertEqual(rows[2]['clients'][0]['gain'], 10)
        self.assertEqual(rows[3]['history'][-1]['kind'], 'suggested target authorized')
        self.assertEqual(rows[4]['history'][-1]['kind'], 'returned within 60s')
        self.assertEqual(rows[-1]['clients'][0]['reason'], 'move cooldown')

    def test_active_queues_one_request(self):
        with tempfile.TemporaryDirectory() as tmp:
            queue = Path(tmp) / 'steer'
            script = Path(tmp) / 'roam'
            script.write_text(SCRIPT.read_text().replace("let live = false, steering = 'shadow';",
                                                         "let live = true, steering = 'active';")
                              .replace('/var/run/mesh-sync/steer', str(queue)))
            cmd = [os.getenv('UCODE', 'ucode')]
            if os.getenv('UCLIB'):
                cmd += ['-L', os.environ['UCLIB'] + '/*.so']
            frames = [frame(i) for i in range(3)]
            r = subprocess.run(cmd + [script, 'replay'], input=''.join(json.dumps(f) + '\n' for f in frames),
                               text=True, capture_output=True, timeout=5)
            rows = list(map(json.loads, r.stdout.splitlines()))
            self.assertEqual(rows[-1]['mode'], 'active')
            self.assertEqual(rows[-1]['history'][-1]['kind'], 'transition requested')
            expected = {'at': 110, 'revision': 1, 'mac': MAC, 'src': A, 'dst': B, 'from': 'flint', 'to': 'hall'}
            self.assertEqual(json.loads(queue.read_text()), expected)
        # Shadow replay never writes the queue.
        self.assertEqual(replay(*frames)[-1]['mode'], 'shadow')

    def test_holds(self):
        for kwargs, expected in [
                (dict(signal=-65), 'stable'), (dict(gain=5), 'gain below 6 dB'),
                (dict(age=11000), 'need fresh paired reports'),
                (dict(transfer=5000000), 'busy transfer')]:
            row = replay(*[frame(i, **kwargs) for i in range(4)])[-1]
            self.assertEqual(row['clients'][0]['reason'], expected)
        for key in ['up', 'ready', 'maintenance', 'band', 'cycle']:
            f = frame(2)
            n = f['nodes']['hall']
            if key == 'band':
                n['radios'][0]['freq'] = 2412
            elif key == 'cycle':
                n['parent'] = 'hall'
            else:
                n[key] = key == 'maintenance'
            row = replay(frame(0), frame(1), f)[-1]
            self.assertEqual(row['clients'][0]['reason'], 'need fresh paired reports')

    def test_no_recount_and_profile_reset(self):
        f = frame(3)
        f['revision'] = 2
        rows = replay(frame(0), frame(0), frame(1), frame(2, age=5100), f)
        self.assertFalse(any(x['history'] for x in rows))
        self.assertEqual(rows[-1]['clients'][0]['reason'], 'sampling')

    def test_response_and_silence(self):
        rows = replay(frame(0), frame(1), frame(2), frame(3, code=7), frame(4))
        self.assertEqual(rows[-1]['clients'][0]['reason'], 'refusal backoff')
        self.assertIn('refused', rows[-1]['history'][-1]['kind'])
        rows = replay(*[frame(i, code=0 if i == 2 else None) for i in range(6)])
        self.assertIn('accepted without observed move', [h['kind'] for h in rows[-1]['history']])
        rows = replay(*[frame(i) for i in range(6)])
        self.assertEqual(rows[-1]['history'][-1]['kind'], 'no move observed')

    def test_lower_utilization_tie(self):
        frames = [frame(i) for i in range(3)]
        for f in frames:
            f['nodes']['floor1']['radios'][0]['busy'] = 10
            f['nodes']['flint']['radios'][0]['clients'][0]['obs']['reports'].append(
                dict(bssid=C, age=100, rcpi=86))
        self.assertEqual(replay(*frames)[-1]['clients'][0]['to'], 'floor1')

    def test_v2_contract(self):
        s = sample()
        s['v'] = 2
        b = s['data']['bss'][1]
        r = s['data']['roam'] = dict(available=True, radios=[
            dict(bssid=b['bssid'], encryption='psk2+ccmp')], stations=[])
        obs = frame(1)['nodes']['flint']['radios'][0]['clients'][0]['obs']
        r['stations'].append(dict(obs, mac=MAC, bssid=b['bssid']))
        self.assertEqual(invoke('mesh-controller', data=json.dumps(s)).returncode, 0)
        obs['reports'][0]['rcpi'] = 255
        self.assertEqual(invoke('mesh-controller', data=json.dumps(s)).returncode, 1)

    def test_agent_to_live_decision(self):
        from test_live import MOCKS, AGENT, WORKER, command, frame as padded
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            for mod in ['fs.uc', 'nl80211.uc']:
                (d / mod).write_text((MOCKS / mod).read_text())
            (d / 'uci.uc').write_text("""return {cursor:()=>({
              get:(file, section, key)=>file==='meshsync'?['main']:'psk2'
            })};""")
            extra = """
        if (obj == 'network.wireless') return {radio1:{up:true,
            interfaces:[{section:'main',ifname:'phy1-ap0'},{section:'other',ifname:'phy0-ap0'}]}};
        if (obj == 'usteer' && method == 'local_info')
            return {serving:{bssid:'02:00:00:00:00:BB'}};
        if (obj == 'usteer' && method == 'remote_info')
            return {other:{bssid:'02:00:00:00:ab:01'}};
        if (obj == 'usteer' && method == 'connected_clients')
            return {serving:{'02:00:00:00:01:0C':{
                'bss-transition-management':true,'bss-transition-response':{age:0,'status-code':0},
                'roam-state-machine':{state:'ROAM_TRIGGER_IDLE'},
                measurements:[{node:'serving',age:100,rcpi:64},{node:'other',age:100,rcpi:84}]
            }}};
"""
            ubus = (MOCKS / 'ubus.uc').read_text().replace("if (obj == 'system'", extra+"if (obj == 'system'")
            (d / 'ubus.uc').write_text(ubus)
            agent = d / 'agent'
            agent.write_text(AGENT.read_text().replace('sleep(5000)', 'break'))
            args = command(agent, 'flint', 'stream')
            args[2] = str(d / '*.uc')
            e = json.loads(subprocess.check_output(args))
            self.assertEqual(e['v'], 2)
            self.assertEqual(len(e['data']['roam']['radios']), 1)
            station = e['data']['roam']['stations'][0]
            self.assertIsNone(station['code'])
            self.assertEqual(station['reports'][1]['bssid'], B)
            worker = d / 'worker'
            code = WORKER.read_text().replace('/var/run/meshmon', tmp).replace(
                '/etc/mesh-sync/desired.json', str(d / 'desired'))
            worker.write_text(code.split("let command = '/usr/bin/mesh-agent")[0]+'consume(fs.stdin);')
            (d / 'desired').write_text(json.dumps(dict(revision=1, profile=dict(ssid='Lab A',encryption='psk2'))))
            args = command(worker, 'watch', 'flint', 'local')
            del args[1:3]
            frames = []
            for i in range(3):
                e['seq'] = (100+i*5)*1000
                e['data']['bss'][1]['clients'][0]['signal_dbm'] = -80
                subprocess.run(args, input=padded(e), check=True)
                cache = json.loads((d / 'flint.json').read_text())
                self.assertNotIn('Lab A', json.dumps(cache))
                f = frame(i)
                f['nodes']['flint'].update(cache['roam'])
                frames.append(f)
            self.assertEqual(replay(*frames)[-1]['clients'][0]['reason'], 'would suggest')

    def test_strict_freshness_and_ambiguity(self):
        f = frame(2)
        f['now'] += 11
        rows = replay(frame(0), frame(1), frame(2), f)
        self.assertEqual(rows[-1]['clients'][0]['reason'], 'reports expired')
        f = frame(2)
        f['nodes']['hall']['radios'][0]['clients'] = f['nodes']['flint']['radios'][0]['clients']
        rows = replay(frame(0), frame(1), f, frame(3))
        self.assertFalse(rows[-2]['clients'])
        self.assertEqual(rows[-1]['clients'][0]['reason'], 'sampling')

    def test_load_and_capability(self):
        frames = [frame(i, signal=-60) for i in range(4)]
        for f in frames:
            f['nodes']['flint']['radios'][0]['busy'] = 85
        self.assertEqual(replay(*frames)[-1]['clients'][0]['reason'], 'would suggest')
        frames[-1]['nodes']['flint']['radios'][0]['clients'][0]['obs']['capable'] = False
        self.assertEqual(replay(*frames)[-1]['clients'][0]['reason'], 'BTM unavailable')
        frames[-1]['nodes']['flint']['radios'][0]['busy'] = None
        self.assertEqual(replay(*frames)[-1]['clients'][0]['reason'], 'stable')

    def test_live_reader_and_m3000(self):
        from test_live import command
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            (d / 'sync').mkdir()
            script = d / 'roam'
            script.write_text(SCRIPT.read_text().replace('/var/run/meshmon/', tmp+'/')
                              .replace('/var/run/mesh-sync/', tmp+'/sync/')
                              .replace('/etc/mesh-sync/', tmp+'/')
                              .replace('clock(true)[0]', '100'))
            (d / 'uci.uc').write_text("""return {cursor:()=>({
                get:()=>null,
                foreach:function(file, kind, cb) {
                    cb({'.name':'flint',host:'local'});
                    cb({'.name':'hall',host:'hall.lan',sync:'1',port:'wan',parent:'flint'});
                }
            })};""")
            (d / 'desired.json').write_text('{"revision":1}')
            for name in ['hall','flint']:
                (d / 'sync' / (name+'.json')).write_text('{"revision":1,"state":"verified","at":95}')
                s = dict(board='cudy,m3000-v2-yt8821-ubootmod', seen=98,
                         links=[dict(dev='eth0', carrier=True, speed_mbps=100)],
                         roam=dict(revision=1, seq=1234, available=True, radios=[]))
                (d / (name+'.json')).write_text(json.dumps(s))
            args = command(script, 'sample')
            args[2] = str(d / '*.uc')

            def read():
                return replay(json.loads(subprocess.check_output(args)))[0]

            self.assertEqual(read()['excluded'], [])
            s['links'][0]['carrier'] = False
            (d / 'hall.json').write_text(json.dumps(s))
            self.assertEqual(read()['excluded'], ['hall'])
            s['links'][0]['carrier'] = True
            s['seen'] = 85
            (d / 'hall.json').write_text(json.dumps(s))
            self.assertEqual(read()['excluded'], ['hall'])
            (d / 'desired.json').write_text('{"revision":2}')
            self.assertEqual(set(read()['excluded']), {'flint','hall'})

    def test_exact_dialog_replay(self):
        start = frame(0)
        start['events'] = [dict(kind='request', token=7, source=A, target=B, mac=MAC)]
        move = frame(1, B)
        move['now'] = 103
        ack = frame(1, B)
        ack['events'] = [dict(kind='response', token=7, source=A, code=0, mac=MAC)]
        outcomes = replay(start, move, ack)[-1]['history']
        self.assertEqual([x['kind'] for x in outcomes][-2:], ['trace target authorized', 'trace accepted'])
        ack['events'][0]['token'] = 8
        self.assertEqual(replay(start, ack, frame(2, B))[-1]['history'][-1]['kind'], 'trace no response')
