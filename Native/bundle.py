"""Construct an isolated macOS bundle. Never modify the working Nexora.app."""
import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build/native"
VERSION = "0.5.0"
BUILD = "29"
NE = "com.apple.developer.networking.networkextension"
TYPES = ["app-proxy-provider-systemextension", "dns-proxy-systemextension"]
INSTALL = "com.apple.developer.system-extension.install"
GROUPS = "com.apple.security.application-groups"
NE_CLASS = {"com.apple.networkextension.app-proxy": "NexoraProxy",
            "com.apple.networkextension.dns-proxy": "NexoraDNS"}


def run(*args):
    subprocess.run(list(map(str, args)), cwd=ROOT, check=True)


def check(condition, reason):
    if not condition:
        raise SystemExit(reason)


def save(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(data))


def info(identifier, executable, extension=False):
    data = dict(CFBundleIdentifier=identifier, CFBundleName=executable, CFBundleExecutable=executable,
                CFBundlePackageType="SYSX" if extension else "APPL", CFBundleVersion=BUILD,
                CFBundleShortVersionString=VERSION, CFBundleDevelopmentRegion="zh-Hans",
                LSMinimumSystemVersion="14.0", CFBundleInfoDictionaryVersion="6.0")
    return data


def entitlements(team, identifier, base, extension):
    result = {"com.apple.application-identifier": team + "." + identifier,
              "com.apple.developer.team-identifier": team,
              GROUPS: [team + "." + base], NE: TYPES}
    if extension:
        result["com.apple.security.app-sandbox"] = True
        result["com.apple.security.network.client"] = True
    else:
        result[INSTALL] = True
    return result


def validate(profile, ent, identity):
    check(profile["ExpirationDate"] > datetime.datetime.utcnow(), "Expired provisioning profile")
    check(profile.get("ProvisionsAllDevices") is True, "Use a Developer ID profile")
    check(any(hashlib.sha1(cert).hexdigest().upper() == identity for cert in profile["DeveloperCertificates"]),
          "Profile does not include this Developer ID signing certificate")
    grants = profile["Entitlements"]
    for key, value in ent.items():
        if key in ("com.apple.security.app-sandbox","com.apple.security.network.client"):
            continue
        if key == GROUPS and key not in grants:
            # macOS Team-ID-prefixed app groups are also supported without an explicit profile grant.
            continue
        actual = grants.get(key)
        if isinstance(value, list):
            check(isinstance(actual,list) and all(x in actual or "*" in actual or
                  (key == GROUPS and x.split(".")[0] + ".*" in actual) for x in value),
                  f"Missing permission in profile: {key}")
        else:
            check(actual == value, f"Profile mismatch: {key}")
    check(not grants.get("com.apple.security.get-task-allow"), "Development profile is not distributable")


def developer_ids():
    output = subprocess.check_output(["security","find-identity","-v","-p","codesigning"],text=True)
    return dict(re.findall(r'([A-Fa-f0-9]{40})\s+"Developer ID Application: [^\n]*?\(([A-Z0-9]{10})\)"',output))


def read_profile(path):
    check(path.is_file() and not path.is_symlink(), "描述文件不存在或是符号链接")
    try:
        data = subprocess.check_output(["security","cms","-D","-i",path],stderr=subprocess.DEVNULL)
        profile = plistlib.loads(data)
        check(isinstance(profile,dict) and isinstance(profile.get("Entitlements"),dict)
              and isinstance(profile.get("ExpirationDate"),datetime.datetime)
              and isinstance(profile.get("DeveloperCertificates"),list), "描述文件内容不完整")
        return profile
    except (subprocess.CalledProcessError, plistlib.InvalidFileException, ValueError):
        raise SystemExit("无法读取描述文件。请使用 Apple 下载的原始 .provisionprofile 文件。")


def discover(identities, files):
    # Only use a pair deliberately put in Signing/. Never pick the first
    # available keychain identity, or scan unrelated developer projects.
    check(identities, "未找到 Developer ID Application 签名身份。请在本机钥匙串安装证书并确认有匹配的私钥。")
    check(len(files) == 2, "请在 Signing 文件夹放入主应用和网络扩展各一份 Developer ID 描述文件。")
    parsed = {}
    candidates = set(identities)
    for path in files:
        profile = read_profile(path)
        grants = profile["Entitlements"]
        team = grants.get("com.apple.developer.team-identifier")
        app = grants.get("com.apple.application-identifier","")
        check(team and app.startswith(team+"."), "请检查描述文件中的 Team ID 和 App ID 前缀。")
        certs = {hashlib.sha1(cert).hexdigest().upper() for cert in profile["DeveloperCertificates"]}
        candidates &= {key for key in certs if identities.get(key) == team}
        parsed[app[len(team)+1:]] = path
    check(len(candidates) == 1, "两份描述文件需匹配本机同一张签名证书。存在多个匹配时请显式指定签名参数。")
    key = candidates.pop()
    base = min(parsed,key=len)
    check(base+".network" in parsed, "两个 App ID 不匹配。扩展 ID 应为主应用 ID 加 .network。")
    return base,identities[key],key,parsed[base],parsed[base+".network"]


def settings(release):
    if not release:
        return "local.Nexora.verification", "PREVIEW000", "-", {}
    required = ["NX_BUNDLE_ID","NX_TEAM","NX_IDENTITY","NX_APP_PROFILE","NX_EXTENSION_PROFILE"]
    identities = developer_ids()
    if any(key in os.environ for key in required):
        missing = [key for key in required if not os.environ.get(key)]
        check(not missing, "Missing Developer ID build settings: " + ", ".join(missing))
        base, team, identity, *files = [os.environ[k] for k in required]
    else:
        base, team, identity, *files = discover(identities,list((ROOT/"Signing").glob("*.provisionprofile")))
    identity = identity.upper()
    check(re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+){2,}",base) and len(base) <= 88,"Invalid bundle ID")
    check(re.fullmatch("[A-Z0-9]{10}",team) and re.fullmatch("[A-F0-9]{40}",identity),
          "Expected Team ID and signing identity SHA-1 fingerprint")
    check(identities.get(identity) == team, "No matching Developer ID Application identity")
    profiles = {}
    for extension, path in enumerate(files):
        identifier = base + (".network" if extension else "")
        validate(read_profile(Path(path)), entitlements(team,identifier,base,extension), identity)
        profiles[identifier] = Path(path)
    return base,team,identity,profiles


def make(release):
    base,team,identity,profiles = settings(release)
    ext = base + ".network"
    stage = Path(tempfile.mkdtemp(prefix="signed-" if release else "preview-",dir=OUT))
    app = stage/"Nexora.app"
    plug = app/"Contents/Library/SystemExtensions"/(ext+".systemextension")
    res = app/"Contents/Resources"
    res.mkdir(parents=True)
    run("python3","Tools/Localize.py",res)
    run("python3","Tools/PackIcon.py",res/"Nexora.icns")
    shutil.copyfile(ROOT/"build/Nexora.iconset/icon_128x128.png",res/"Mark.png")
    for filename in ["Country.mmdb","geosite.dat"]:
        shutil.copyfile(ROOT/"Vendor/Geo"/filename,res/filename)
    shutil.copyfile(ROOT/"Core/LICENSE",res/"Mihomo-LICENSE.txt")
    core = app/"Contents/MacOS/mihomo"
    core.parent.mkdir(parents=True)
    shutil.copy2(OUT/"mihomo",core)
    sign = ["codesign","--force","--sign",identity,"--options","runtime",
            "--timestamp" if release else "--timestamp=none"]
    run(*sign, "--identifier",base+".core",core)
    for bundle, identifier, exe in [(plug,ext,"NexoraExtension"), (app,base,"Nexora")]:
        extension = bundle == plug
        contents = bundle/"Contents"
        data = info(identifier,exe,extension)
        if extension:
            data.update(NetworkExtension={"NEMachServiceName":team+"."+base+".service",
                                         "NEProviderClasses":NE_CLASS},
                        NSHumanReadableDescription="Nexora network routing and DNS")
        else:
            if not release:
                data["CFBundleDisplayName"] = "Nexora Verification"
            data.update(CFBundleIconFile="Nexora.icns",NSHighResolutionCapable=True,
                        NSSystemExtensionUsageDescription="Nexora uses a network extension to route connections and resolve VPN destinations.",
                        NXDistribution="DeveloperID" if release else "Verification")
            for locale,usage in [("zh-Hans","Nexora 使用网络扩展为应用分流并解析 VPN 访问目标。"),
                                 ("en",data["NSSystemExtensionUsageDescription"])]:
                save(res/(locale+".lproj")/"InfoPlist.strings",{"NSSystemExtensionUsageDescription":usage})
        save(contents/"Info.plist",data)
        (contents/"MacOS").mkdir(parents=True,exist_ok=True)
        shutil.copy2(OUT/exe,contents/"MacOS"/exe)
        grants = stage/(exe+".entitlements")
        save(grants,entitlements(team,identifier,base,extension))
        if release:
            shutil.copyfile(profiles[identifier],contents/"embedded.provisionprofile")
        # A verification artifact cannot request restricted privileges.
        run(*sign, *(["--entitlements",grants] if release else []),bundle)
        run("codesign","--verify","--strict","--deep",bundle)
    check(not (res/"Network").exists(),"Legacy networking executable in native bundle")
    (OUT/("signed-path" if release else "preview-path")).write_text(str(app))
    print("Developer ID" if release else "Verification only",app)


if __name__ == "__main__":
    check(sys.argv[1:] in [["preview"],["release"],["preflight"]],"Expected preview, preflight, or release")
    os.chdir(ROOT)
    if sys.argv[1] == "preflight":
        base, _, _, _ = settings(True)
        print("签名身份和两个描述文件检查通过", base, base + ".network")
    else:
        make(sys.argv[1] == "release")
