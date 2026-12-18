"""Exercise the bundled AnyTLS client and server without an external network."""
import hashlib
import http.server
import json
import socket
import ssl
import subprocess
import tempfile
import threading
import time
from pathlib import Path

root = Path(__file__).resolve().parents[1]


class Target(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    calls = 0

    def do_HEAD(self):
        assert self.path == "/ping"
        Target.calls += 1
        self.send_response(204)
        self.end_headers()

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory(dir="/private/tmp") as temp, \
        http.server.ThreadingHTTPServer(("127.0.0.1", 0), Target) as target:
    threading.Thread(target=target.serve_forever, daemon=True).start()
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048",
                    "-nodes", "-days", "1", "-subj", "/CN=local.test",
                    "-keyout", "key.pem", "-out", "cert.pem"], cwd=temp,
                   check=True, stderr=subprocess.DEVNULL)
    cert = ssl.PEM_cert_to_DER_cert((Path(temp) / "cert.pem").read_text())
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    config = {
        "listeners": [{"type": "anytls", "name": "fixture", "listen": "127.0.0.1",
                       "port": port, "users": {"test": "token"},
                       "certificate": "cert.pem", "private-key": "key.pem"}],
        "rules": ["IP-CIDR,127.0.0.1/32,DIRECT,no-resolve", "MATCH,REJECT"],
        "tun": {"enable": False},
    }
    proc = subprocess.Popen([root/"Vendor/mihomo-nexora", "-d", temp, "-f", "/dev/stdin"],
                            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
    try:
        proc.stdin.write(json.dumps(config).encode())
        proc.stdin.close()
        for _ in range(60):
            assert proc.poll() is None
            try:
                socket.create_connection(("127.0.0.1", port), timeout=.2).close()
                break
            except OSError:
                time.sleep(.05)
        else:
            raise RuntimeError("AnyTLS fixture unavailable")
        subprocess.run([root/"build/NodeTests", str(port), hashlib.sha256(cert).hexdigest(),
                        str(target.server_port)], check=True, cwd=root, timeout=90)
        assert Target.calls == 34, Target.calls
    finally:
        proc.terminate()
        proc.wait(timeout=5)
        target.shutdown()
