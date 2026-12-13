"""Render the production LuCI view offline with synthetic samples."""
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
view = (root / 'packages/luci-app-mesh/files/mesh.js').read_text()
labels = {'flint': 'Living room', 'hall': 'Entrance hall',
          'floor1': 'First floor', 'attic': 'Attic'}
nodes = []
events = list(map(json.loads, (root / 'tests/fixtures/home.jsonl').read_text().splitlines()))
for first, event in zip(events[:4], events[4:]):
    name, data = event['node_id'], event['data']
    radios, clients, busy = [], [], {}
    for old, b in zip(first['data']['bss'], data['bss']):
        s = b['survey']
        prev = old['survey']
        pct = None
        if prev and s:
            pct = (1000 * (s['busy_ms'] - prev['busy_ms']) //
                   (s['active_ms'] - prev['active_ms'])) / 10
        busy[b['dev']] = pct
        stations = b['clients']
        clients.extend(dict(c, dev=b['dev']) for c in stations or [])
        radios.append(dict(dev=b['dev'], frequency_mhz=b['frequency_mhz'],
                           channel=b['channel'], busy_pct=pct,
                           associated=None if stations is None else len(stations),
                           noise_dbm=s and s['noise_dbm']))
    nodes.append(dict(id=name, label=labels[name], state='partial', age=2,
                      parent={'flint': None, 'attic': 'floor1'}.get(name, 'flint'),
                      board=data['board'], release=data['release'], port='wan',
                      radios=radios, clients=clients, warnings=data['warnings'],
                      history=[{}, busy], links=data['links']))
nodes.sort(key=lambda n: list(labels).index(n['id']))
out = root / 'build/demo.html'
out.parent.mkdir(exist_ok=True)
out.write_text("""<!doctype html><meta charset=utf-8>
<meta name=viewport content="width=device-width,initial-scale=1">
<title>Mesh topology preview</title>
<body style="max-width:1100px;margin:2% auto;font:14px system-ui">
<p>Offline preview · Synthetic telemetry</p><script>
const nodes = """ + json.dumps(nodes).replace('<', r'\u003c') + """;
const app = (function(view, rpc, poll) {
""" + view + """
})({extend:x=>x}, {declare:()=>async()=>({nodes})}, {add:fn=>window.refreshMesh=fn});
document.body.append(app.render());
</script>""")
print(out)
