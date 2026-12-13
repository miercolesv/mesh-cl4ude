'use strict';
'require view';
'require poll';
'require rpc';

const read = rpc.declare({ object:'meshmon', method:'status', reject:true });

function el(tag, cls, text) {
    const node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text != null) node.textContent = text;
    return node;
}
function table(headers, rows) {
    const t = el('table', 'table cbi-section-table');
    const header = t.createTHead().insertRow();
    header.className = 'tr table-titles';
    for (const title of headers) header.append(el('th', 'th', title));
    const body = t.createTBody();
    for (const fields of rows) {
        const tr = body.insertRow();
        tr.className = 'tr cbi-section-table-row';
        fields.forEach((v, i) => {
            const td = tr.insertCell();
            td.className = 'td';
            td.dataset.title = headers[i];
            td.append(v == null ? '—' : v);
        });
    }
    if (!rows.length) {
        const td = body.insertRow().insertCell();
        td.colSpan = headers.length;
        td.append(el('em', '', 'No current readings'));
    }
    return t;
}
function display(x, unit) { return x == null ? '—' : x + unit; }
function speed(l) { return l?.carrier === false ? 'Down' : display(l?.speed_mbps, ' Mbps'); }
function rate(k) { return k == null ? '—' : (k / 1000).toFixed(1); }
function alerts(n) {
    const items = [];
    if (n.uplink === 'slow') items.push('Below ' + n.min_mbps + ' Mbps');
    if (n.uplink === 'down') items.push('Uplink down');
    if (n.uplink === 'unmapped') items.push('Check uplink port');
    if (n.weak) items.push(n.weak + ' weak signal' + (n.weak === 1 ? '' : 's'));
    if (!items.length) return '—';
    const list = el('div');
    for (const text of items) {
        const line = el('div');
        line.append(el('strong', 'label warning', text));
        list.append(line);
    }
    return list;
}
function path(n, nodes) {
    const seen = new Set([n.id]), parts = [];
    while (n.parent) {
        if (seen.has(n.parent)) return 'Check parent';
        seen.add(n.parent);
        n = nodes.find(p => p.id === n.parent);
        if (!n) return 'Unknown parent';
        parts.unshift(n.label);
    }
    return parts.join(' → ') || 'Root';
}
function clients(nodes) {
    const rows = [];
    for (const n of nodes) {
        if (!n.radios) continue;
        for (const c of n.clients || []) {
            const r = n.radios.find(r => (r.devices || [r.dev]).includes(c.dev));
            rows.push({ n, c, r });
        }
    }
    rows.sort((a,b) => (a.c.signal_dbm ?? 0) - (b.c.signal_dbm ?? 0));
    return table(['Station', 'Access point', 'Interface', 'Channel', 'Signal', 'TX Mbps', 'RX Mbps'],
        rows.map(({n,c,r}) => [c.mac, n.label, c.dev, r?.channel,
            el('span', c.weak ? 'label warning' : '', display(c.signal_dbm, ' dBm')),
            rate(c.tx_kbps), rate(c.rx_kbps)]));
}

return view.extend({
    handleSaveApply:null, handleSave:null, handleReset:null,
    render() {
        const root = el('div'), head = el('h2', '', 'Mesh topology'), summary = el('p'),
            tabs = el('ul', 'cbi-tabmenu'), content = el('div', 'cbi-section');
        root.append(head, summary, tabs, content);
        let mode = 'Topology', selected, nodes = [], failed = false;
        for (const label of ['Topology', 'Clients']) {
            const li = el('li'), a = el('a', '', label);
            a.href = '#';
            a.onclick = e => { e.preventDefault(); mode = label; draw(); };
            li.append(a);
            tabs.append(li);
        }
        function draw() {
            for (const li of tabs.children)
                li.className = li.textContent === mode ? 'cbi-tab' : 'cbi-tab-disabled';
            content.replaceChildren();
            if (failed) {
                summary.textContent = 'Controller unavailable. Retrying…';
                return;
            }
            summary.textContent = nodes.filter(n => n.radios).length + ' of ' + nodes.length + ' reporting';
            if (!nodes.length) {
                content.append(el('p', '', 'Configure /etc/config/meshmon and start meshmon.'));
                return;
            }
            if (mode === 'Clients') {
                content.append(el('h3', '', 'Connected clients'),
                    el('p', '', 'Weakest signal first. AP transmit and receive rates are PHY rates. Up to 64 stations per reporting AP.'),
                    clients(nodes));
                return;
            }
            const n = nodes.find(item => item.id === selected) || nodes[0];
            selected = n.id;
            content.append(table(['Access point', 'Wired path', 'Uplink', 'Status', 'SSID sync', 'Alerts'],
                nodes.map(item => {
                    const b = el('button', 'cbi-button ' + (item === n ? 'cbi-button-action' : 'cbi-button-neutral'), item.label);
                    b.type = 'button';
                    b.dataset.id = item.id;
                    b.onclick = () => { selected = item.id; draw(); };
                    const link = item.links?.find(l => l.dev === item.port);
                    const port = (item.port || 'Unset') + (item.inferred ? ' (inferred)' : '');
                    return [b, path(item, nodes), item.parent ? port + ' · ' + speed(link) : '—',
                        item.state + (item.age == null ? '' : ' · ' + item.age + 's ago'),
                        item.sync ? 'r' + item.sync.revision + ' · ' + item.sync.state + ' · ' + item.sync.age + 's ago' : null,
                        alerts(item)];
                })));
            content.append(el('h3', '', n.label));
            if (!n.radios) {
                content.append(el('p', '', n.state === 'stale' ? 'No fresh telemetry.' : 'Waiting for first sample.'));
                return;
            }
            content.append(el('p', '', [n.board, n.release && 'OpenWrt ' + n.release].filter(Boolean).join(' · ')),
                table(['Radio interfaces', 'MHz', 'Channel', 'Noise', 'Associated', 'Busy', 'Last 30 samples'],
                    n.radios.map(r => {
                        const chart = el('span');
                        let count = 0;
                        for (const h of n.history || []) {
                            const v = h[r.dev];
                            const bar = el('span', '', v == null ? '·' : '▁▂▃▄▅▆▇█'[Math.min(7, Math.floor(v / 12.5))]);
                            bar.title = display(v, '%');
                            if (count++ === 15) chart.append(el('wbr'));
                            chart.append(bar);
                        }
                        return [(r.devices || [r.dev]).join(', '), r.frequency_mhz, r.channel,
                            display(r.noise_dbm, ' dBm'), r.associated,
                            r.busy_pct == null ? null : r.busy_pct.toFixed(1) + '%', chart];
                    })),
                table(['Ethernet', 'Speed', 'Duplex'], n.links.map(l => [l.dev, speed(l), l.duplex])),
                clients([n]));
            if (n.warnings?.length) content.append(el('p', '', 'Missing readings — ' + n.warnings.join(', ')));
        }
        async function refresh() {
            try {
                const data = await read();
                if (!Array.isArray(data.nodes)) throw Error();
                nodes = data.nodes;
                failed = false;
                const focus = content.contains(document.activeElement) && document.activeElement.dataset.id;
                draw();
                if (focus) for (const b of content.querySelectorAll('button'))
                    if (b.dataset.id === focus) b.focus({ preventScroll:true });
            } catch (_) { failed = true; draw(); }
        }
        poll.add(refresh, 3);
        refresh();
        return root;
    }
});
