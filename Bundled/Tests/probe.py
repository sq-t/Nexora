"""Run the request test against a disposable loopback HTTP server only."""
import http.server
import os
import platform
import subprocess
import threading


class Handler(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self):
        hits.append(self.path)
        self.send_response(302)
        self.send_header("Location", "/unexpected")
        self.end_headers()


hits = []
arch = os.environ.get("NX_ARCH", platform.machine())
with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([f"build/bundled/{arch}/PreferenceTests"], check=True, timeout=22,
                   env=dict(os.environ, NX_TEST_HTTP_PORT=str(server.server_port)))
    server.shutdown()
    assert hits == ["/check"], hits
