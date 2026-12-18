"""Verify both passes of a real batch on a loopback-only Trojan TLS server."""
import hashlib
from pathlib import Path
import socketserver
import ssl
import subprocess
import tempfile
import threading

root = Path(__file__).resolve().parents[1]
first_writes = []
lock = threading.Lock()
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
header = hashlib.sha224(b"test").hexdigest().encode() + b"\r\n\x01\x01\x7f\0\0\x01\x01\xbb\r\n"


class Tunnel(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(5)
        with context.wrap_socket(self.request, server_side=True) as stream:
            # OpenSSL reads at most one decrypted TLS record per recv.
            data = stream.recv(16384)
            assert data.startswith(header)
            hello = data[len(header):]
            if not hello:
                hello = stream.recv(16384)
            assert hello[:1] == b"\x16"
            combined = len(data) > len(header)
            with lock:
                first_writes.append(combined)
            if combined:
                # TLS handshake_failure is a real response, never a zero-byte EOF.
                stream.sendall(b"\x15\x03\x03\x00\x02\x02\x28")


with tempfile.TemporaryDirectory() as temp, socketserver.ThreadingTCPServer(("127.0.0.1", 0), Tunnel) as server:
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048",
                    "-nodes", "-days", "1", "-subj", "/CN=local.test", "-keyout", "key.pem",
                    "-out", "cert.pem"], cwd=temp, check=True, stderr=subprocess.DEVNULL)
    cert = Path(temp) / "cert.pem"
    context.load_cert_chain(cert, Path(temp) / "key.pem")
    pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        subprocess.run([root/"build/NodeTests", str(server.server_address[1]), pin],
                       check=True, cwd=root, timeout=30)
    finally:
        server.shutdown()
    assert first_writes == [False, False, True, True], first_writes
