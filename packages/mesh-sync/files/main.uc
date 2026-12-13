'use strict';
// All durable state and transport files are created under umask 077 by mesh-sync.
const fs = require('fs'), uci = require('uci');
const root = '/etc/mesh-sync/', run = '/var/run/mesh-sync/';
const wireless = '/etc/config/wireless';
let cmd = ARGV[0], job = null;
const cfg = uci.cursor().get_all('meshsync', 'local');
const boot = trim(fs.readfile('/proc/sys/kernel/random/boot_id') || '');
const idRE = /^[a-zA-Z0-9][a-zA-Z0-9_]{0,31}$/;
const fields = ['ssid', 'encryption', 'key'];
let reason = 'internal-error', lock;
function ensure(ok, why) {
    if (!ok) { reason = why; die(why); }
}
function now() { return clock(true)[0]; }
function uuid() { return trim(fs.readfile('/proc/sys/kernel/random/uuid')); }
function encode(x) { return sprintf('%J', x); }
function read(path) {
    if (!fs.stat(path)) return null;
    let data = json(fs.readfile(path));
    ensure(type(data) == 'object', 'invalid-state');
    return data;
}
function write(path, data) {
    ensure(fs.writefile(path + '.new', data) == length(data) &&
        fs.chmod(path + '.new', 0600) && fs.rename(path + '.new', path), 'write-failed');
}
function save(path, data) { write(path, encode(data)); }
function acquire(name) {
    lock = fs.open(run + name + '.lock', 'a');
    ensure(lock && lock.lock('xn'), 'busy');
}
function valid(s, re) {
    return type(s) == 'string' && !match(s, /[\r\n]/) && match(s, re);
}
function profile(p) {
    ensure(type(p?.ssid) == 'string' && length(p.ssid) >= 1 && length(p.ssid) <= 32 &&
        !match(p.ssid, /[[:cntrl:]]/) && index(p.ssid, chr(0)) < 0, 'invalid-ssid');
    ensure(p.encryption === 'psk2' || p.encryption === 'psk2+ccmp' ||
        p.encryption === 'sae' ||
        p.encryption === 'sae-mixed', 'unsupported-security');
    ensure(valid(p.key, /^[ -~]{8,63}$/) && index(p.key, chr(0)) < 0, 'invalid-passphrase');
    return { ssid:p.ssid, encryption:p.encryption, key:p.key };
}
function equal(a, b) {
    for (let k in fields) if (a[k] !== b[k]) return false;
    return true;
}
function iface(c, name) {
    ensure(valid(name, /^[a-zA-Z0-9_]+$/), 'invalid-section');
    let s = c.get_all('wireless', name);
    ensure(s && !s['.anonymous'] && s['.type'] == 'wifi-iface' && s.mode == 'ap' &&
        s.disabled != '1' && s.device && !s.key1 && !s.sae_password &&
        !s.wpa_psk_file && !s.wpa_psk, 'unsupported-interface');
    return s;
}
function clean(c) {
    ensure(!length(keys(c.changes('wireless') || {})), 'uncommitted-wireless');
}
function inspect(p) {
    let c = uci.cursor(), old = {}, changed = [];
    clean(c);
    ensure(type(cfg.target) == 'array' && length(cfg.target), 'no-targets');
    for (let name in cfg.target) {
        let s = iface(c, name);
        ensure(!exists(old, name), 'duplicate-target');
        old[name] = profile(s);
        if (!equal(old[name], p)) push(changed, name);
    }
    return { old, changed };
}

// Edit an isolated copy with libuci. Never commit unrelated pending deltas.
function stage(values, before) {
    let dir = run + 'stage';
    fs.mkdir(dir, 0700);
    fs.mkdir(dir + '/delta', 0700);
    write(dir + '/wireless', before);
    let c = uci.cursor(dir, dir + '/delta', dir + '/empty');
    for (let name, p in values) {
        let s = iface(c, name);
        for (let k in fields)
            if (s[k] !== p[k]) ensure(c.set('wireless', name, k, p[k]), 'stage-failed');
    }
    ensure(c.commit('wireless'), 'stage-failed');
    let check = uci.cursor(dir, dir + '/delta', dir + '/empty');
    for (let name, p in values) ensure(equal(iface(check, name), p), 'verify-stage');
    let next = fs.readfile(dir + '/wireless');
    ensure(length(next) > 0, 'empty-stage');
    return next;
}
function reload() {
    ensure(system('/bin/ubus call network reload >/dev/null', 10000) == 0, 'reload-failed');
}
function active(p) {
    let bus = require('ubus').connect();
    let radios = bus.call('network.wireless', 'status', {});
    for (let name in cfg.target) {
        let found = false;
        for (let dev, r in radios) {
            if (!r.up || r.pending) continue;
            for (let net in (r.interfaces || [])) {
                if (net.section !== name || !net.ifname) continue;
                let b = bus.call('hostapd.' + net.ifname, 'get_status', {});
                if (b?.status == 'ENABLED' && b.bssid && b.ssid === p.ssid) found = true;
            }
        }
        if (!found) return false;
    }
    return true;
}
const stateFile = root + 'agent.json';
function restore(s) {
    let t = s.pending, current = fs.readfile(wireless);
    ensure(current, 'read-wireless');
    if (current !== t.before) {
        if (current === t.after) write(wireless, t.before);
        else {
            // Preserve independent edits made during the confirmation window.
            let restored = stage(t.old, current);
            ensure(current === fs.readfile(wireless), 'concurrent-edit');
            write(wireless, restored);
        }
    }
    if (t.boot === boot) reload();
    s.failed = t.revision;
    delete s.pending;
    save(stateFile, s);
    return { state:'rolled-back' };
}
function agent(q) {
    acquire('agent');
    if (cmd == 'abort') fs.unlink(run + 'guard');
    let s = read(stateFile) || { revision:0 };
    if (s.pending && (cmd == 'abort' || s.pending.boot !== boot || now() >= s.pending.until))
        return restore(s);
    if (cmd == 'guard' || cmd == 'abort') {
        if (cmd == 'guard') save(run + 'guard', { boot, at:now() });
        return { state:'idle' };
    }
    ensure(q?.v === 1 && q.node === cfg.id && valid(q.epoch, /^[0-9a-f-]{36}$/) &&
        type(q.revision) == 'int' && q.revision > 0, 'invalid-request');
    ensure(!s.epoch || s.epoch === q.epoch, 'epoch-conflict');
    ensure(q.revision >= s.revision && q.revision >= (s.failed || 0), 'older-revision');
    if (q.op == 'confirm') {
        let t = s.pending;
        ensure(t && t.token === q.token && t.revision === q.revision, 'invalid-confirm');
        if (!active(t.profile)) return { state:'starting' };
        ensure(now() < t.until && fs.readfile(wireless) === t.after, 'confirmation-expired');
        save(stateFile, { epoch:q.epoch, revision:t.revision, profile:t.profile });
        return { state:'verified' };
    }
    ensure(!s.pending, 'pending');
    let p = profile(q.profile);
    ensure(q.revision != s.revision || equal(s.profile, p), 'revision-conflict');
    let original = fs.readfile(wireless);
    let plan = inspect(p);
    if (q.op == 'preview') {
        let guard = read(run + 'guard');
        ensure(guard?.boot === boot && now() - guard.at < 10, 'watchdog-required');
        return { state:'ready', targets:keys(plan.old), changed:plan.changed };
    }
    ensure(q.op == 'apply', 'invalid-operation');
    ensure(q.revision !== s.failed, 'rolled-back');
    if (!length(plan.changed)) {
        ensure(active(p), 'inactive');
        if (q.revision != s.revision)
            save(stateFile, { epoch:q.epoch, revision:q.revision, profile:p });
        return { state:'verified' };
    }
    ensure(q.revision > s.revision, 'local-drift');
    let guard = read(run + 'guard');
    ensure(guard?.boot === boot && now() - guard.at < 10, 'watchdog-required');
    let before = fs.readfile(wireless), values = {};
    ensure(before && original === before, 'concurrent-edit');
    for (let name in plan.changed) values[name] = p;
    let after = stage(values, before);
    ensure(before === fs.readfile(wireless), 'concurrent-edit');
    s.epoch = q.epoch;
    clean(uci.cursor());
    s.pending = { revision:q.revision, profile:p, before, after, old:plan.old,
        token:uuid(), boot, until:now() + 90 };
    save(stateFile, s);
    write(wireless, after);
    reload();
    return { state:'applied', token:s.pending.token };
}

const desired = root + 'desired.json', draft = root + 'draft.json';
function peers() {
    let list = [], first;
    ensure(valid(cfg.canary, idRE) && cfg.canary !== cfg.id, 'choose-canary');
    uci.cursor().foreach('meshmon', 'node', function(n) {
        if (n.sync != '1') return;
        let id = n['.name'];
        ensure(valid(id, idRE) && id !== cfg.id && n.host !== 'local' &&
            valid(n.host, /^[a-zA-Z0-9][a-zA-Z0-9.-]{0,252}$/), 'invalid-peer');
        let peer = { id, host:n.host };
        if (id === cfg.canary) first = peer;
        else push(list, peer);
    });
    ensure(first, 'canary-not-enrolled');
    unshift(list, first);
    push(list, { id:cfg.id, host:'local' });
    return list;
}
function request(peer, msg) {
    let path = run + 'request';
    msg.node = peer.id;
    save(path, msg);
    let command = '/usr/bin/mesh-sync receive';
    if (peer.host !== 'local')
        command = '/usr/bin/dbclient -T -K 5 -I 15 -o BatchMode=yes ' +
            '-o StrictHostKeyChecking=yes -o PasswordAuthentication=no ' +
            '-i /etc/mesh-sync/key root@' + peer.host + ' ' + command;
    let pipe = fs.popen('exec ' + command + ' <' + path, 'r');
    let body = pipe && pipe.read(4096);
    let rc = pipe ? pipe.close() : -1;
    fs.unlink(path);
    if (rc || !body) return { state:'offline' };
    try {
        let reply = json(body);
        if (valid(reply.state, /^[a-z-]+$/)) return reply;
    } catch (e) {}
    return { state:'invalid-reply' };
}
function record(peer, revision, result) {
    let status = { revision, state:result.state, at:now() };
    save(run + peer.id + '.json', status);
    if (cmd != 'reconcile') print(peer.id + ' ' + result.state + '\n');
}
function rollout(d, list) {
    let stop = false, complete = true;
    for (let peer in list) {
        if (stop) {
            record(peer, d.revision, { state:'queued' });
            continue;
        }
        let msg = { v:1, epoch:d.epoch, revision:d.revision, op:'apply', profile:d.profile };
        let res = request(peer, msg);
        if (res.state == 'applied' && valid(res.token, /^[0-9a-f-]{36}$/)) {
            record(peer, d.revision, res);
            let ack = { v:1, epoch:d.epoch, revision:d.revision, op:'confirm', token:res.token };
            for (let i = 0; i < 12; i++) {
                sleep(4000);
                res = request(peer, ack);
                if (res.state != 'starting') break;
            }
            if (res.state != 'verified') stop = true;
        }
        record(peer, d.revision, res);
        if (peer.id === cfg.canary && res.state == 'verified' && d.passed !== peer.id) {
            d.passed = peer.id;
            save(desired, d);
        }
        if (res.state != 'verified') {
            complete = false;
            if ((peer.id === cfg.canary && d.passed !== peer.id) || res.state != 'offline') stop = true;
        }
    }
    return { state:complete ? 'verified' : 'incomplete', revision:d.revision };
}
// History contains public profile metadata only. Retain one private rollback profile.
function advance(d, next, action) {
    let history = d.history || [];
    if (!length(history))
        push(history, { revision:d.revision, ssid:d.profile.ssid,
            encryption:d.profile.encryption, action:'baseline' });
    push(history, { revision:d.revision + 1, ssid:next.ssid,
        encryption:next.encryption, action, timestamp:time() });
    if (length(history) > 20) shift(history);
    let updated = { epoch:d.epoch, revision:d.revision + 1,
        previous:d.profile, profile:next, history };
    save(desired, updated);
    fs.unlink(run + 'preview');
    fs.unlink(run + 'review');
    return updated;
}

function checkPeer(peer, d, p) {
    let r = request(peer, { v:1, op:'preview', epoch:d.epoch,
        revision:d.revision + 1, profile:p });
    for (let k in ['targets','changed']) {
        if (r[k] == null) r[k] = [];
        ensure(type(r[k]) == 'array' && length(r[k]) <= 64, 'invalid-reply');
        for (let section in r[k]) ensure(valid(section, /^[a-zA-Z0-9_]+$/), 'invalid-reply');
    }
    return { id:peer.id, state:r.state, targets:r.targets, changed:r.changed };
}

// Enrollment never provisions shell access. The receiver must already trust
// the restricted sync key and the controller must know the SSH host key.
function candidate(data, d) {
    let c = uci.cursor(), id = data.id, host = data.host;
    ensure(d.revision && valid(id, idRE) && id !== cfg.id, 'invalid-node');
    ensure(valid(host, /^[a-zA-Z0-9][a-zA-Z0-9.-]{0,252}$/) && host !== 'local', 'invalid-host');
    ensure(valid(data.parent, idRE) && data.parent !== id &&
        c.get('meshmon', data.parent) == 'node', 'invalid-parent');
    ensure(type(data.label) == 'string' && length(data.label) <= 80 &&
        !match(data.label, /[[:cntrl:]]/), 'invalid-label');
    ensure(data.port === '' || valid(data.port, /^[a-zA-Z0-9_.-]{1,15}$/), 'invalid-port');
    let existing = c.get_all('meshmon', id);
    ensure(!existing || (existing['.type'] == 'node' && existing.host === host &&
        existing.sync != '1'), 'node-conflict');
    let duplicate = false;
    c.foreach('meshmon', 'node', function(n) {
        if (n.host === host && n['.name'] !== id) duplicate = true;
    });
    ensure(!duplicate, 'duplicate-host');
    return { id, host, parent:data.parent, label:data.label || id, port:data.port };
}

function web(d, list) {
    let a = job.action, data = job.data;
    ensure(data.revision === d.revision, 'revision-changed');
    if (a == 'rollback') {
        ensure(d.previous, 'no-previous-profile');
        d = advance(d, d.previous, 'rollback');
        save(draft, d.profile);
        return rollout(d, list);
    }
    let file = run + 'review';
    if (a == 'preview' || a == 'probe') {
        fs.unlink(file);
        let p = d.profile, peer = null, checks = [];
        if (a == 'probe') {
            peer = candidate(data, d);
            // Never disclose the shared credential before explicit enrollment.
            let r = checkPeer(peer, d, { ssid:'mesh-check', encryption:'psk2', key:'probe-only' });
            ensure(r.state == 'ready' && length(r.targets), 'check-pairing');
            push(checks, { id:peer.id, state:r.state, targets:r.targets, changed:[] });
        } else {
            ensure(type(data.key) == 'string', 'invalid-passphrase');
            p = profile({ ssid:data.ssid, encryption:data.encryption,
                key:data.key === '' ? d.profile.key : data.key });
            for (let item in list) {
                let r = checkPeer(item, d, p);
                push(checks, r);
                if (r.state != 'ready' && !(r.state == 'offline' &&
                    item.id !== cfg.canary && item.host !== 'local'))
                    return { state:'preview-blocked', checks };
            }
        }
        let token = uuid();
        save(file, { token, until:now()+300, revision:d.revision, list, peer, profile:p, checks });
        return { state:'review', token, checks, key_changed:p.key !== d.profile.key };
    }
    let review = read(file);
    ensure(review && review.token === data.token && now() < review.until &&
        review.revision === d.revision && encode(review.list) === encode(list), 'preview-required');
    if (a == 'enroll') {
        let peer = candidate(review.peer, d);
        let r = checkPeer(peer, d, { ssid:'mesh-check', encryption:'psk2', key:'probe-only' });
        ensure(r.state == 'ready' && encode(r.targets) === encode(review.checks[0].targets),
            'targets-changed');
        let c = uci.cursor();
        ensure(!length(keys(c.changes('meshmon') || {})), 'pending-config');
        if (!c.get('meshmon', peer.id)) {
            ensure(c.set('meshmon', peer.id, 'node'), 'create-node');
            for (let k in ['host','label','parent','port'])
                if (length(peer[k])) ensure(c.set('meshmon', peer.id, k, peer[k]), 'configure-node');
        }
        ensure(c.set('meshmon', peer.id, 'sync', '1') && c.commit('meshmon'), 'enroll-failed');
        fs.unlink(file);
        ensure(system('/etc/init.d/meshmon reload >/dev/null', 10000) == 0, 'reload-monitor');
        return rollout(d, peers());
    }
    ensure(a == 'publish' && !review.peer, 'preview-required');
    // Recheck target identities before the first write.
    for (let i = 0; i < length(list); i++) {
        let r = checkPeer(list[i], d, review.profile);
        ensure(encode(r) === encode(review.checks[i]), 'targets-changed');
    }
    d = advance(d, review.profile, 'publish');
    save(draft, d.profile);
    return rollout(d, list);
}

function controller() {
    ensure(cfg.controller == '1', 'controller-only');
    acquire('controller');
    let d = read(desired);
    if (cmd == 'save-draft') {
        ensure(d, 'initialize-first');
        let p = profile(read(draft));
        let input = split(fs.stdin.read(4096), '\n');
        for (let i = 0; i < length(fields); i++)
            if (length(input[i] || '')) p[fields[i]] = input[i];
        save(draft, profile(p));
        fs.unlink(run + 'preview');
        return { state:'draft-saved' };
    }
    if (cmd == 'init') {
        ensure(!d && !fs.stat(draft), 'already-initialized');
        let c = uci.cursor();
        clean(c);
        let baseline = profile(iface(c, ARGV[1]));
        ensure(type(cfg.target) == 'array' && index(cfg.target, ARGV[1]) >= 0, 'use-target-section');
        save(draft, baseline);
        save(desired, { epoch:uuid(), revision:0, profile:baseline });
        return { state:'initialized' };
    }
    if (cmd == 'reconcile' && !d?.revision) return { state:'idle' };
    ensure(d, 'initialize-first');
    let list = peers();
    if (job) return web(d, list);
    if (cmd == 'status') {
        for (let peer in list) {
            let item = read(run + peer.id + '.json');
            print(peer.id + ' ' + (item?.revision === d.revision ? item.state : 'queued') + '\n');
        }
        return { state:'desired', revision:d.revision };
    }
    if (cmd == 'preview' || cmd == 'publish') {
        let p = profile(read(draft));
        let proposal = { revision:d.revision + 1, profile:p, peers:list };
        if (cmd == 'preview') {
            fs.unlink(run + 'preview');
            print(encode({ ssid:p.ssid, encryption:p.encryption, key_changed:p.key !== d.profile.key }) + '\n');
            for (let peer in list) {
                let r = request(peer, { v:1, op:'preview', epoch:d.epoch,
                    revision:proposal.revision, profile:p });
                print(peer.id + ' ' + r.state + ' targets=' + encode(r.targets || []) + ' change=' + encode(r.changed || []) + '\n');
                ensure(r.state == 'ready' || (r.state == 'offline' &&
                    peer.id !== cfg.canary && peer.host !== 'local'), 'preview-blocked');
            }
            save(run + 'preview', proposal);
            return { state:'review', revision:proposal.revision };
        }
        ensure(encode(read(run + 'preview')) === encode(proposal), 'preview-required');
        d = advance(d, p, 'publish');
    } else if (cmd == 'rollback') {
        ensure(d.previous, 'no-previous-profile');
        d = advance(d, d.previous, 'rollback');
        save(draft, d.profile);
        fs.unlink(run + 'preview');
    } else ensure(cmd == 'reconcile', 'invalid-command');
    return rollout(d, list);
}

try {
    if (cmd == 'web') {
        job = read(run + 'queue');
        if (!job) exit(0);
        let result;
        try {
            ensure(now() - job.at < 120, 'job-expired');
            result = controller();
        } catch (e) {
            if (reason == 'busy') exit(0);
            result = { state:reason };
        }
        save(run + 'reply', { id:job.id, result });
        fs.unlink(run + 'queue');
        exit(0);
    }
    if (cmd == 'list') {
        uci.cursor().foreach('wireless', 'wifi-iface', function(s) {
            if (s.mode == 'ap') print(encode({ section:s['.name'], anonymous:s['.anonymous'],
                device:s.device, ssid:s.ssid, encryption:s.encryption }) + '\n');
        });
        exit(0);
    }
    ensure(length(boot) && valid(cfg?.id, idRE), 'configure-local-id');
    if (cmd == 'receive') {
        let q = json(fs.stdin.read(4096));
        print(encode(agent(q)) + '\n');
    } else if (cmd == 'guard' || cmd == 'abort') {
        agent(null);
    } else {
        let result = controller();
        if (cmd != 'reconcile') print(encode(result) + '\n');
        if (result.state == 'incomplete') exit(1);
    }
} catch (e) {
    // Never log a thrown exception or return profile material to the caller.
    if (cmd == 'receive') print(encode({ state:reason }) + '\n');
    else {
        if (cmd != 'reconcile') warn(reason + '\n');
        exit(1);
    }
}
