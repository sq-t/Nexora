"""Read-only audit of an expanded Installer payload. Never registers a job."""
from pathlib import Path
import hashlib
import plistlib
import re
import subprocess as sp
import sys
import tempfile
import zipfile
from xml.etree import ElementTree

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import package as pkg

stage = Path(pkg.CURRENT.read_text())
image = stage/pkg.IMAGE
installer = stage/"image"/pkg.PACKAGE
assert list(installer.parent.iterdir()) == [installer]
assert stage.resolve().parent == pkg.OUT.resolve()
assert pkg.sha(pkg.CORE) == pkg.MANIFEST.read_text().split()[0]
with tempfile.TemporaryDirectory(dir=stage) as d:
    target = Path(d)/"installed"
    sp.run(["pkgutil","--expand-full",installer,target],check=True)
    distribution = ElementTree.parse(target/"Distribution")
    assert distribution.find("options").get("hostArchitectures") == pkg.ARCH
    assert distribution.find("volume-check/allowed-os-versions/os-version").get("min") == "13.0"
    for lang,cpu in pkg.CPU.items():
        welcome = (target/"Resources"/(lang+".lproj")/"Welcome.html").read_text()
        assert cpu in welcome and "macOS 13" in welcome
    expanded = target/"Routing.pkg"
    payload = expanded/"Payload"
    assert [p.name for p in target.glob("*.pkg")] == ["Routing.pkg"]
    assert {p.name for p in (expanded/"Scripts").iterdir()} == {"preinstall","postinstall"}
    for script in ["preinstall","postinstall"]:
        assert pkg.sha(expanded/"Scripts"/script) == pkg.sha(pkg.ROOT/"Bundled/Scripts"/script)
    assert all(not p.is_symlink() for p in payload.rglob("*"))
    paths = {str(p.relative_to(payload)) for p in payload.rglob("*") if p.is_file()}
    app = payload/"Applications/Nexora.app"
    contents = app/"Contents"
    service = payload/"Library/PrivilegedHelperTools"/pkg.JOB
    job = payload/"Library/LaunchDaemons"/(pkg.JOB+".plist")
    assert paths == {"Applications/Nexora.app/Contents/"+f for f in [
        "Info.plist","MacOS/Nexora","_CodeSignature/CodeResources",
        "Resources/Network","Resources/Nexora.icns","Resources/Mark.png","Resources/mihomo",
        "Resources/Country.mmdb","Resources/geosite.dat","Resources/Mihomo-LICENSE.txt",
        "Resources/Mihomo-Source.zip","Resources/en.lproj/Localizable.strings","Resources/zh-Hans.lproj/Localizable.strings"
    ]} | {str(service.relative_to(payload)),str(job.relative_to(payload))}
    for item in paths:
        assert pkg.sha(payload/item) == pkg.sha(stage/"root"/item),item
    with zipfile.ZipFile(contents/"Resources/Mihomo-Source.zip") as z:
        assert z.testzip() is None
        assert "Core/LICENSE" in z.namelist()
        assert z.read("Core/"+pkg.MANIFEST.name) == pkg.MANIFEST.read_bytes()
        assert ("Core/rebuild.sh "+pkg.ARCH).encode() in z.read("README.txt")
        assert all(name.startswith(("Core/","Data/")) or name=="README.txt" for name in z.namelist())
    meta = plistlib.loads((contents/"Info.plist").read_bytes())
    assert (meta["NXDistribution"],meta["CFBundleIdentifier"],meta["CFBundleShortVersionString"]) == ("Bundled",pkg.ID,pkg.VERSION)
    assert meta["CFBundleVersion"] == pkg.BUILD and meta["LSMinimumSystemVersion"] == "13.0"
    for binary in (contents/"MacOS/Nexora",service,contents/"Resources/Network",contents/"Resources/mihomo"):
        minimum = pkg.check_binary(binary)
        print("PASS ·",binary.name,pkg.ARCH,"minimum macOS",minimum)
    assert "HelperSHA256" not in meta
    print("PASS · single 0.5.1 installer, exact payload, no profiles, credentials or legacy app")
    for path in [app,service,contents/"Resources/Network",contents/"Resources/mihomo"]:
        sp.run(["codesign","--verify","--deep","--strict",path],check=True)
    sig = sp.check_output(["codesign","-d","--verbose=4",app],stderr=sp.STDOUT,text=True)
    pin = re.search(r"^CDHash=(\w+)$",sig,re.M)[1]
    sp.run(["codesign","--verify","-R",'=identifier "'+pkg.ID+'" and cdhash H"'+pin+'"',app],check=True)
    assert pin.encode() in service.read_bytes()
    assert b"osascript" not in service.read_bytes()
    assert b"rd-helper" not in (contents/"MacOS/Nexora").read_bytes()
    assert b"/sbin/route" not in (contents/"Resources/Network").read_bytes()
    assert b"/sbin/route" in service.read_bytes()
    print("PASS · signed code, exact GUI pin, privileged operations separated")
    settings = plistlib.loads(job.read_bytes())
    assert not settings.get("RunAtLoad") and not settings.get("KeepAlive")
    assert settings["ProgramArguments"] == ["/"+str(service.relative_to(payload))]
    assert settings["Sockets"]["Routing"]["SockPathName"] == "/private/var/run/local.Nexora.routing.sock"
    bom = sp.check_output(["lsbom",expanded/"Bom"],text=True)
    for file,mode in [(service,"100755"),(job,"100644"),(contents/"MacOS/Nexora","100755")]:
        assert "./"+str(file.relative_to(payload))+"\t"+mode+"\t0/0\t" in bom
    print("PASS · on-demand socket and root-owned installation permissions")
    # Compare the same component payload without the service and its registration.
    # The throwaway file has no install scripts and is never added to the disk image.
    baseline = Path(d)/"baseline.pkg"
    sp.run(["pkgbuild","--root",stage/"root","--ownership","recommended","--identifier",pkg.ID+".installer",
            "--version",pkg.VERSION,"--install-location","/","--component-plist",stage/"components.plist",
            "--filter",r"^\./Library($|/)","--filter",r"^Library($|/)",baseline],
           stdout=sp.DEVNULL,check=True)
    listing = sp.check_output(["pkgutil","--payload-files",baseline],text=True)
    assert "PrivilegedHelperTools" not in listing and "MacOS/Nexora" in listing
    print("Service binary bytes",service.stat().st_size,"plist bytes",job.stat().st_size,
          "compressed package delta bytes",(stage/"Routing.pkg").stat().st_size-baseline.stat().st_size)
if image.exists():
    sp.run(["hdiutil","verify",image],check=True,stdout=sp.DEVNULL)
    print("PASS · verified DMG",image.stat().st_size,"bytes",pkg.sha(image))
