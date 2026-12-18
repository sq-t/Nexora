import datetime
import hashlib
from pathlib import Path
import plistlib
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bundle

app = Path((bundle.OUT/"preview-path").read_text())
contents = app/"Contents"
extension, = (contents/"Library/SystemExtensions").glob("*.systemextension")
identifier = plistlib.loads((contents/"Info.plist").read_bytes())["CFBundleIdentifier"]
meta = plistlib.loads((extension/"Contents/Info.plist").read_bytes())
assert meta["CFBundleIdentifier"] == identifier+".network"
assert meta["NetworkExtension"]["NEProviderClasses"] == bundle.NE_CLASS
assert not (contents/"Resources/Network").exists()
assert set(f.name for f in (contents/"MacOS").iterdir()) == {"Nexora","mihomo"}
assert not any(f.suffix in {".enc",".ovpn",".pem",".key",".json",".yaml",".csv",".log"} for f in contents.rglob("*"))
assert b"osascript" not in (contents/"MacOS/Nexora").read_bytes()
subprocess.run(["codesign","--verify","--strict","--deep",app],check=True)
print("PASS · verified isolated app, single extension, no admin script or local configuration")
identity = hashlib.sha1(b"demo").hexdigest().upper()
for is_ext in [True,False]:
    grants = bundle.entitlements("TESTTEAMID",identifier + (".network" if is_ext else ""), identifier, is_ext)
    mock = {"ExpirationDate":datetime.datetime.utcnow()+datetime.timedelta(days=1),"ProvisionsAllDevices":True,
            "DeveloperCertificates":[b"demo"],"Entitlements":grants}
    bundle.validate(mock,grants,identity)
    for change in [{"Entitlements":dict(grants,**{bundle.NE:["dns-proxy"]})},
                   {"ExpirationDate":datetime.datetime(2000,1,1)},{"ProvisionsAllDevices":False},
                   {"DeveloperCertificates":[b"another"]}]:
        try:
            bundle.validate({**mock,**change},grants,identity)
        except SystemExit:
            continue
        raise AssertionError("unexpectedly accepted invalid profile")
print("PASS · profile validation rejects expired, mismatched, incomplete and development profiles")
