"""Exercise production groups with fake nodes on a local-only controller."""
import json, os, socket, subprocess, time, tempfile
from pathlib import Path
root = Path(__file__).resolve().parents[1]
test = root/'build'
config = json.loads((test/'manual.json').read_text())
config['tun'] = {'enable': False}
groups = config['proxy-groups']
assert len(groups)==1 and groups[0]['type']=='select' and 'url' not in groups[0] and 'interval' not in groups[0]
assert groups[0]['proxies']==['REJECT']
config['rules'] = ['MATCH,Nodes']
key, provider = next(iter(config['proxy-providers'].items()))
node = provider['override']['additional-prefix'] + 'Demo'
groups[0]['default-selected'] = node
with tempfile.TemporaryDirectory(dir='/private/tmp') as folder:
    source = Path(folder)/provider['path']
    source.write_bytes((test/'manual.txt').read_bytes())
    sock = folder+'/ctl'
    config['external-controller-unix'] = sock
    proc = subprocess.Popen([str(root/'Vendor/mihomo-nexora'),'-d',folder,'-f','/dev/stdin'],
        stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    def api(route='/proxies/Nodes', method='GET', params=None):
        body = json.dumps(params).encode() if params else b''
        with socket.socket(socket.AF_UNIX) as conn:
            conn.settimeout(3)
            conn.connect(sock)
            conn.sendall(f'{method} {route} HTTP/1.0\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n'.encode()+body)
            data = conn.makefile('rb').read()
        header, response = data.split(b'\r\n\r\n', 1)
        assert header.split()[1] in (b'200',b'204'), header
        return json.loads(response) if response else None
    try:
        proc.stdin.write(json.dumps(config).encode())
        proc.stdin.close()
        for _ in range(60):
            time.sleep(.05)
            if os.path.exists(sock) and node in api()['all']:
                break
        assert api()['now'] == node
        api(method='PUT', params={'name':'REJECT'})
        assert api()['now'] == 'REJECT'
        api(method='PUT', params={'name':node})
        assert api()['now'] == node
        for action in ['REJECT','DIRECT','Nodes']:
            config['rules'] = ['DOMAIN-SUFFIX,test.example,'+action,'MATCH,DIRECT']
            api('/configs','PUT',{'payload':json.dumps(config)})
            assert api('/rules')['rules'][0]['proxy'] == action
            assert api()['now'] == node
        print('PASS · live rule reload, no selector changes')
        source.write_text('trojan://test@127.0.0.1:23456#New')
        api('/providers/proxies/'+key, 'PUT')
        assert api()['now'] == 'REJECT' and node not in api()['all']
        print('PASS · persisted selection, manual switching, no automatic fallback and live provider refresh')
    finally:
        if proc.poll() is None:
            proc.terminate()
        proc.wait(timeout=4)
