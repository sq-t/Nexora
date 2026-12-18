"""Synthetic routing to local TCP, UDP and HTTP CONNECT endpoints only."""
import socket
import subprocess
import tempfile
import threading

def echo(client):
    while data := client.recv(65535):
        client.sendall(data)

def tcp(s):
    client, _ = s.accept()
    with client:
        echo(client)

def proxy(s):
    client, _ = s.accept()
    with client:
        src = client.makefile("rb")
        assert src.readline().startswith(b"CONNECT intranet.corp.invalid:443 ")
        while src.readline().strip():
            pass
        client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
        client.sendall(src.read(6))

def udp(s):
    data, origin = s.recvfrom(65535)
    s.sendto(data, origin)

def run(f,s):
    try:
        f(s)
    except OSError:
        pass

with socket.socket() as a, socket.socket(type=socket.SOCK_DGRAM) as b, socket.socket() as c, tempfile.TemporaryDirectory() as folder:
    for f,s in [(tcp,a),(udp,b),(proxy,c)]:
        s.bind(('127.0.0.1',0))
        if s != b:
            s.listen()
        threading.Thread(target=run,args=(f,s),daemon=True).start()
    subprocess.run(['build/native/flow-tests',folder,*[str(s.getsockname()[1]) for s in [a,b,c]]],check=True,timeout=20)
