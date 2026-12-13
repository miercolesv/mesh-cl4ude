"""Simulate Linux forwarding records and the two proposed attic paths."""
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

from test_live import command, AGENT, UI
from test_sync import UC
from test_observer import invoke, sample


class Topology(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = Path(tmp.name)
        self.code = self.d/'paths'
        self.code.write_text((UI/'meshmon').read_text().split('function status()')[0] + """
let nodes=json(ARGV[0]);
paths(nodes,json(ARGV[1]),'flint');
print(sprintf('%J',nodes));
""")
        self.mac = {n:f'02:00:00:00:00:0{i}' for i,n in enumerate(['flint','hall','floor1','attic'])}
        self.config = [dict(id=n, parent='floor1' if n=='attic' else 'flint') for n in self.mac]

    def infer(self, **links):
        bridges = {n:dict(mac=self.mac[n],learned=[
            dict(mac=self.mac[peer],port=port) for peer,port in peers.items()
        ]) for n,peers in links.items()}
        result = json.loads(subprocess.check_output(command(self.code,json.dumps(self.config),json.dumps(bridges))))
        return {n['id']:n.get('observed') for n in result}

    def test_cascade(self):
        paths = self.infer(flint=dict(hall='lan1',floor1='lan2',attic='lan2'),
                           hall=dict(flint='eth0'),floor1=dict(flint='wan',attic='lan1'),
                           attic=dict(flint='wan',floor1='wan'))
        self.assertEqual(paths['floor1']['parent'],'flint')
        self.assertEqual(paths['hall']['port'],'eth0')
        self.assertEqual(paths['attic'],dict(state='inferred',parent='floor1',port='wan',
                                            parent_port='lan1',mismatch=False))

    def test_rewire(self):
        paths = self.infer(flint=dict(floor1='lan2',attic='wan'), floor1=dict(flint='wan'),
                           attic=dict(flint='wan'))
        self.assertEqual(paths['attic']['parent'],'flint')
        self.assertTrue(paths['attic']['mismatch'])
        self.assertEqual(paths['hall']['state'],'unknown')

    def test_unmanaged_switch_and_lost_peer(self):
        paths = self.infer(flint=dict(floor1='lan2',attic='lan2'),floor1=dict(flint='wan',attic='wan'),
                           attic=dict(flint='wan',floor1='wan'))
        self.assertEqual(paths['attic']['state'],'ambiguous')
        self.assertEqual(paths['floor1']['state'],'ambiguous')
        paths = self.infer(flint=dict(attic='lan2'),attic=dict(flint='wan'))
        self.assertEqual(paths['attic']['state'],'ambiguous')

    def test_fdb_decoder_and_schema(self):
        base = self.d/'br-lan'
        (base/'brif/wan').mkdir(parents=True)
        (base/'address').write_text(self.mac['floor1'])
        (base/'brif/wan/port_no').write_text('0x101\n')
        def record(num,local=0,age=10,port=1):
            return struct.pack('<6sBBIB3x',bytes([2,0,0,0,0,num]),port,local,age,1)
        (base/'brforward').write_bytes(record(0)+record(1,1)+record(3,age=2500)+record(4,port=2))
        script = self.d/'wired'
        source = AGENT.read_text().split('function wired')[1].split('function snapshot')[0]
        script.write_text("const fs=require('fs'); function wired"+source.replace('/sys/class/net/',str(self.d)+'/')+
                          "print(sprintf('%J', wired(()=>({device:'br-lan'}),[{dev:'wan',carrier:true}])));")
        result = json.loads(subprocess.check_output(UC + [script]))
        self.assertEqual(result,dict(mac=self.mac['floor1'],learned=[dict(mac=self.mac['flint'],port='wan')]))
        x = sample()
        x.update(v=3)
        x['data'].update(bridge=result,roam=None,links=[dict(dev='wan',carrier=True,speed_mbps=1000,duplex='full')])
        self.assertEqual(invoke('mesh-controller',data=json.dumps(x)).returncode,0)
        result['learned'][0]['port']='bad'
        self.assertEqual(invoke('mesh-controller',data=json.dumps(x)).returncode,1)
