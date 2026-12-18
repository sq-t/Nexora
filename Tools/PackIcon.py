from pathlib import Path
import struct,sys
def chunk(key,data):
    return key.encode()+struct.pack(">I",len(data)+8)+data
parts=[]
for edge,types in [(16,('icp4','ic11')),(32,('icp5','ic12')),(128,('ic07','ic13')),(256,('ic08','ic14')),(512,('ic09','ic10'))]:
    for scale,tag in zip(['','@2x'],types):
        name=f'icon_{edge}x{edge}{scale}.png'
        parts.append(chunk(tag,(Path('build/Nexora.iconset')/name).read_bytes()))
Path(sys.argv[1]).write_bytes(chunk('icns',b''.join(parts)))
