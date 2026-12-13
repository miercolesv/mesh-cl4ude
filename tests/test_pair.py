"""Run actual pairing over loopback, with disposable keys and test LAN addresses."""
import hashlib
import hmac
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import unittest

from test_sync import UC, SRC

PAIR = SRC.with_name('pair.uc')
MODS = 'require("digest");require("socket");require("uci");'


@unittest.skipUnless(subprocess.run(UC + ['-e', MODS],capture_output=True).returncode == 0,
                     'requires OpenWrt digest, socket and uci modules')
class Pair(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        d = self.d = Path(temp.name)
        (d/'run').mkdir()
        (d/'delta').mkdir()
        (d/'meshsync').write_text("config sync 'local'\n option id 'attic'\n list target 'main'\n")
        (d/'wireless').write_text("""config wifi-iface 'main'
 option mode 'ap'
 option device 'radio0'
 option ssid 'Baseline'
 option encryption 'psk2'
 option key 'unchanged'
""")
        (d/'authorized_keys').write_text('# unrelated admin\n')
        # Exercise real Ed25519 public keys. No private key leaves the tempdir.
        for key in ['monitor','sync','host']:
            subprocess.run(['ssh-keygen','-q','-t','ed25519','-N','','-f',str(d/key)],check=True)
        helper = d/'pub'
        helper.write_text('#!/bin/sh\ncat "$3.pub"\n')
        helper.chmod(0o700)
        with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as sock:
            sock.bind(('127.0.0.1',0))
            port = sock.getsockname()[1]
        (d/'pair.uc').write_text(PAIR.read_text()
            .replace('45791;',f'{port};')
            .replace('/usr/bin/dropbearkey',str(helper))
            .replace('/etc/dropbear/dropbear_ed25519_host_key',str(d/'host'))
            .replace('/etc/dropbear/',str(d)+'/')
            .replace('/root/.ssh',str(d))
            .replace('/etc/meshmon.key',str(d/'monitor'))
            .replace('/etc/mesh-sync/key',str(d/'sync')))
        (d/'ubus.uc').write_text("""return {connect:()=>({call:()=>({up:true,device:'lo',
            'ipv4-address':[{address:ARGV[0]==='pair'?'127.0.0.2':'127.0.0.1',mask:8}]})})};""")
        # Call the same code and locks the service uses, preserving exception locations in tests.
        source = (SRC.read_text().replace('/usr/share/mesh-sync/',str(d)+'/')
            .replace('/var/run/mesh-sync/',str(d/'run')+'/')
            .replace('uci.cursor()',f"uci.cursor('{d}','{d}/delta')")
            .replace("if (cmd === 'pair') {","""if (cmd === 'approve') {
        pairing().pair({id:'attic',host:'127.0.0.2'},json(fs.stdin.read(4096)));
        exit(0);
    }
    if (cmd === 'pair') {""")
            .replace("ensure(cfg.controller == '1','controller-only');\n        pairing().listen();",
                     "cfg.id='flint'; pairing().listen();")
            .replace('warn(reason +', 'warn(e.stacktrace,reason +'))
        (d/'service').write_text(source)
        self.cmd = UC[:1]+['-L',str(d/'*.uc')]+UC[1:]+[str(d/'service')]

    def process(self,op):
        p = subprocess.Popen(self.cmd+[op],text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
        def stop():
            if p.poll() is None:
                p.terminate()
            p.communicate(timeout=3)
        self.addCleanup(stop)
        return p

    def begin(self):
        d = self.d
        self.window = d/'run/window'
        self.window.write_text(json.dumps(dict(token='test',until=int(time.monotonic())+60)))
        self.listener = self.process('discovery-loop')
        time.sleep(.15)
        self.ap = self.process('pair')
        self.ap.stdout.readline()
        line = self.ap.stdout.readline()
        if not line:
            self.fail(self.ap.communicate(timeout=1))
        self.code = line.strip().split()[-1]
        for _ in range(100):
            if self.listener.poll() is not None:
                self.fail(self.listener.communicate())
            if (d/'run/offers').exists():
                self.offer = json.loads((d/'run/offers').read_text())['items'][0]
                break
            time.sleep(.05)
        else:
            self.fail('no offer')
        self.assertNotIn(self.code,json.dumps(self.offer))
        self.assertEqual(self.offer['host'],'127.0.0.2')
        msg = 'mesh1 {session} {id} {host} {key}'.format(**self.offer)
        proof = hmac.new(self.code.encode(),msg.encode(),hashlib.sha256).hexdigest()
        self.assertEqual(proof,self.offer['proof'])

    def approve(self,code,err=None):
        p = subprocess.run(self.cmd+['approve'],input=json.dumps(dict(
            session=self.offer['session'], code=code)),capture_output=True,text=True,timeout=6)
        self.assertEqual(p.returncode,1 if err else 0,p.stderr)
        self.assertNotIn(code,p.stdout+p.stderr)
        if err:
            self.assertIn(err,p.stderr)
            self.assertEqual((self.d/'authorized_keys').read_text(),'# unrelated admin\n')

    def test_exchange(self):
        self.begin()
        self.approve('0'*32,'check-pairing-code')
        self.approve(self.code)
        self.assertIn('Restricted keys installed',self.ap.communicate(timeout=3)[0])
        auth = (self.d/'authorized_keys').read_text()
        self.assertTrue(auth.startswith('# unrelated admin\n'))
        self.assertEqual(auth.count('no-port-forwarding'),2)
        self.assertIn('command="/usr/bin/mesh-agent attic stream"',auth)
        self.assertIn('command="/usr/bin/mesh-sync receive"',auth)
        self.assertIn('127.0.0.2 ssh-ed25519 '+self.offer['key'],(self.d/'known_hosts').read_text())
        self.assertFalse(self.window.exists())
        self.assertIn('unchanged',(self.d/'wireless').read_text())
        self.assertEqual((self.d/'authorized_keys').stat().st_mode & 0o777,0o600)

    def test_conflict_and_expiry(self):
        self.begin()
        (self.d/'known_hosts').write_text('127.0.0.2 ssh-ed25519 WRONG\n')
        self.approve(self.code,'host-key-conflict')
        self.window.unlink()
        self.approve(self.code,'open-discovery')

    def test_expired_advertisement(self):
        self.begin()
        self.listener.terminate()
        self.listener.wait(timeout=2)
        (self.d/'run/offers').write_text(json.dumps(dict(token='test',items=[dict(self.offer,seen=0)])))
        self.approve(self.code,'offer-expired')
        self.assertFalse((self.d/'known_hosts').exists())

    def test_no_acknowledgement_never_pins(self):
        self.begin()
        self.ap.terminate()
        self.ap.wait(timeout=2)
        self.approve(self.code,'no-pairing-ack')
        self.assertFalse((self.d/'known_hosts').exists())
        self.approve(self.code,'open-discovery')
