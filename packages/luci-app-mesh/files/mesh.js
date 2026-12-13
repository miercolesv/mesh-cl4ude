'use strict';
'require view';
'require poll';
'require rpc';

const readMesh = rpc.declare({ object: 'meshmon', method: 'status', reject: true });
const css = `
.mm { color:#172f42; background:#f3f6f9; padding:clamp(10px,2vw,24px); border-radius:14px; font:14px/1.5 system-ui,sans-serif; overflow-wrap:anywhere }
.mm * { box-sizing:border-box }
.mm .mm-head,.mm .mm-row { display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:6px 12px }
.mm .mm-head { margin-bottom:18px }
.mm .mm-title { font-size:23px; font-weight:700; letter-spacing:-.6px }
.mm .mm-sub { color:#536b7d; font-size:13px }
.mm .mm-grid { display:grid; grid-template-columns:minmax(0,1.1fr) minmax(0,1fr); gap:18px; align-items:start }
.mm .mm-panel,.mm button.mm-node { background:white; border:1px solid #d5e0e8; border-radius:12px; padding:15px; color:inherit; text-align:left; width:100%; min-width:0 }
.mm button.mm-node { display:block; font:inherit; cursor:pointer; height:auto; white-space:normal; text-transform:none; box-shadow:none; margin:0 }
.mm button.mm-node[aria-pressed=true],.mm button.mm-node:hover { border-color:#087776; box-shadow:0 0 0 1px #087776 }
.mm .mm-children { padding-left:20px; margin-left:12px; border-left:2px solid #bdceda }
.mm .mm-branch { position:relative; padding-top:12px }
.mm .mm-children>.mm-branch:before { content:''; position:absolute; width:20px; height:2px; left:-20px; top:42px; background:#bdceda }
.mm .mm-pill { border-radius:20px; background:#edf1f5; color:#486075; padding:2px 9px; font-size:12px }
.mm .online { background:#daf5ed; color:#05604e }
.mm .partial { background:#fff1cf; color:#825100 }
.mm .stale,.mm .mm-error { background:#ffe5e1; color:#922e22 }
.mm .mm-error { padding:10px; border-radius:8px; margin-bottom:10px }
.mm .mm-section { border-top:1px solid #e3ebf0; margin-top:12px; padding-top:12px }
.mm .mm-chart { display:flex; align-items:end; gap:2px; height:50px; margin:9px 0; background:#f2f6f8 }
.mm .mm-bar { background:#168984; flex:1; max-width:18px }
.mm .mm-label { font-weight:650; font-size:16px }
@media(max-width:950px){.mm .mm-grid { grid-template-columns:minmax(0,1fr) } .mm .mm-children { margin-left:3px; padding-left:12px } .mm .mm-children>.mm-branch:before { width:12px; left:-12px }}
`;

function el(tag, cls, value) {
    const item = document.createElement(tag);
    item.className = cls;
    if (value != null) item.textContent = value;
    return item;
}

function row(parent, a, b) {
    const line = el('div', 'mm-row');
    line.append(el('span', '', a), el('span', 'mm-sub', b));
    parent.append(line);
}

function value(x, unit) {
    return x == null ? '—' : x + unit;
}

function speed(link) {
    return link && link.carrier === false ? 'Down' : value(link && link.speed_mbps, ' Mbps');
}

function utilization(pct) {
    return pct == null ? '—' : pct.toFixed(1) + '% busy';
}

function alerts(n, container) {
    if (!n.radios) return;
    const messages = [];
    if (n.uplink === 'slow') messages.push('Uplink below ' + n.min_mbps + ' Mbps');
    if (n.uplink === 'down') messages.push('Uplink down');
    if (n.uplink === 'unmapped') messages.push('Check uplink port');
    if (n.weak) messages.push(n.weak + ' weak signal' + (n.weak === 1 ? '' : 's') + ' (≤ −75 dBm)');
    if (messages.length) container.append(el('div', 'mm-pill partial', messages.join(' · ')));
}

function detail(n, panel) {
    panel.replaceChildren(el('div', 'mm-title', n.label),
        el('div', 'mm-sub', [n.board, n.release && 'OpenWrt ' + n.release].filter(Boolean).join(' · ')));
    if (!n.radios) {
        panel.append(el('p', '', n.state === 'stale' ? 'No fresh telemetry. Check the uplink and SSH session.' : 'Waiting for first sample.'));
        return;
    }
    alerts(n, panel);
    function section(title) {
        panel.append(el('div', 'mm-section mm-label', title));
    }
    for (const r of n.radios) {
        section((r.devices || [r.dev]).join(' · '));
        row(panel, r.frequency_mhz + ' MHz · Ch ' + value(r.channel, ''), value(r.noise_dbm, ' dBm noise'));
        const chart = el('div', 'mm-chart');
        for (const sample of n.history) {
            const pct = sample[r.dev];
            const bar = el('div', 'mm-bar');
            bar.style.height = pct == null ? '0' : Math.max(2, pct) + '%';
            bar.title = utilization(pct);
            chart.append(bar);
        }
        if (n.history.some(sample => sample[r.dev] != null)) panel.append(chart);
        row(panel, utilization(r.busy_pct), value(r.associated, ' associated'));
    }
    section('Ethernet');
    for (const l of n.links) row(panel, l.dev, speed(l) + (l.duplex ? ' · ' + l.duplex : ''));
    section('Stations · ' + n.clients.length + ' shown');
    panel.append(el('div', 'mm-sub', 'Up to 64 per AP · AP transmit / receive rates in Mbps'));
    const rate = kbps => kbps == null ? '—' : (kbps / 1000).toFixed(1);
    for (const c of n.clients) {
        row(panel, c.mac, (c.weak ? 'Weak · ' : '') + value(c.signal_dbm, ' dBm'));
        row(panel, c.dev, rate(c.tx_kbps) + ' / ' + rate(c.rx_kbps));
    }
    if (n.warnings.length) {
        section('Missing readings');
        panel.append(el('div', 'mm-sub', n.warnings.join(' · ')));
    }
}

return view.extend({
    handleSaveApply: null, handleSave: null, handleReset: null,
    render: function() {
        const root = el('div', 'mm');
        let selected, current = [], failed = false;
        function draw() {
            const head = el('div', 'mm-head');
            const title = el('div', '');
            title.append(el('div', 'mm-title', 'Mesh topology'),
                el('div', 'mm-sub', 'Configured paths · Measured uplinks · Busy history up to 30 samples'));
            const reachable = current.filter(n => n.radios).length;
            head.append(title, el('strong', '', failed ? 'Disconnected' : reachable + ' of ' + current.length + ' reporting'));
            root.replaceChildren(el('style', '', css), head);
            if (failed) {
                root.append(el('div', 'mm-error', 'Controller unavailable. Retrying…'));
                return;
            }
            if (!current.length) {
                root.append(el('p', '', 'Add nodes to /etc/config/meshmon and start meshmon.'));
                return;
            }
            const grid = el('div', 'mm-grid'), tree = el('div', ''), panel = el('div', 'mm-panel');
            grid.append(tree, panel);
            root.append(grid);
            const visited = new Set();
            function branch(n, parent, invalid) {
                if (visited.has(n.id)) return;
                visited.add(n.id);
                const box = el('div', 'mm-branch'), card = el('button', 'mm-node');
                card.type = 'button';
                card.dataset.id = n.id;
                const line = el('span', 'mm-row');
                line.append(el('span', 'mm-label', n.label), el('span', 'mm-pill ' + n.state, n.state));
                card.append(line);
                const link = (n.links || []).find(l => l.dev === n.port);
                const path = n.parent ? n.parent + ' → ' + (n.port || 'port unset') + (n.inferred ? ' (inferred)' : '') + ' · ' + speed(link) : 'Root';
                row(card, (invalid ? 'Check parent · ' : '') + path, value(n.age, 's ago'));
                if (n.sync) row(card, 'SSID revision ' + n.sync.revision,
                    n.sync.state + ' · ' + n.sync.age + 's ago');
                for (const r of n.radios || [])
                    row(card, r.frequency_mhz + ' MHz', value(r.associated, r.associated === 1 ? ' client' : ' clients') + ' · ' + utilization(r.busy_pct));
                alerts(n, card);
                card.onclick = () => {
                    select(n);
                    if (window.innerWidth <= 950) panel.scrollIntoView({ block: 'start' });
                };
                box.append(card);
                parent.append(box);
                const kids = el('div', 'mm-children');
                for (const child of current) if (child.parent === n.id) branch(child, kids, false);
                if (kids.childElementCount) box.append(kids);
            }
            function select(n) {
                selected = n.id;
                for (const button of tree.querySelectorAll('button'))
                    button.setAttribute('aria-pressed', String(button.dataset.id === selected));
                detail(n, panel);
            }
            for (const n of current) if (!n.parent) branch(n, tree, false);
            for (const n of current) branch(n, tree, true);
            select(current.find(n => n.id === selected) || current[0]);
        }
        function update() {
            return readMesh().then(data => {
                if (!Array.isArray(data.nodes)) throw Error('Missing nodes');
                current = data.nodes;
                failed = false;
                const focused = root.contains(document.activeElement) && document.activeElement.dataset.id;
                draw();
                if (focused) for (const b of root.querySelectorAll('button'))
                    if (b.dataset.id === focused) b.focus({ preventScroll: true });
            }).catch(() => { current = []; failed = true; draw(); });
        }
        root.append(el('span', '', 'Connecting…'));
        poll.add(update, 3);
        update();
        return root;
    }
});
