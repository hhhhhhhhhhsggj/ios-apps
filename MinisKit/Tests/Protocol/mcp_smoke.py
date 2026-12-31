"""Read-only smoke test for an already running Lumo MCP endpoint (no files or shell)."""
import argparse, getpass, http.client, ipaddress, json, os, urllib.parse

def smoke(url, key):
    u = urllib.parse.urlsplit(url)
    if (u.scheme != 'http' or u.username or u.password or u.path != '/mcp' or u.query or u.fragment or not u.port
        or not ipaddress.IPv4Address(u.hostname).is_private):
        raise ValueError('Use the private IPv4 and port displayed by Lumo')
    if len(key) != 64 or any(c not in 'abcdef0123456789' for c in key):
        raise ValueError('Expected the Lumo session token, not the Authorization header')
    version = '2025-06-18'
    def send(method, params, number=None, authorized=True):
        headers = {'Content-Type':'application/json','Accept':'application/json, text/event-stream'}
        if authorized:
            headers['Authorization'] = 'Bearer ' + key
        if method != 'initialize': headers['MCP-Protocol-Version'] = version
        obj = {'jsonrpc':'2.0','method':method,'params':params}
        if number is not None: obj['id'] = number
        conn = http.client.HTTPConnection(u.hostname, u.port, timeout=10)
        try:
            conn.request('POST',u.path,json.dumps(obj).encode(),headers)
            r = conn.getresponse(); data = r.read(256000)
            if not authorized: assert r.status == 401; return
            if number is None: assert r.status == 202 and not data; return
            assert r.status == 200, r.status
            msg = json.loads(data); assert msg.get('id') == number and msg.get('jsonrpc') == '2.0'
            return msg['result']
        finally: conn.close()
    send('ping',{},0,False)
    init = send('initialize', {'protocolVersion':version,'capabilities':{},'clientInfo':{'name':'lumo-readonly-check','version':'1'}}, 1)
    assert init['protocolVersion'] == version and 'tools' in init['capabilities']
    send('notifications/initialized',{})
    names = [t['name'] for t in send('tools/list',{},2)['tools']]
    assert 'linux_status' in names
    result = send('tools/call',{'name':'linux_status','arguments':{}},3)
    assert not result['isError']
    state = json.loads(result['content'][0]['text'])
    print('MCP OK; enabled tools:', len(names), 'iSH:', state['linux_exec']['state'], 'GuestKit:', state['guestkit_exec']['state'])

if __name__ == '__main__':
    arg = argparse.ArgumentParser(description=__doc__)
    arg.add_argument('url',nargs='?',default='http://127.0.0.1:8092/mcp'); args = arg.parse_args()
    smoke(args.url, os.getenv('LUMO_MCP_TOKEN') or getpass.getpass('Lumo MCP token: '))
