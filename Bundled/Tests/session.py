"""Unix sockets only. No service installation or network changes."""
import array
import os
import platform
from pathlib import Path
import re
import socket
import subprocess as sp
import tempfile
import time

arch = os.environ.get("NX_ARCH",platform.machine())
if arch not in ("arm64","x86_64"):
    raise SystemExit("Unsupported test architecture")
base = Path("build/bundled").resolve()/arch
app = base/"TestApp"
pin = re.search(r"CDHash=(\w+)",sp.check_output(
    ["codesign","-d","--verbose=4",app],stderr=sp.STDOUT,text=True))[1]


def exact(client,count):
    data = client.recv(count,socket.MSG_WAITALL)
    assert len(data) == count, data
    return data


def test(mode):
    with tempfile.TemporaryDirectory(dir="/private/tmp") as temp, socket.socket(socket.AF_UNIX) as service:
        path = temp+"/test.sock"
        service.bind(path)
        service.listen(1)
        service.settimeout(6)
        proc = sp.Popen([app,path,base/"TestClient",temp],stdout=sp.PIPE,stdin=sp.PIPE)
        try:
            conn,_ = service.accept()
            with conn:
                conn.settimeout(6)
                sp.run([base/"TestPeer",str(conn.fileno()),pin],pass_fds=[conn.fileno()],check=True,timeout=6)
                conn.sendall(b"A")
                assert exact(conn,1) == b"B"
                with open(os.devnull,"rb") as mock:
                    conn.sendmsg([b"F"],[(socket.SOL_SOCKET,socket.SCM_RIGHTS,array.array("i",[mock.fileno()]))])
                n = int.from_bytes(exact(conn,4),"big")
                assert exact(conn,n) == b"split\nR192.0.2.4/32"
                assert exact(conn,1) == b"G"
                conn.sendall(b"R")
                for domain in (b"one.example", b"two.example"):
                    n = int.from_bytes(exact(conn,4),"big")
                    assert exact(conn,n) == b"split\nR198.18.0.0/16\nD" + domain
                    conn.sendall(b"R")
                    time.sleep(.05)
                assert proc.stdout.readline() == b"READY\n"
                pid = int((Path(temp)/"pid").read_text())
                if mode == "quit":
                    proc.kill()
                elif mode == "peer":
                    conn.shutdown(socket.SHUT_RDWR)
                else:
                    proc.stdin.close()
                assert conn.recv(1) == b""
                if mode == "peer":
                    proc.stdin.close()
            proc.wait(timeout=6)
            for _ in range(100):
                try:
                    os.kill(pid,0)
                except ProcessLookupError:
                    print("PASS · signed client, rejected incorrect pin/uid, private payload, cleanup", mode)
                    return
                time.sleep(0.04)
            raise AssertionError("Mock core survived")
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=4)


for scenario in ["stop","stop","quit","peer"]:
    test(scenario)
