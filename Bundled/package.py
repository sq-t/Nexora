"""Build only the on-demand installer. No installation, login or network access."""
from pathlib import Path
import hashlib
import os
import platform
import plistlib
import re
import shutil
import subprocess as sp
import tempfile
import sys
import zipfile

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT/"build/bundled"
VERSION, BUILD = "0.5.1", "31"
MIN_SYSTEM = "13.0"
ID = "local.Nexora.bundled"
JOB = "local.Nexora.routing"
ARCH = os.environ.get("NX_ARCH",platform.machine())
if ARCH not in ("arm64","x86_64"):
    raise SystemExit("Expected arm64 or x86_64")
BIN = OUT/ARCH
CURRENT = OUT/("current-"+ARCH)
CORE = ROOT/"Vendor"/("mihomo-nexora" if ARCH == "arm64" else "mihomo-nexora-x86_64")
MANIFEST = ROOT/"Core"/("core.sha256" if ARCH == "arm64" else "core-x86_64.sha256")
NAME = f"Nexora-{VERSION}-{ARCH}"
PACKAGE = NAME+".pkg"
IMAGE = NAME+".dmg"
CPU = {"en":"Apple silicon","zh-Hans":"Apple 芯片"} if ARCH == "arm64" else {
    "en":"Intel","zh-Hans":"Intel 处理器"}


def run(*cmd):
    sp.run(cmd,check=True,cwd=ROOT)


def require(ok, why):
    if not ok:
        raise SystemExit(why)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check_binary(path):
    architectures = sp.check_output(["lipo","-archs",path],text=True).split()
    require(architectures == [ARCH],f"Expected {ARCH} only in {path.name}, got {architectures}")
    info = sp.check_output(["otool","-l",path],text=True)
    match = re.search(r"minos\s+([0-9.]+)",info)
    require(match and tuple(map(int,match[1].split("."))) <= (13,0,0),
            f"{path.name} requires a newer macOS version")
    return match[1]


def sign(code, name):
    run("codesign","--force","--sign","-","--identifier",name,"--options","runtime",
        "--timestamp=none",code)
    run("codesign","--verify","--strict","--deep",code)
    report = sp.check_output(["codesign","-d","--verbose=4",code],stderr=sp.STDOUT,text=True)
    require("runtime" in report and "Identifier="+name+"\n" in report, "Unexpected signature")
    return re.search(r"^CDHash=([0-9a-f]{40})$",report,re.M)[1]


def core_sources(target):
    files = """LICENSE env.sh core.sha256 core-x86_64.sha256 rebuild.sh mihomo-v1.19.35.tar.gz
        auto-dns.patch keepalive.patch session-ipv4.patch nodes.patch warm-delay.patch
        probe-phase.patch probe-stream.patch probe-dial.patch probe_pair.go probe_dial.go
        nodes.go auto_dns_test.go probe_pair_test.go probe_stream_test.go probe_dial_test.go
        nodes_test.go""".split()
    with zipfile.ZipFile(target,"x",compression=zipfile.ZIP_DEFLATED) as z:
        for name in files:
            item = ROOT/"Core"/name
            require(item.is_file() and not item.is_symlink(),"Missing source file")
            z.write(item,"Core/"+name)
        z.writestr("README.txt","Nexora 0.5.1 / Mihomo v1.19.35-nexora.11 / GPLv3\n"
            "Modified for Nexora. See Core for the license, upstream archive, patches and tests.\n"
            "With Go 1.26.12 and the macOS command line tools, run from this directory\n"
            f"mkdir -p Vendor\nGOPROXY=https://proxy.golang.org,direct bash Core/rebuild.sh {ARCH}\n")
        z.write(ROOT/"Vendor/Geo/README.md","Data/README.md")
        z.write(ROOT/"Vendor/Geo/sha256","Data/sha256")


def build():
    require(sha(CORE) == MANIFEST.read_text().split()[0],"Unexpected core checksum")
    stage = Path(tempfile.mkdtemp(prefix=f"package-{ARCH}-",dir=OUT))
    root = stage/"root"
    app = root/"Applications/Nexora.app"
    c = app/"Contents"
    res = c/"Resources"
    res.mkdir(parents=True)
    (c/"MacOS").mkdir()
    run("python3","Tools/Localize.py",res)
    run("python3","Tools/PackIcon.py",res/"Nexora.icns")
    for source,name in [(ROOT/"build/Nexora.iconset/icon_128x128.png","Mark.png"),
                        (ROOT/"Core/LICENSE","Mihomo-LICENSE.txt"),
                        (ROOT/"Vendor/Geo/Country.mmdb","Country.mmdb"),
                        (ROOT/"Vendor/Geo/geosite.dat","geosite.dat")]:
        shutil.copyfile(source,res/name)
    core_sources(res/"Mihomo-Source.zip")
    shutil.copyfile(BIN/"Nexora",c/"MacOS/Nexora")
    (c/"MacOS/Nexora").chmod(0o755)
    for src,name in [(BIN/"Network","Network"),(CORE,"mihomo")]:
        shutil.copyfile(src,res/name)
        (res/name).chmod(0o755)
        sign(res/name,ID+"."+name)
    (c/"Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=ID,CFBundleName="Nexora",CFBundleExecutable="Nexora",
        CFBundleIconFile="Nexora.icns",CFBundlePackageType="APPL",CFBundleVersion=BUILD,
        CFBundleShortVersionString=VERSION,CFBundleDevelopmentRegion="zh-Hans",
        LSMinimumSystemVersion=MIN_SYSTEM,NXDistribution="Bundled",NSHighResolutionCapable=True)))
    pin = sign(app,ID)
    helper = root/"Library/PrivilegedHelperTools"/JOB
    job = root/"Library/LaunchDaemons"/(JOB+".plist")
    helper.parent.mkdir(parents=True)
    job.parent.mkdir(parents=True)
    run("clang","-target",ARCH+"-apple-macos"+MIN_SYSTEM,"-O2","-Wall","-Werror","-DNX_DAEMON",
        '-DNX_CLIENT_HASH="'+pin+'"',"Sources/Network.c","-o",helper,
        "-framework","Security","-framework","CoreFoundation","-framework","SystemConfiguration","-lbsm")
    sign(helper,JOB)
    shutil.copyfile(ROOT/"Bundled"/job.name,job)
    job.chmod(0o644)
    helper.chmod(0o755)
    run("plutil","-lint",job)
    require(pin.encode() in helper.read_bytes(),"Client signature pin missing")
    for binary in [helper,c/"MacOS/Nexora",res/"Network",res/"mihomo"]:
        check_binary(binary)
        require(b"/Users/" not in binary.read_bytes(),"Build contains a local home path")
    scripts = stage/"scripts"
    scripts.mkdir()
    for name in ["preinstall","postinstall"]:
        src = ROOT/"Bundled/Scripts"/name
        run("/bin/sh","-n",src)
        shutil.copyfile(src,scripts/name)
        (scripts/name).chmod(0o755)
    spec = stage/"components.plist"
    spec.write_bytes(plistlib.dumps([dict(RootRelativeBundlePath="Applications/Nexora.app",
        BundleIsRelocatable=False,BundleHasStrictIdentifier=True,BundleIsVersionChecked=True,
        BundleOverwriteAction="upgrade")]))
    component = stage/"Routing.pkg"
    run("pkgbuild","--root",root,"--ownership","recommended","--identifier",ID+".installer",
        "--version",VERSION,"--install-location","/","--component-plist",spec,
        "--scripts",scripts,component)
    image_root = stage/"image"
    image_root.mkdir()
    pkg = image_root/PACKAGE
    distribution = stage/"Distribution.xml"
    distribution.write_text((ROOT/"Bundled/Distribution.xml").read_text().replace("@ARCH@",ARCH))
    resources = stage/"Installer"
    for language,cpu in CPU.items():
        name = Path(language+".lproj")/"Welcome.html"
        (resources/name).parent.mkdir(parents=True)
        (resources/name).write_text((ROOT/"Bundled/Installer"/name).read_text().replace("@CPU@",cpu))
    run("productbuild","--distribution",distribution,"--resources",resources,"--package-path",stage,pkg)
    require(pkg.is_file() and list(image_root.iterdir()) == [pkg],"Unexpected image content")
    CURRENT.write_text(str(stage))
    print("Installer staged",pkg,flush=True)
    return stage


def image(stage):
    pkg = stage/"image"/PACKAGE
    require(pkg.is_file() and list(pkg.parent.iterdir()) == [pkg],"Unexpected image content")
    run("hdiutil","create","-srcfolder",pkg.parent,"-volname","Nexora","-format","UDZO","-o",stage/IMAGE)
    run("hdiutil","verify",stage/IMAGE)
    print("Disk image ready for verification",stage/IMAGE)


def publish(stage):
    require(stage.resolve().parent == OUT.resolve() and stage == Path(CURRENT.read_text()),
            "Expected current staging directory")
    source = stage/IMAGE
    require(source.is_file() and not source.is_symlink(),"Missing disk image")
    digest = sha(source)
    destination = ROOT/"dist"/VERSION
    destination.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination) as d:
        copy = Path(d)/IMAGE
        shutil.copyfile(source,copy)
        require(sha(copy) == digest,"Copy checksum mismatch")
        sidecar = Path(d)/(IMAGE+".sha256")
        sidecar.write_text(f"{digest}  {IMAGE}\n")
        copy.replace(destination/IMAGE)
        sidecar.replace(destination/sidecar.name)
    print("Published",destination/IMAGE,digest)


if __name__ == "__main__":
    os.chdir(ROOT)
    require(sys.argv[1:] in ([],["--stage-only"],["--publish-current"]), "Unknown option")
    stage = Path(CURRENT.read_text()) if sys.argv[1:] == ["--publish-current"] else build()
    if not sys.argv[1:]:
        image(stage)
    if sys.argv[1:] != ["--stage-only"]:
        require((stage/IMAGE).is_file(),"Create the disk image first")
        run(sys.executable,"-B","Bundled/Tests/verify.py")
        publish(stage)
