"""Receive files from Enlace and put their paths on the Windows clipboard."""

import argparse
import base64
import ctypes
from ctypes import wintypes
import datetime as dt
from functools import partial
import hashlib
import hmac
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import BoundedSemaphore
import time
import uuid

MAX_BYTES = 256 * 1024 * 1024
MAX_FILES = 32
PATH = "/clipboard/files"
ROOT = Path(os.environ.get("LOCALAPPDATA", Path.home())) / "Enlace" / "FileClipboard"


class DropFiles(ctypes.Structure):
    _fields_ = [
        ("pFiles", wintypes.DWORD), ("pt", wintypes.POINT),
        ("fNC", wintypes.BOOL), ("fWide", wintypes.BOOL),
    ]


def drop_data(paths):
    header = DropFiles(ctypes.sizeof(DropFiles), wintypes.POINT(), False, True)
    return bytes(header) + ("\0".join(map(str, paths)) + "\0\0").encode("utf-16-le")


def publish_clipboard(paths):
    user = ctypes.WinDLL("user32", use_last_error=True)
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    user.CreateWindowExW.argtypes = [
        wintypes.DWORD, wintypes.LPCWSTR, wintypes.LPCWSTR, wintypes.DWORD,
        ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wintypes.HWND,
        wintypes.HMENU, wintypes.HINSTANCE, ctypes.c_void_p,
    ]
    user.CreateWindowExW.restype = wintypes.HWND
    user.DestroyWindow.argtypes = [wintypes.HWND]
    user.OpenClipboard.argtypes = [wintypes.HWND]
    user.SetClipboardData.argtypes = [wintypes.UINT, wintypes.HANDLE]
    user.SetClipboardData.restype = wintypes.HANDLE
    user.RegisterClipboardFormatW.argtypes = [wintypes.LPCWSTR]
    user.RegisterClipboardFormatW.restype = wintypes.UINT
    kernel.GlobalAlloc.argtypes = [wintypes.UINT, ctypes.c_size_t]
    kernel.GlobalAlloc.restype = wintypes.HGLOBAL
    kernel.GlobalLock.argtypes = [wintypes.HGLOBAL]
    kernel.GlobalLock.restype = ctypes.c_void_p
    kernel.GlobalUnlock.argtypes = [wintypes.HGLOBAL]
    kernel.GlobalFree.argtypes = [wintypes.HGLOBAL]
    kernel.GlobalFree.restype = wintypes.HGLOBAL

    owner = user.CreateWindowExW(0, "STATIC", "Enlace", 0, 0, 0, 0, 0, None, None, None, None)
    if not owner:
        raise ctypes.WinError(ctypes.get_last_error())
    handles = {}

    def allocate(format_id, data):
        handle = kernel.GlobalAlloc(0x0002, len(data))
        if not handle:
            raise ctypes.WinError(ctypes.get_last_error())
        handles[format_id] = handle
        address = kernel.GlobalLock(handle)
        if not address:
            raise ctypes.WinError(ctypes.get_last_error())
        ctypes.memmove(address, data, len(data))
        kernel.GlobalUnlock(handle)

    try:
        allocate(15, drop_data(paths))
        effect = user.RegisterClipboardFormatW("Preferred DropEffect")
        if effect:
            allocate(effect, (1).to_bytes(4, "little"))
        for _ in range(20):
            if user.OpenClipboard(owner):
                break
            time.sleep(0.025)
        else:
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            # SetClipboardData takes ownership of each successful allocation.
            if not user.EmptyClipboard() or not user.SetClipboardData(15, handles[15]):
                raise ctypes.WinError(ctypes.get_last_error())
            del handles[15]
            if effect and user.SetClipboardData(effect, handles[effect]):
                del handles[effect]
        finally:
            user.CloseClipboard()
    finally:
        for handle in handles.values():
            kernel.GlobalFree(handle)
        user.DestroyWindow(owner)


def unique_name(name, used):
    name = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", name.strip()).rstrip(". ")[:110].rstrip(". ") or "Archivo"
    stem, suffix = os.path.splitext(name)
    if re.fullmatch(r"CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]", name.split(".")[0], re.I):
        stem = "_" + stem
    candidate = stem + suffix
    number = 2
    while candidate.casefold() in used:
        candidate = f"{stem} ({number}){suffix}"
        number += 1
    used.add(candidate.casefold())
    return candidate


def manifest(raw, length):
    if len(raw) > 48000 or not length.isascii() or not length.isdecimal():
        raise ValueError("Cabeceras inválidas.")
    files = json.loads(base64.b64decode(raw, validate=True))
    if not isinstance(files, list) or not 1 <= len(files) <= MAX_FILES:
        raise ValueError("Número de archivos inválido.")
    seen = set()
    result = []
    total = 0
    for file in files:
        if not isinstance(file, dict) or not isinstance(file.get("name"), str):
            raise ValueError("Nombre inválido.")
        size = file.get("size")
        if type(size) is not int or size < 0:
            raise ValueError("Tamaño inválido.")
        total += size
        if total > MAX_BYTES:
            raise OverflowError("La transferencia supera 256 MB.")
        result.append((unique_name(file["name"], seen), size))
    if total != int(length):
        raise ValueError("El tamaño no coincide.")
    return result


class Receiver(BaseHTTPRequestHandler):
    def __init__(self, *args, token, destination, publish, **kwargs):
        self.token = token
        self.destination = destination
        self.publish = publish
        super().__init__(*args, **kwargs)

    def log_request(self, code="-", size="-"):
        pass

    def authenticated(self):
        supplied = self.headers.get("Authorization", "").encode("utf-8")
        return hmac.compare_digest(supplied, b"Bearer " + self.token)

    def do_GET(self):
        if self.path != PATH:
            return self.send_error(404)
        self.send_response(204 if self.authenticated() else 401)
        self.end_headers()

    def do_POST(self):
        if self.path != PATH:
            return self.send_error(404)
        if not self.authenticated():
            return self.send_error(401)
        if self.headers.get("Transfer-Encoding") or len(self.headers.get_all("Content-Length", [])) > 1:
            return self.send_error(400)
        try:
            files = manifest(self.headers["X-Enlace-Manifest"] or "", self.headers["Content-Length"] or "")
        except OverflowError:
            return self.send_error(413)
        except (UnicodeError, ValueError, TypeError, RecursionError):
            return self.send_error(400)
        batch = self.destination / uuid.uuid4().hex
        batch.mkdir()
        paths = []
        try:
            for name, size in files:
                path = batch / name
                paths.append(path)
                with path.open("xb") as f:
                    while size:
                        block = self.rfile.read(min(size, 64 * 1024))
                        if not block:
                            raise EOFError()
                        f.write(block)
                        size -= len(block)
            self.publish(paths)
        except (OSError, EOFError, UnicodeError):
            shutil.rmtree(batch, ignore_errors=True)
            return self.send_error(500)
        self.send_response(204)
        self.end_headers()


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address, handler, context):
        self.context = context
        self.clients = BoundedSemaphore(4)
        super().__init__(address, handler)

    def get_request(self):
        sock, address = super().get_request()
        sock.settimeout(3)
        try:
            secured = self.context.wrap_socket(sock, server_side=True)
            secured.settimeout(30)
            return secured, address
        except OSError:
            sock.close()
            raise

    def process_request(self, request, address):
        if self.clients.acquire(blocking=False):
            try:
                super().process_request(request, address)
            except Exception:
                self.clients.release()
                raise
        else:
            self.shutdown_request(request)

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.clients.release()


def credentials(root):
    token_file = root / "token"
    cert_file = root / "cert.pem"
    key_file = root / "key.pem"
    root.mkdir(parents=True, exist_ok=True)
    if not token_file.exists():
        with token_file.open("xb") as file:
            file.write(secrets.token_urlsafe(32).encode("ascii"))
    if not cert_file.exists() or not key_file.exists():
        from cryptography import x509
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import ec
        from cryptography.x509.oid import NameOID

        key = ec.generate_private_key(ec.SECP256R1())
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Enlace File Clipboard")])
        now = dt.datetime.now(dt.timezone.utc)
        cert = (x509.CertificateBuilder()
                .subject_name(name).issuer_name(name).public_key(key.public_key())
                .serial_number(x509.random_serial_number())
                .not_valid_before(now - dt.timedelta(days=1)).not_valid_after(now + dt.timedelta(days=730))
                .sign(key, hashes.SHA256()))
        key_file.write_bytes(key.private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
        cert_file.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    return token_file.read_bytes(), cert_file, key_file


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--listen", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=47996)
    parser.add_argument("--invite", metavar="IP", help="Muestra la invitación para esta IP y termina.")
    args = parser.parse_args()
    token, cert, key = credentials(ROOT)
    if args.invite:
        address = ipaddress.IPv4Address(args.invite)
        fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text("ascii"))).hexdigest()
        print(f"https://{address}:{args.port}/#{fingerprint}.{token.decode('ascii')}")
        return
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(cert, key)
    destination = ROOT / "received"
    destination.mkdir(exist_ok=True)
    old = time.time() - 7 * 86400
    for batch in destination.iterdir():
        if re.fullmatch(r"[0-9a-f]{32}", batch.name) and batch.is_dir() and not batch.is_symlink() and batch.stat().st_mtime < old:
            shutil.rmtree(batch, ignore_errors=True)
    handler = partial(Receiver, token=token, destination=destination, publish=publish_clipboard)
    with Server((args.listen, args.port), handler, context) as server:
        print(f"Receptor de Enlace escuchando en {args.listen}:{args.port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
