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
    if r.headers.get('Origin') != 'https://localhost:8443': log('FALLO Origin', r.headers.get('Origin'))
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

    def send(data, key):
        n = -(-len(data) // 500)
        ts = int(time.time() * 1000) & 0xffffffff
        for i in range(n):
            c = data[i * 500:(i + 1) * 500]
            vid.send(struct.pack('>IHHBII', frames['id'], i, n, 1 if key else 0, len(c), ts) + c)
        frames['id'] += 1

    async def pump():
        while vid.readyState != 'open' or inp.readyState != 'open': await asyncio.sleep(.05)
        log('OK canales abiertos')
        inp.send(json.dumps({'type': 'clipboardcaps', 'available': True}))
        t0 = time.time()
        while vid.readyState == 'open':
            send(F420 if time.time() - t0 < 8 else F444, True)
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
web.run_app(app, host='127.0.0.1', port=8443, ssl_context=c, print=None)
