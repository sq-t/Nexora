"""Ensure an ordinary socket can never trigger route activation."""
import os, socket, json, subprocess, time, select, sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
d=root/'build'
config=json.loads((d/'five.json').read_text())
a,b=socket.socketpair(socket.AF_UNIX,socket.SOCK_DGRAM)
config['tun'].update({'auto-detect-interface':False,'file-descriptor':a.fileno()})
config['log-level']='info'
proc=subprocess.Popen([str(root/'Nexora.app/Contents/Resources/mihomo'),'-d',str(d),'-f','/dev/stdin'],pass_fds=(a.fileno(),),stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
try:
    proc.stdin.write(json.dumps(config).encode())
    proc.stdin.close()
    buf=b''
    deadline=time.monotonic()+8
    while time.monotonic()<deadline:
        if select.select([proc.stdout],[],[],1)[0]:
            chunk=os.read(proc.stdout.fileno(),16384)
            if not chunk:break
            buf+=chunk
            if b'Start TUN listening error:' in buf:break
    assert b'[TUN] Tun adapter listening at:' not in buf
    assert b'Start TUN listening error:' in buf,buf
    print('PASS · Invalid tunnel descriptor rejected before route setup')
finally:
    if proc.poll() is None:proc.terminate()
    proc.wait(timeout=5)
    a.close()
    b.close()
