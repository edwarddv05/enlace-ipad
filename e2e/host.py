"""Host de mentira para las pruebas: habla MW-BIND-v1 y comprueba cada firma.

Falla a la vista (lineas FALLO) si la app se salta un paso del protocolo.
"""
import asyncio, base64, hashlib, json, os, re, secrets, ssl, struct, sys, time

from aiohttp import web, WSMsgType
from aiortc import RTCConfiguration, RTCPeerConnection, RTCSessionDescription
from aiortc.mediastreams import AudioStreamTrack
from aiortc.sdp import candidate_from_sdp
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature, encode_dss_signature

here = os.path.dirname(os.path.abspath(__file__))
fx = open(os.path.join(here, '../swift-tests/Tests/CoreTests/Fixtures.swift')).read()
F444, F420 = (base64.b64decode(re.search(n + r' = "([^"]+)"', fx).group(1)) for n in ('f444', 'f420'))

KEY = ec.generate_private_key(ec.SECP256R1())
SPKI = KEY.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
OTHER = ec.generate_private_key(ec.SECP256R1())  # tras QUIT, un impostor
HOST, UUID, PIN = 'host-de-prueba', 'moonlightweb-native-host', '1234'
# Donde escucha. Por defecto localhost (el CI confía en su certificado como raíz);
# en x86sim, la IP de la red local, para aprobar el certificado por su huella.
ADDR = os.environ.get('E2E_ADDR', '127.0.0.1')
ORIGIN = 'https://' + ('localhost' if ADDR == '127.0.0.1' else ADDR) + ':8443'
COOKIE = secrets.token_hex(8)
st = {'client': None, 'nonces': {}, 'counts': {}}


def log(*a): print(f'{time.strftime("%H:%M:%S")}', *a, flush=True)
def b64(b): return base64.b64encode(b).decode()
def framed(f): return b''.join(struct.pack('>I', len(x)) + x for x in (y.encode() if isinstance(y, str) else y for y in f))


def sign(m):
    r, s = decode_dss_signature((OTHER if st.get('bad') else KEY).sign(m, ec.ECDSA(hashes.SHA256())))
    return b64(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))


def verify(sig, m):
    s = base64.b64decode(sig)
    try:
        st['client'].verify(
            encode_dss_signature(int.from_bytes(s[:32], 'big'), int.from_bytes(s[32:], 'big')), m, ec.ECDSA(hashes.SHA256()))
        return True
    except Exception as e:
        log('FALLO firma', repr(e))
        return False


def authed(r, what):
    ok = r.cookies.get('mw') == COOKIE
    log('OK' if ok else 'FALLO', 'cookie en', what)
    if r.headers.get('Origin') != ORIGIN: log('FALLO Origin', r.headers.get('Origin'))
    return ok


async def validate(r):
    b = await r.json()
    if b['pin'] != PIN: return web.json_response({'error': 'PIN incorrecto'}, status=403)
    spki = base64.b64decode(b['public_key'])
    st['client'], st['kid'] = serialization.load_der_public_key(spki), base64.urlsafe_b64encode(hashlib.sha256(spki).digest()).decode().rstrip('=')
    log('OK emparejado', b['machine_name'])
    x = web.json_response({'host_id': HOST, 'host_public_key': b64(SPKI)})
    x.set_cookie('mw', COOKIE, secure=True, httponly=True, max_age=99999, samesite='Strict')
    return x


async def hosts(r):
    if not authed(r, 'hosts'): return web.json_response({}, status=401)
    return web.json_response({'hosts': [{'uuid': UUID, 'name': 'PC', 'backendType': 'native'}]})


async def apps(r):
    return web.json_response({'apps': [{'id': 1000, 'name': 'MoonlightWeb Virtual Display'}, {'id': 2000, 'name': 'Steam Big Picture'}]})


async def proof(r):
    n = secrets.token_bytes(32)
    st['nonces'][b64(n)] = n
    return web.json_response({'required': True, 'nonce': b64(n), 'host_id': HOST})


def proven(b, f):
    p = b.get('launch_proof') or {}
    n = st['nonces'].pop(p.get('nonce'), None)
    ok = bool(n) and verify(p['sig'], framed(['MW-BIND-v1|launch', HOST, n] + f))
    log('OK' if ok else 'FALLO', 'prueba', f)
    return ok


async def start(r):
    b = await r.json()
    log('start', json.dumps({k: v for k, v in b.items() if k != 'launch_proof'}))
    if not authed(r, 'start') or not proven(b, ['start', UUID, str(b['appId']), '0', '-1']):
        return web.json_response({'code': 'launch_proof_required'}, status=409)
    return web.json_response({
        'status': 'streaming', 'signalingUrl': 'ws://otro-sitio:1/ws?slot=0', 'transport': 'webrtc', 'transport_mode': 'webrtc-dc-udp', 'slot': 0,
        'stream_id': 'x', 'videoCodec': 'hevc', 'yuv444': False, 'native': True, 'stream_width': 256, 'stream_height': 256})


async def quit_(r):
    proven(await r.json(), ['quit', UUID, '0'])
    st['bad'] = True
    log('QUIT; mensajes recibidos', st['counts'])
    return web.json_response({})


async def clientlog(r):
    log('registro de la app', [l['m'] for l in (await r.json())['lines']])
    return web.json_response({})


async def ws(r):
    w = web.WebSocketResponse()
    await w.prepare(r)
    authed(r, 'ws ' + r.rel_url.path_qs)
    pc = RTCPeerConnection(RTCConfiguration(iceServers=[]))
    vid = pc.createDataChannel('video', negotiated=True, id=0, ordered=True, maxPacketLifeTime=500)
    inp = pc.createDataChannel('input', negotiated=True, id=2, ordered=True)
    mot = pc.createDataChannel('motion', negotiated=True, id=9, ordered=False, maxRetransmits=0)
    win = pc.createDataChannel('windows', negotiated=True, id=8, ordered=True)
    pc.addTrack(AudioStreamTrack())
    frames = {'key': True, 'id': 0}

    @inp.on('message')
    def got(m):
        o = json.loads(m)
        t = o['type']
        st['counts'][t] = st['counts'].get(t, 0) + 1
        if t == 'ping': inp.send(json.dumps({'type': 'pong', 'seq': o['seq'], 'ts': o['ts']}))
        if t == 'requestidr': frames['key'] = True
        if t in ('linkstats', 'ping'):
            if st['counts'][t] % 10 == 1: log('msg', m)
        else: log('msg', m)

    @mot.on('message')
    def moved(m):
        st['counts']['motion'] = st['counts'].get('motion', 0) + 1
        if st['counts']['motion'] % 20 == 1: log('mouse', m)

    # Modo ventanas: hace de EnlacePC. El lienzo es el cuadro de prueba (256x256).
    wins = {101: {'id': 101, 'title': 'Claude', 'app': 'Claude', 'exe': 'claude.exe'},
            102: {'id': 102, 'title': 'Sin título: Bloc de notas', 'app': 'Bloc de notas', 'exe': 'notepad.exe'}}
    opened = {}
    # Y de MoonlightWeb: un video propio por ventana abierta, en su canal.
    streams, nxt = {}, [16]

    def sync_streams():
        for i in list(streams):
            if i not in opened:
                streams.pop(i)['dc'].close()
                wsend({'op': 'streamend', 'id': i})
        for i in opened:
            if i in streams: continue
            ch = nxt[0]
            nxt[0] += 1
            dc = pc.createDataChannel(f'enlace-win-{ch}', negotiated=True, id=ch, ordered=True, maxPacketLifeTime=500)
            streams[i] = {'dc': dc, 'id': 0, 'keys': 0}
            wsend({'op': 'stream', 'id': i, 'channel': ch, 'w': 256, 'h': 256})
            log('ventana', i, 'con video propio en el canal', ch)

    def wsend(o):
        if win.readyState == 'open': win.send(json.dumps(o))

    def layout():
        items = []
        for n, (i, (w, h)) in enumerate(opened.items()):
            k = min(240 / w, 240 / h)  # la ventana del PC toma la forma de la del iPad
            items.append({'id': i, 'title': wins[i]['title'], 'rect': [8, 8, round(w * k), round(h * k)], 'visible': True,
                          'popups': [], 'focused': n == len(opened) - 1})
        wsend({'op': 'layout', 'canvas': [256, 256], 'items': items})
        sync_streams()

    @win.on('message')
    def wgot(m):
        o = json.loads(m)
        op, i = o.get('op'), o.get('id')
        log('win', m[:160])
        if op == 'hello':
            log('OK' if 100 <= o.get('scale', 0) <= 300 else 'FALLO', 'escala de ventanas', o.get('scale'))
            wsend({'op': 'ready', 'canvas': [256, 256], 'work': [0, 0, 256, 240], 'scale': o.get('scale')})
        elif op == 'list':
            for n, w in enumerate(wins.values()):
                wsend({'op': 'window', 'window': dict(w, open=w['id'] in opened, minimized=False), 'index': n})
            wsend({'op': 'listend', 'count': len(wins)})
        elif op == 'apps':
            wsend({'op': 'apps', 'apps': [{'name': 'Bloc de notas', 'path': r'C:\Windows\notepad.exe'},
                                          {'name': 'Calculadora', 'path': r'C:\Windows\calc.exe'}], 'done': True})
        elif op in ('open', 'resize'):
            w, h = o.get('w', 0), o.get('h', 0)
            log('OK' if i in wins and 200 <= w <= 3000 and 150 <= h <= 3000 else 'FALLO', op, i, w, 'x', h)
            opened[i] = (w, h)
            layout()
        elif op == 'close':
            opened.pop(i, None)
            layout()
        elif op in ('show', 'focus'):
            layout()
        elif op == 'quit':
            opened.pop(i, None)
            wins.pop(i, None)
            wsend({'op': 'gone', 'id': i})
        elif op == 'keyframe':
            s = streams.get(i)
            if s:
                s['keys'] += 1
                if s['keys'] == 1: log('OK la ventana', i, 'pide su cuadro clave')
            else: log('FALLO cuadro clave de una ventana sin video', i)
        elif op == 'launch':
            wins[103] = {'id': 103, 'title': 'Calculadora', 'app': 'Calculadora', 'exe': 'calc.exe'}
            wsend({'op': 'appeared', 'window': dict(wins[103], open=False, minimized=False)})

    def send(data, key, dc=vid, count=frames):
        n = -(-len(data) // 500)
        ts = int(time.time() * 1000) & 0xffffffff
        for i in range(n):
            c = data[i * 500:(i + 1) * 500]
            dc.send(struct.pack('>IHHBII', count['id'], i, n, 1 if key else 0, len(c), ts) + c)
        count['id'] += 1

    async def pump():
        while vid.readyState != 'open' or inp.readyState != 'open': await asyncio.sleep(.05)
        log('OK canales abiertos')
        inp.send(json.dumps({'type': 'clipboardcaps', 'available': True}))
        inp.send(json.dumps({'type': 'enlacecaps', 'motion': 9, 'link': True}))
        inp.send(json.dumps({'type': 'windowscaps', 'available': True, 'channel': 8}))
        t0 = time.time()
        tick = 0
        while vid.readyState == 'open':
            send(F420 if time.time() - t0 < 8 else F444, True)
            tick += 1
            if tick % 3 == 0:
                for s in list(streams.values()):
                    if s['dc'].readyState == 'open': send(F420, True, s['dc'], s)
            await asyncio.sleep(1 / 30)
        log('canal de video cerrado')

    await w.send_json({'type': 'ice-config', 'iceServers': [], 'iceTimeoutMs': 10000})
    fp = None
    nonce = secrets.token_bytes(32)
    task = None
    async for m in w:
        if m.type != WSMsgType.TEXT: continue
        o = json.loads(m.data)
        if o['type'] == 'hello':
            log('OK' if o['key_id'] == st.get('kid') and o['protocol'] == 'MW-BIND-v1' else 'FALLO', 'hello')
            await pc.setLocalDescription(await pc.createOffer())
            # aiortc anuncia tres huellas; el host real, solo sha-256.
            sdp = '\r\n'.join(l for l in pc.localDescription.sdp.split('\r\n') if not re.match(r'a=fingerprint:sha-(384|512)', l))
            fp = re.search(r'a=fingerprint:sha-256 (\S+)', sdp).group(1).upper()
            sig = sign(framed(['MW-BIND-v1|host', HOST, o['key_id'], base64.b64decode(o['nonce']), fp]))
            await w.send_json({'type': 'sdp', 'sdp': sdp, 'sig': sig, 'nonce': b64(nonce), 'host_id': HOST})
        elif o['type'] == 'sdp':
            theirs = re.search(r'a=fingerprint:sha-256 (\S+)', o['sdp']).group(1).upper()
            if st.get('bad'): log('FALLO: la app respondio a un impostor')
            log('OK' if verify(o['sig'], framed(['MW-BIND-v1|browser', HOST, nonce, fp, theirs])) else 'FALLO', 'firma de la respuesta')
            log('OK' if 'stereo=1' in o['sdp'] else 'FALLO', 'opus estereo')
            await pc.setRemoteDescription(RTCSessionDescription(o['sdp'], 'answer'))
            task = asyncio.ensure_future(pump())
        elif o['type'] == 'ice':
            c = candidate_from_sdp(o['candidate'].split(':', 1)[1])
            c.sdpMid = o['mid']
            c.sdpMLineIndex = 0
            if c.protocol == 'udp': await pc.addIceCandidate(c)
    log('ws cerrado', w.close_code)
    st['keep'] = st.get('keep', []) + [pc, task]
    return w


app = web.Application()
app.add_routes([
    web.post('/api/auth/validate', validate), web.get('/api/hosts', hosts), web.get(f'/api/hosts/{UUID}/apps', apps),
    web.post(f'/api/hosts/{UUID}/launch-proof', proof), web.post(f'/api/hosts/{UUID}/start', start), web.post(f'/api/hosts/{UUID}/quit', quit_),
    web.post('/api/logs/client', clientlog), web.get('/ws', ws)])
c = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
c.load_cert_chain('cert.pem', 'key.pem')
web.run_app(app, host=ADDR, port=8443, ssl_context=c, print=None)
