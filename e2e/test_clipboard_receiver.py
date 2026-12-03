import base64
import ctypes
import hashlib
import http.client
import json
from functools import partial
from pathlib import Path
import ssl
from tempfile import TemporaryDirectory
from threading import Thread
import unittest

from scripts import clipboard_receiver as receiver


class FileClipboardTests(unittest.TestCase):
    def test_https_batch(self):
        with TemporaryDirectory() as work:
            folder = Path(work)
            token, cert, key = receiver.credentials(folder)
            destination = folder / "received"
            destination.mkdir()
            published = []
            handler = partial(receiver.Receiver, token=token, destination=destination, publish=published.extend)
            server_context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            server_context.load_cert_chain(cert, key)
            with receiver.Server(("127.0.0.1", 0), handler, server_context) as server:
                thread = Thread(target=server.serve_forever, daemon=True)
                thread.start()
                try:
                    def request(method, auth=True, body=None, files=None):
                        context = ssl.create_default_context(cafile=str(cert))
                        context.check_hostname = False
                        client = http.client.HTTPSConnection("127.0.0.1", server.server_port, context=context)
                        try:
                            client.connect()
                            actual = hashlib.sha256(client.sock.getpeercert(binary_form=True)).digest()
                            expected = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text("ascii"))).digest()
                            self.assertEqual(actual, expected)
                            headers = {"Authorization": "Bearer " + (token.decode() if auth else "invalid")}
                            if files is not None:
                                headers["X-Enlace-Manifest"] = base64.b64encode(json.dumps(files).encode()).decode()
                            client.request(method, receiver.PATH, body, headers)
                            reply = client.getresponse()
                            reply.read()
                            return reply.status
                        finally:
                            client.close()

                    self.assertEqual(request("GET", auth=False), 401)
                    self.assertEqual(request("GET"), 204)
                    files = [{"name": "informe á.pdf", "size": 3}, {"name": "informe á.pdf", "size": 2},
                             {"name": "../CON.txt", "size": 0}]
                    self.assertEqual(request("POST", auth=False, body=b"abcde", files=files), 401)
                    self.assertEqual(request("POST", body=b"short", files=[{"name": "file", "size": 8}]), 400)
                    self.assertFalse(list(destination.iterdir()))
                    self.assertEqual(request("POST", body=b"abcde", files=files), 204)
                    self.assertEqual([p.read_bytes() for p in published], [b"abc", b"de", b""])
                    self.assertEqual([p.name for p in published][:2], ["informe á.pdf", "informe á (2).pdf"])
                    self.assertTrue(all(p.parent.parent == destination for p in published))
                    self.assertEqual(receiver.unique_name("CON.txt", set()), "_CON.txt")
                finally:
                    server.shutdown()
                    thread.join()

    def test_windows_reads_file_list(self):
        paths = [r"C:\Enlace\informe á.pdf", r"C:\Enlace\foto.png"]
        buffer = ctypes.create_string_buffer(receiver.drop_data(paths))
        shell = ctypes.WinDLL("shell32")
        drag_query = shell.DragQueryFileW
        drag_query.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_wchar_p, ctypes.c_uint]
        drag_query.restype = ctypes.c_uint
        self.assertEqual(drag_query(buffer, 0xFFFFFFFF, None, 0), 2)
        for index, path in enumerate(paths):
            value = ctypes.create_unicode_buffer(260)
            self.assertEqual(drag_query(buffer, index, value, 260), len(path))
            self.assertEqual(value.value, path)


if __name__ == "__main__":
    unittest.main()
