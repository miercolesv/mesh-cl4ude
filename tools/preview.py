"""Render the production LuCI view offline with synthetic samples."""
import json
import os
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
        for station in stations or []:
            c = dict(station, dev=b['dev'])
            for k in ('tx_kbps', 'rx_kbps'):
                if c[k] is not None:
                    c[k] //= 100
            clients.append(c)
        radios.append(dict(dev=b['dev'], frequency_mhz=b['frequency_mhz'],
                           channel=b['channel'], busy_pct=pct,
                           associated=None if stations is None else len(stations),
                           noise_dbm=s and s['noise_dbm']))
    nodes.append(dict(id=name, label=labels[name], state='partial', age=2,
                      parent={'flint': None, 'attic': 'floor1'}.get(name, 'flint'),
                      board=data['board'], release=data['release'], port='wan',
                      radios=radios, clients=clients, warnings=data['warnings'],
                      history=[{}, busy], links=data['links']))
    if name == 'hall':
        clients[0].update(signal_dbm=-88, weak=True)
        nodes[-1].update(port='eth0', inferred=True, min_mbps=1000, uplink='slow', weak=1,
                         links=[dict(dev='eth0', carrier=True, speed_mbps=100, duplex='full')])
nodes.sort(key=lambda n: list(labels).index(n['id']))
out = root / 'build/demo.html'
out.parent.mkdir(exist_ok=True)
# Set LUCI_THEME to a local LuCI theme directory for a styled preview.
theme = os.getenv('LUCI_THEME')
styles = ''
if theme:
    css = Path(theme)
    styles = '<style>' + (css / 'cascade.css').read_text() + '</style>'
    styles += '<style media="only screen and (max-device-width: 854px)">' + (css / 'mobile.css').read_text() + '</style>'
manage = (root / 'packages/luci-app-mesh/files/manage.js').read_text()
dark = 'true' if theme and theme.endswith('-dark') else 'false'
out.write_text('<!doctype html><html data-darkmode="' + dark + '">'+"""<meta charset=utf-8>
<meta name=viewport content="width=device-width,initial-scale=1">
<title>Mesh preview</title>""" + styles + """
<body><div id="maincontent" class="container">
<p>Offline preview · Synthetic readings · No changes reach a router</p>
<button class="cbi-button" id="monitor">Mesh topology</button>
<button class="cbi-button" id="manage">Mesh Wi-Fi</button>
<div id="app"></div><div id="modal"></div></div><script>
const nodes = """ + json.dumps(nodes).replace('<', r'\u003c') + """;
const meta = {ssid:'Home', encryption:'psk2+ccmp',revision:2,canary:'floor1',controller:'flint',
    previous:{ssid:'Home',encryption:'psk2'},history:[
        {revision:1,action:'baseline',ssid:'Home',encryption:'psk2'},
        {revision:2,action:'publish',ssid:'Home',encryption:'psk2+ccmp'}]};
for (const n of nodes) Object.assign(n,{enrolled:n.id!=='attic',host:n.id+'.lan',
    sync:n.id==='attic'?null:{revision:2,state:'verified',age:4}});
nodes[1].observed = {state:'inferred',parent:'flint',parent_port:'lan1',port:'eth0',mismatch:true};
let discovery = {seconds:0,offers:[],hints:['192.0.2.34']};
const modal=document.querySelector('#modal');
const ui={showModal(title,items){modal.replaceChildren(...items)},hideModal(){modal.replaceChildren()}};
let pending;
const rpc={declare:({method})=>async(...args)=>{
    if(method==='status')return {nodes};
    if(method==='roaming')return {seen:90,revision:2,sources:['flint','floor1'],excluded:['hall'],
        trial:{mac:'02:00:00:00:01:0d',from:'floor1',to:'flint',state:'target-authorized',age:90},
        clients:[{mac:'02:00:00:00:01:0c',source:'flint',signal:-79,baseline:'IDLE',
            to:'floor1',gain:9,reason:'would suggest'}],
        history:[{at:50,mac:'02:00:00:00:01:0d',kind:'association changed',from:'floor1',to:'flint'}]};
    if(method==='summary')return {...meta,discovery,nodes:nodes.map(n=>({...n,...n.sync}))};
    if(method==='submit'){
        const [action,raw]=args,data=JSON.parse(raw);
        if(action==='discover'){
            discovery={seconds:180,offers:[{id:'newap',host:'192.0.2.34',session:'fixture'}]};
            pending={state:'searching'};
        }else if(['preview','probe'].includes(action)) {
            discovery={seconds:0,offers:[]};
            pending={state:'review',token:'sample',key_changed:!!data.key,checks:[
                {id:data.id||'floor1',state:'ready',targets:['main'],changed:['main']}]};
        }else pending={state:'verified'};
        return {id:'sample'};
    }
    return pending;
}};
const view={extend:x=>x}, poll={add:fn=>window.refreshMesh=fn};
const topology=(function(view,rpc,poll){
""" + view + """
})(view,rpc,poll);
const settings=(function(view,rpc,poll,ui){
""" + manage + """
})(view,rpc,poll,ui);
const app=document.querySelector('#app');
document.querySelector('#manage').onclick=()=>app.replaceChildren(settings.render());
document.querySelector('#monitor').onclick=()=>app.replaceChildren(topology.render());
document.querySelector('#monitor').click();
</script>""")
print(out)
