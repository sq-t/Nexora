"""Local HTTP CONNECT fixture for the real core. No outbound socket."""
import socketserver, threading, time, subprocess
from pathlib import Path
root = Path(__file__).resolve().parents[1]
lock = threading.Lock()
counts = {}
active = peak = 0
class Proxy(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(4)
        request = self.rfile.readline()
        tls = request.startswith(b'CONNECT 127.0.0.1:443 ')
        assert tls or request.startswith(b'CONNECT 127.0.0.1:1 '), request
        while self.rfile.readline().strip():
            pass
        self.wfile.write(b'HTTP/1.1 200 Connection established\r\n\r\n')
        if tls:
            header = self.rfile.read(5)
            assert header[:1] == b'\x16'
            self.rfile.read(int.from_bytes(header[3:5], 'big'))
            return
        # A slow first response must not be included in the reused-connection delay.
        for turn, seconds in enumerate((.45, .03)):
            request = self.rfile.readline()
            assert request.startswith(b'HEAD /'), request
            path = request.split()[1]
            if turn == 0:
                first_path = path
            assert first_path == path
            while self.rfile.readline().strip():
                pass
            if path == b'/paired':
                if not turn:
                    with lock:
                        counts[path] = counts.get(path, 0) + 1
                        first = counts[path] <= 2
                    if first:
                        self.wfile.write(b'HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n')
                        return
                time.sleep(.02)
            if not turn and path in (b'/temporary', b'/outage', b'/stability', b'/cancel'):
                global active, peak
                with lock:
                    counts[path] = counts.get(path, 0) + 1
                    attempt = counts[path]
                    active += 1
                    peak = max(peak, active)
                time.sleep(.05)
                with lock:
                    active -= 1
                if path != b'/temporary' or attempt <= 4:
                    self.wfile.write(b'HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n')
                    return
                time.sleep(.01)
            if path == b'/temporary' and turn:
                time.sleep(.02)
            if path == b'/close' and not turn:
                self.wfile.write(b'HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n')
                return
            if path == b'/drop' and turn:
                return
            if (path == b'/bad-warmup' and not turn) or (path == b'/bad-result' and turn):
                self.wfile.write(b'HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\n\r\n')
                return
            if path == b'/ping':
                time.sleep(seconds)
            self.wfile.write(b'HTTP/1.1 204 No Content\r\nConnection: keep-alive\r\n\r\n')
with socketserver.ThreadingTCPServer(('127.0.0.1',0),Proxy) as server:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    subprocess.run([root/'build/NodeTests',str(server.server_address[1])],cwd=root,check=True,timeout=25)
    server.shutdown()
    assert counts == {b'/temporary':8, b'/outage':6, b'/stability':12, b'/cancel':4, b'/paired':6}, counts
    assert 1 <= peak <= 2, peak
