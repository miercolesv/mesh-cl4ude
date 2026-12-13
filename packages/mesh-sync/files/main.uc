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
// M5 isolated trial. Only local root can authorize one exact station and pair.
// No procd job or LuCI action issues a trial. Never alter steering services.
const permit = run + 'trial-permit';
function address(s) {
    return valid(s, /^[0-9a-f][02468ace](:[0-9a-f]{2}){5}$/) && s != '00:00:00:00:00:00';
}
function trialKeys(mac, src, dst) {
    ensure(address(mac) && address(src) && address(dst) && src !== dst &&
        mac !== src && mac !== dst, 'invalid-addresses');
    return { mac, src, dst };
}
function exclusive(bus) {
    let objects = bus.list(), services = bus.call('service','list',{});
    ensure(type(objects) == 'array' && length(objects) && type(services) == 'object' &&
        length(keys(services)), 'ownership-unknown');
    for (let name in objects)
        ensure(!match(lc(name), /^(usteer|dawn)(\.|$)/), 'competing-steering');
    for (let name, s in services)
        if (match(lc(name), /^(usteer|dawn)$/))
            for (let key, proc in (s.instances || {}))
                ensure(proc.running === false, 'competing-steering');
}
function reportOK(hex, dst, channel) {
    return valid(hex, /^[0-9a-fA-F]+$/) && length(hex) >= 26 && length(hex) <= 510 && length(hex) % 2 == 0 &&
        lc(substr(hex, 0, 12)) === replace(dst, /:/g, '') &&
        lc(substr(hex, 22, 2)) === sprintf('%02x', channel);
}
function trialRadio(bus, q, profile) {
    let selected, attached = [], wanted = q.source ? q.src : q.dst;
    let c = uci.cursor(), radios = bus.call('network.wireless', 'status', {});
    for (let dev, r in radios) {
        if (!r.up || r.pending) continue;
        for (let net in (r.interfaces || [])) {
            if (index(cfg.target, net.section) < 0 || !net.ifname) continue;
            let obj = 'hostapd.' + net.ifname;
            let b = bus.call(obj, 'get_status', {});
            if (b?.status != 'ENABLED' || b.ssid !== profile.ssid) continue;
            let list = bus.call(obj, 'get_clients', {});
            ensure(type(list?.clients) == 'object' && list.freq === b.freq, 'client-state-unknown');
            let sta = list.clients[q.mac];
            if (sta?.assoc) push(attached, lc(b.bssid));
            if (lc(b.bssid) !== wanted) continue;
            ensure(!selected && b.channel > 0 && b.freq >= 2400 && b.freq < 5925, 'ambiguous-radio');
            let section = iface(c, net.section);
            ensure(section.hidden != '1' && section.disabled != '1', 'excluded-interface');
            selected = { obj, sta, channel:b.channel, band:b.freq < 3000 ? 2 : 5, section };
        }
    }
    ensure(selected, 'radio-not-found');
    selected.attached = attached;
    return selected;
}
function trialAgent(q, s) {
    let keys = trialKeys(q.mac, q.src, q.dst);
    ensure(type(q.source) == 'bool' && s.revision === q.revision && s.epoch === q.epoch &&
        !s.pending && !s.failed, 'unverified-revision');
    ensure(!length(inspect(s.profile).changed), 'local-drift');
    let bus = require('ubus').connect();
    ensure(bus, 'no-ubus');
    let r = trialRadio(bus, q, s.profile);
    if (q.phase === 'observe')
        return { state:'observed', authorized:!!(r.sta?.assoc && r.sta.authorized),
            attached:length(r.attached) };
    exclusive(bus);
    if (q.source) {
        ensure(length(r.attached) == 1 && r.sta?.assoc && r.sta.authorized, 'not-associated');
        ensure(r.section.bss_transition == '1' &&
            (r.sta.extended_capabilities?.[2] & 8), 'btm-unavailable');
    } else {
        ensure(!length(r.attached), 'already-associated');
        ensure(r.section.rrm_neighbor_report == '1', 'neighbor-report-unavailable');
    }
    if (q.phase === 'check') return { state:'ready', band:r.band, channel:r.channel };
    let arm = read(permit);
    ensure(arm && arm.boot === boot && arm.until > now() && arm.revision === s.revision &&
        encode(arm.keys) === encode(keys), 'local-approval-required');
    if (q.phase === 'armed') return { state:'ready', band:r.band, channel:r.channel };
    ensure(r.band === q.band && r.channel === q.channel, 'radio-changed');
    if (!q.source && q.phase === 'prepare') {
        let v = bus.call(r.obj, 'rrm_nr_get_own', {})?.value;
        ensure(v && lc(v[0]) === q.dst && v[1] === s.profile.ssid &&
            reportOK(v[2], q.dst, r.channel), 'bad-neighbor-report');
        ensure(fs.unlink(permit), 'approval-consumed');
        return { state:'prepared', report:v[2] };
    }
    ensure(q.source && q.phase === 'send' && type(q.targetChannel) == 'int' &&
        reportOK(q.report, q.dst, q.targetChannel), 'invalid-trial');
    let last = read(run + 'trial-last');
    ensure(!last || last.boot !== boot || now() - last.at >= 300, 'trial-cooldown');
    exclusive(bus);
    ensure(arm.until > now() && fs.unlink(permit), 'approval-consumed');
    // Consume first. Lost replies must never cause a second transmission.
    let token = 1 + now() % 255;
    save(run + 'trial-last', { boot, at:now() });
    bus.call(r.obj, 'bss_transition_request', { addr:q.mac, dialog_token:token,
        neighbors:[q.report], disassociation_imminent:false, disassociation_timer:0,
        abridged:false, validity_period:50, mbo_reason:0, cell_pref:0, reassoc_delay:0 });
    ensure(!bus.error(), 'request-error');
    return { state:'submitted', token };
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
    if (q.op === 'trial') return trialAgent(q, s);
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

function pairing() {
    return loadfile('/usr/share/mesh-sync/pair.uc')()({
        cfg, idRE, run, ensure, write, read, save, now, valid
    });
}
function web(d, list) {
    let a = job.action, data = job.data;
    ensure(data.revision === d.revision, 'revision-changed');
    if (a === 'discover' || a === 'close') {
        fs.unlink(run + 'window');
        if (a === 'discover') save(run + 'window', { token:uuid(), until:now()+180 });
        return { state:a === 'discover' ? 'searching' : 'closed' };
    }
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
            if (data.session != null) {
                ensure(!uci.cursor().get('meshmon',peer.id),'node-conflict');
                pairing().pair(peer,data);
            }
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

function trialController(d, list) {
    ensure(length(ARGV) == 6 && d.revision > 0 && ARGV[1] !== ARGV[2], 'invalid-pair');
    let pair = {}, c = uci.cursor();
    for (let peer in list) pair[peer.id] = peer;
    let from = pair[ARGV[1]], to = pair[ARGV[2]];
    ensure(from && to && from.host !== to.host, 'unknown-pair');
    for (let n in [from,to])
        ensure(c.get('meshmon', n.id, 'roam_disabled') != '1', 'maintenance');
    let ids = trialKeys(ARGV[3], ARGV[4], ARGV[5]);
    function ask(peer, phase, extra) {
        return request(peer, { ...ids, ...extra, op:'trial', phase, source:peer.id === from.id,
            v:1, epoch:d.epoch, revision:d.revision });
    }
    let phase = cmd === 'trial-check' ? 'check' : 'armed';
    let a = ask(from,phase,{}), b = ask(to,phase,{});
    ensure(a.state == 'ready', 'source-' + a.state);
    ensure(b.state == 'ready', 'target-' + b.state);
    ensure(a.band === b.band && (a.band === 2 || a.band === 5), 'band-mismatch');
    let result = { state:'ready', from:from.id, to:to.id, mac:ids.mac, at:now(), revision:d.revision };
    if (cmd === 'trial-check') return result;
    let start = now();
    let target = ask(to,'prepare',{ band:b.band, channel:b.channel });
    ensure(target.state == 'prepared', 'target-' + target.state);
    ensure(now() - start <= 5, 'stale-target');
    let log = run + 'trial-result';
    result.state = 'submission-unknown';
    save(log, result);
    let response = ask(from,'send',{ band:a.band, channel:a.channel,
        targetChannel:b.channel, report:target.report });
    if (response.state !== 'submitted') {
        if (response.state !== 'offline') result.state = 'source-' + response.state;
        save(log, result);
        ensure(false, result.state);
    }
    result.token = response.token;
    result.at = now();
    result.state = 'observing';
    save(log, result);
    let outcome = 'observation-incomplete';
    for (let i = 0; i < 10 && now() - result.at < 10; i++) {
        sleep(1000);
        let dest = ask(to, 'observe', {}), src = ask(from, 'observe', {});
        result.elapsed = now() - result.at;
        if (src.state !== 'observed' || dest.state !== 'observed' || result.elapsed > 10) {
            outcome = 'observation-incomplete';
            break;
        }
        if (dest.authorized && dest.attached == 1 && !src.attached) {
            outcome = 'target-authorized';
            break;
        }
        outcome = src.authorized && !dest.attached ? 'still-on-source' : 'association-unclear';
    }
    result.state = outcome;
    save(log, result);
    return result;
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
    if (cmd === 'trial-check' || cmd === 'trial-run') return trialController(d, list);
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
    if (cmd === 'pair') {
        ensure(cfg.controller != '1' && length(ARGV) === 1,'ap-only');
        acquire('pair');
        inspect({});
        pairing().offer();
        exit(0);
    }
    if (cmd === 'discovery-loop') {
        ensure(cfg.controller == '1','controller-only');
        pairing().listen();
        exit(0);
    }
    if (cmd === 'trial-radios') {
        let bus = require('ubus').connect();
        let radios = bus.call('network.wireless', 'status', {});
        for (let dev, r in radios) {
            if (!r.up || r.pending) continue;
            for (let net in (r.interfaces || [])) {
                if (!net.ifname || index(cfg.target || [], net.section) < 0) continue;
                let b = bus.call('hostapd.' + net.ifname, 'get_status', {});
                if (b?.status === 'ENABLED')
                    print(encode({ node:cfg.id, section:net.section, bssid:b.bssid, mhz:b.freq }) + '\n');
            }
        }
        exit(0);
    }
    if (cmd === 'trial-arm' || cmd === 'trial-cancel') {
        acquire('agent');
        fs.unlink(permit);
        if (cmd === 'trial-arm') {
            let s = read(stateFile);
            ensure(length(ARGV) == 4 && s?.revision && !s.pending && !s.failed, 'unverified-revision');
            let keys = trialKeys(ARGV[1], ARGV[2], ARGV[3]);
            exclusive(require('ubus').connect());
            save(permit, { boot, revision:s.revision, keys, until:now()+120 });
            print('One trial approved for 120 seconds\n');
        }
        exit(0);
    }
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
