'use strict';
// Temporary IPv4 LAN rendezvous. Advertisements grant no authority. The
// AP operator transfers a random secret via authenticated LuCI, never UDP.
const fs = require('fs'), socket = require('socket'), sha = require('digest').sha256;
const service = 45791;
const pubRE = /^AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+\/]{43}$/;
const uuidRE = /^[0-9a-f]{32}$/;
function raw(hexstr) {
    let out = '';
    for (let i=0; i<length(hexstr); i+=2) out += chr(hex(substr(hexstr,i,2)));
    return out;
}
// HMAC-SHA256 with a fixed 32-byte ASCII key (RFC 2104).
function tag(code, text) {
    let inner = '', outer = '';
    for (let i=0; i<64; i++) {
        let v = i < 32 ? ord(code,i) : 0;
        inner += chr(v ^ 54);
        outer += chr(v ^ 92);
    }
    return sha(outer + raw(sha(inner + text)));
}
function same(x,y) {
    if (type(x) != 'string' || length(x) != length(y)) return false;
    let diff = 0;
    for (let i=0; i<length(y); i++) diff |= ord(x,i) ^ ord(y,i);
    return diff === 0;
}
function nonce() {
    return replace(trim(fs.readfile('/proc/sys/kernel/random/uuid')), /-/g, '');
}
function ipv4(str) {
    let ip = 0, parts = split(str,'.');
    if (length(parts) != 4) return null;
    for (let v in parts) {
        if (!match(v,/^(0|[1-9][0-9]{0,2})$/) || int(v) > 255) return null;
        ip = ip*256 + int(v);
    }
    return ip;
}
function local(net, addr) {
    let ip = ipv4(addr), my = ipv4(net.ip);
    if (ip == null || my === ip || ip < 16777216 || ip >= 3758096384) return false;
    let bits = 32-net.mask, end = (1 << bits)-1;
    return (ip >> bits) === (my >> bits) && (ip & end) && (ip & end) !== end;
}
function receive(s, ms) {
    let poll = socket.poll(ms,[s,socket.POLLIN]);
    if (!(poll?.[0]?.[1] & socket.POLLIN)) return null;
    let addr = {}, buf = s.recv(513,0,addr);
    if (!buf || length(buf)>512 || match(buf,/[^a-zA-Z0-9.\/+ _-]/) || index(buf,chr(0))>=0) return null;
    return { addr, parts:split(buf,' ') };
}

return function(ctx) {
    let ensure = ctx.ensure, write = ctx.write, read = ctx.read, save = ctx.save;
    let run = ctx.run, now = ctx.now, cfg = ctx.cfg;
    let window = run + 'window', cache = run + 'offers';
    function network() {
        let bus = require('ubus').connect();
        let info = bus.call('network.interface.lan','status',{});
        let v4 = info?.['ipv4-address']?.[0];
        ensure(info?.up && match(info.device || '',/^[A-Za-z0-9_.-]{1,15}$/) &&
            v4 && ipv4(v4.address) != null && v4.mask >= 1 && v4.mask <= 30, 'need-lan-ipv4');
        return { dev:info.device, ip:v4.address, mask:v4.mask };
    }
    function open(net, listener) {
        let s = socket.create(socket.AF_INET,socket.SOCK_DGRAM,0);
        ensure(s && s.setopt(socket.SOL_SOCKET,socket.SO_BINDTODEVICE,net.dev) &&
            s.setopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1) &&
            s.bind({ address:listener ? '0.0.0.0' : net.ip, port:listener ? service : 0 }),
            'pair-socket-failed');
        return s;
    }
    function keyfile(path) {
        // Paths are constants. No packet fields are ever passed to a shell.
        let f = fs.popen('/usr/bin/dropbearkey -y -f ' + path + ' 2>/dev/null','r');
        let out = f && f.read(4096);
        ensure(f && !f.close() && out,'missing-ed25519-key');
        for (let line in split(out,'\n')) {
            let k = split(line,' ');
            if (k[0] === 'ssh-ed25519' && match(k[1] || '',pubRE)) return k[1];
        }
        ensure(false,'missing-ed25519-key');
    }
    function existing(path) {
        let st = fs.lstat(path);
        if (!st) return '';
        ensure(st.type === 'file' && st.size < 262144,'check-key-file');
        let body = fs.readfile(path);
        ensure(body != null && length(body) === st.size,'read-keys-failed');
        return body;
    }
    function authorize(mon,sync) {
        let path = '/etc/dropbear/authorized_keys', old = existing(path), body = old;
        let flag = '",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty ssh-ed25519 ';
        let cmds = ['/usr/bin/mesh-agent ' + cfg.id + ' stream','/usr/bin/mesh-sync receive'];
        for (let i=0; i<2; i++) {
            let key = i ? sync : mon, line = 'command="' + cmds[i] + flag + key, found = false;
            for (let prev in split(old,'\n')) {
                if (index(prev,key) < 0 && !match(prev,/^command="\/usr\/bin\/mesh-(agent |sync )/)) continue;
                if (index(prev,key) < 0 && index(prev, i ? 'mesh-sync ' : 'mesh-agent ') < 0) continue;
                ensure(trim(prev) === line,'existing-mesh-key');
                found = true;
            }
            if (!found) body += '\n' + line + '\n';
        }
        ensure(existing(path) === old,'keys-changed');
        if (body !== old) write(path,body);
    }
    function offer() {
        let net = network(), s = open(net,false);
        let host = keyfile('/etc/dropbear/dropbear_ed25519_host_key');
        let secret = nonce(), session = nonce();
        ensure(match(secret,uuidRE) && match(session,uuidRE),'random-failed');
        let hello = join(' ',['mesh1',session,cfg.id,net.ip,host]);
        let msg = hello + ' ' + tag(secret,hello);
        let until = now()+180, next = 0;
        print('Pair ' + cfg.id + ' at ' + net.ip + ' in Mesh Wi-Fi within 180 seconds.\nOne-time code: ' + secret + '\n');
        fs.stdout.flush();
        while (now()<until) {
            if (now() >= next) {
                ensure(s.send(msg,0,{address:'255.255.255.255',port:service}) === length(msg),'broadcast-failed');
                next = now()+3;
            }
            let r = receive(s,500), a = r?.parts;
            if (!r || !local(net,r.addr.address) || length(a)!==6 || a[0]!=='accept' ||
                a[1]!==session || !match(a[2],uuidRE) || !match(a[3],pubRE) ||
                !match(a[4],pubRE) || a[3]===a[4]) continue;
            let challenge = join(' ',slice(a,0,5)) + ' ' + r.addr.address + ' ' + hello;
            if (!same(a[5],tag(secret,challenge))) continue;
            authorize(a[3],a[4]);
            let ack = 'paired ' + tag(secret,'ack ' + challenge);
            for (let i=0; i<3; i++) s.send(ack,0,r.addr);
            print('Restricted keys installed. Review targets in LuCI to finish enrollment.\n');
            return;
        }
        ensure(false,'pairing-expired');
    }
    function listen() {
        gc('start');
        while (true) {
            let w = read(window);
            if (!w || w.until <= now()) { sleep(1000); continue; }
            let net = network(), s = open(net,true), items = [], updated = 0;
            while (now() < w.until && read(window)?.token === w.token) {
                let r = receive(s,500);
                if (!r) continue;
                sleep(25);
                let a = r.parts;
                if (length(a)!==6 || a[0]!=='mesh1' || !match(a[1],uuidRE) ||
                    !match(a[2],ctx.idRE) || a[2]===cfg.id || a[3]!==r.addr.address ||
                    !local(net,a[3]) || !match(a[4],pubRE) || !match(a[5],/^[0-9a-f]{64}$/)) continue;
                items = filter(items,x => x.seen+12>now() && x.session!==a[1]);
                if (length(items)>=16) continue;
                push(items,{ session:a[1], id:a[2], host:a[3], key:a[4], proof:a[5], port:r.addr.port, seen:now() });
                if (now() !== updated) {
                    save(cache,{ token:w.token, items });
                    updated = now();
                }
            }
            s.close();
        }
    }
    function pair(peer, data) {
        let w = read(window), list = read(cache), item;
        ensure(w && w.until > now() && list?.token === w.token,'open-discovery');
        for (let x in list.items)
            if (x.session===data.session && x.id===peer.id && x.host===peer.host && x.seen+12>now()) item=x;
        ensure(item,'offer-expired');
        let hello = join(' ',['mesh1',item.session,item.id,item.host,item.key]);
        let code = data.code;
        ensure(ctx.valid(code,uuidRE) && same(item.proof,tag(code,hello)),'check-pairing-code');
        let net = network();
        ensure(local(net,item.host),'not-on-lan');
        let path = '/root/.ssh/known_hosts';
        fs.mkdir('/root/.ssh',0700);
        let prev = existing(path), pinned = false;
        for (let line in split(prev,'\n')) {
            if (!length(trim(line)) || match(trim(line),/^#/)) continue;
            let parts = split(trim(line),/[ \t]+/);
            ensure(!match(parts[0],/^[|@]|[?*]/),'review-known-hosts');
            let names = split(parts[0],',');
            if (index(names,item.host)>=0 || index(names,'[' + item.host + ']:22')>=0) {
                ensure(parts[1]==='ssh-ed25519' && parts[2]===item.key,'host-key-conflict');
                pinned = true;
            } else ensure(parts[2]!==item.key,'key-already-pinned');
        }
        let mon = keyfile('/etc/meshmon.key'), sync = keyfile('/etc/mesh-sync/key');
        ensure(mon !== sync,'need-separate-keys');
        let request = join(' ',['accept',item.session,nonce(),mon,sync]);
        let challenge = request + ' ' + net.ip + ' ' + hello;
        let msg = request + ' ' + tag(code,challenge), s = open(net,false);
        let expected = tag(code,'ack ' + challenge);
        ensure(fs.unlink(window),'offer-expired');
        s.send(msg,0,{address:item.host,port:item.port});
        for (let i=0; i<8; i++) {
            let r = receive(s,500);
            if (!r || r.addr.address !== item.host || r.addr.port !== item.port ||
                length(r.parts)!==2 || r.parts[0]!=='paired' || !same(r.parts[1],expected)) continue;
            ensure(prev === existing(path),'keys-changed');
            if (!pinned) write(path,prev + '\n' + item.host + ' ssh-ed25519 ' + item.key + '\n');
            return;
        }
        ensure(false,'no-pairing-ack');
    }
    return { offer, listen, pair };
};
