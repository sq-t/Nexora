"""Offline distribution checks. Never upload, sign, install, or activate anything."""
import hashlib
from pathlib import Path
import plistlib
import sys
import tempfile
from unittest.mock import patch
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bundle
import distribution as dist


def denied(call, *args):
    try:
        call(*args)
    except SystemExit:
        return
    raise AssertionError("expected a release gate to stop this operation")


preview = Path((bundle.OUT/"preview-path").read_text())
denied(dist.native_contents,preview)
with tempfile.TemporaryDirectory() as temp:
    work = Path(temp)
    app = work/"Nexora.app"
    p = app/"Contents/Info.plist"
    p.parent.mkdir(parents=True)
    p.write_bytes(plistlib.dumps({"CFBundleShortVersionString":"0.4.1","CFBundleVersion":"28"}))
    denied(dist.native_contents,app)
    print("PASS · legacy and verification bundles excluded from distribution")

    base, team = "com.example.nexora", "EXAMPLETEA"
    key = hashlib.sha1(b"test").hexdigest().upper()
    a,b = work/"one.provisionprofile", work/"two.provisionprofile"
    docs = {f:{"DeveloperCertificates":[b"test"],"Entitlements":bundle.entitlements(
        team,base+suffix,base,bool(suffix))} for f,suffix in [(a,""),(b,".network")]}
    with patch.object(bundle,"read_profile",side_effect=docs.__getitem__):
        assert bundle.discover({key:team},[b,a]) == (base,team,key,a,b)
        denied(bundle.discover,{key:"OTHERTEAM1"},[a,b])
        denied(bundle.discover,{key:team},[a,a])
        denied(bundle.discover,{key:team},[a])
    print("PASS · profile order, team, identity and matching app IDs")

    image = work/dist.NAME
    image.write_bytes(b"mock")
    (work/"pending.sha256").write_text(dist.digest(image))
    request = str(uuid.uuid4())
    with patch.object(dist,"verify_code"), patch.object(dist,"verify_app"), \
         patch.object(dist,"notary") as service, patch.object(dist,"run") as run, \
         patch.object(dist,"ROOT",work), patch.object(dist,"print"):
        service.return_value = {"id":request}
        dist.publish(app,base,team,key,True)
        denied(dist.publish,app,base,team,key,True)
        assert service.call_count == 1
        image.write_bytes(b"changed")
        denied(dist.publish,app,base,team,key,False)
        assert service.call_count == 1
        image.write_bytes(b"mock")
        for status in ["In Progress","Invalid"]:
            service.return_value = {"id":request,"status":status}
            denied(dist.publish,app,base,team,key,False)
            assert not (work/"dist").exists()
        service.return_value = {"id":request,"status":"Accepted"}
        dist.publish(app,base,team,key,False)
        assert (work/"dist"/request/dist.NAME).read_bytes() == b"mock"
        assert any(c.args[:3] == ("xcrun","stapler","validate") for c in run.call_args_list)
        assert any(c.args[:2] == ("syspolicy_check","distribution") for c in run.call_args_list)
    print("PASS · mocked notary states, duplicate and changed-image rejection, final checks")
