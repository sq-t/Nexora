"""Prepare a native Developer ID disk image. Upload only with explicit consent."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid

import bundle
from bundle import ROOT, OUT, check, run

NAME = f"Nexora-{bundle.VERSION}-{bundle.BUILD}-arm64.dmg"
PROFILE = "Nexora-Notary"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def signed_app():
    marker = OUT/"signed-path"
    check(marker.is_file(), "缺少正式构建。请先运行 bash Native/build.sh release。")
    app = Path(marker.read_text().strip())
    check(app.name == "Nexora.app" and app.parent.name.startswith("signed-")
          and app.resolve().parent.parent == OUT.resolve() and not app.is_symlink(),
          "只接受本项目独立构建的正式版。")
    return app


def native_contents(app):
    c = app/"Contents"
    info = plistlib.loads((c/"Info.plist").read_bytes())
    check(info.get("NXDistribution") == "DeveloperID" and
          info.get("CFBundleVersion") == bundle.BUILD and
          info.get("CFBundleShortVersionString") == bundle.VERSION,
          "拒绝打包旧版或用于验证的临时签名版本。")
    base = info["CFBundleIdentifier"]
    ext = c/"Library/SystemExtensions"/(base+".network.systemextension")
    e = ext/"Contents"
    files = {c/"MacOS/Nexora",c/"MacOS/mihomo",e/"MacOS/NexoraExtension"}
    for root in [c,e]:
        files.update(root/name for name in ["Info.plist","embedded.provisionprofile","_CodeSignature/CodeResources"])
    files.update(c/"Resources"/name for name in ["Country.mmdb","geosite.dat","Nexora.icns","Mark.png","Mihomo-LICENSE.txt"])
    files.update(c/"Resources"/locale/name for locale in ["zh-Hans.lproj","en.lproj"]
                 for name in ["InfoPlist.strings","Localizable.strings"])
    paths = list(app.rglob("*"))
    check(not any(p.is_symlink() for p in paths) and {p for p in paths if not p.is_dir()} == files
          and all(p.is_file() for p in files), "安装包内容有缺失或包含未列入清单的文件。")
    check(b"osascript" not in (c/"MacOS/Nexora").read_bytes(), "检测到旧的管理员授权逻辑。")
    metadata = plistlib.loads((e/"Info.plist").read_bytes())
    check(metadata.get("CFBundleIdentifier") == base+".network" and
          metadata.get("CFBundleVersion") == bundle.BUILD and
          metadata.get("NetworkExtension",{}).get("NEProviderClasses") == bundle.NE_CLASS,
          "系统扩展配置与主应用不匹配。")
    return base, ext


def verify_code(path, team, identifier):
    run("codesign","--verify","--strict","--verbose=2","-R",
        f'=anchor apple generic and identifier "{identifier}" and certificate leaf[subject.OU] = "{team}"',path)
    report = subprocess.check_output(["codesign","-d","--verbose=4",path],
                                     stderr=subprocess.STDOUT,text=True)
    check("Authority=Developer ID Application:" in report and "Timestamp=" in report,
          "缺少 Developer ID Application 签名或安全时间戳。")
    if path.suffix != ".dmg":
        check("runtime" in report, "可执行文件未启用 Hardened Runtime。")


def verify_app(app, base, team, identity):
    actual, ext = native_contents(app)
    check(actual == base, "签名目标与 App ID 不一致。")
    for item,identifier in [(app,base),(ext,base+".network")]:
        verify_code(item,team,identifier)
        ent = plistlib.loads(subprocess.check_output(["codesign","-d","--entitlements","-",item]))
        check(ent == bundle.entitlements(team,identifier,base,item == ext), "签名权限与预期不一致。")
        bundle.validate(bundle.read_profile(item/"Contents/embedded.provisionprofile"),ent,identity)
    verify_code(app/"Contents/MacOS/mihomo",team,base+".core")


def prepare(app, base, team, identity):
    verify_app(app,base,team,identity)
    dmg = app.parent/NAME
    check(not dmg.exists(), "本次构建已有磁盘映像，请勿覆盖。")
    with tempfile.TemporaryDirectory(dir=app.parent) as folder:
        copy = Path(folder)/"Nexora.app"
        run("ditto",app,copy)
        verify_app(copy,base,team,identity)
        (Path(folder)/"Applications").symlink_to("/Applications")
        run("hdiutil","create","-srcfolder",folder,"-volname","Nexora","-format","UDZO","-o",dmg)
    run("codesign","--sign",identity,"--timestamp","--identifier",base+".dmg",dmg)
    verify_code(dmg,team,base+".dmg")
    run("hdiutil","verify",dmg)
    (app.parent/"pending.sha256").write_text(digest(dmg))
    print("签名磁盘映像已创建，尚未提交公证",dmg)


def notary(command, value):
    output = subprocess.check_output(["xcrun","notarytool",command,value,
                                      "--keychain-profile",PROFILE,"--output-format","json"])
    return json.loads(output)


def publish(app, base, team, identity, submit):
    work = app.parent
    image = work/NAME
    record = work/"submission-id"
    check(image.is_file() and not image.is_symlink() and (work/"pending.sha256").is_file()
          and digest(image) == (work/"pending.sha256").read_text(), "待公证映像缺失或已改变。")
    verify_app(app,base,team,identity)
    verify_code(image,team,base+".dmg")
    if submit:
        check(not record.exists(), "此映像已有公证记录，请使用 finish 查询。")
        with record.open("x") as stream:
            ticket = notary("submit",image)
            stream.write(str(uuid.UUID(ticket["id"])))
        print("已提交。运行 finish 查询进度并装订票据。")
        return
    check(record.is_file() and record.read_text().strip(),
          "未找到提交编号。如提交中断，请通过 notarytool history 核对后再继续。")
    request = str(uuid.UUID(record.read_text().strip()))
    result = notary("info",request)
    check(result.get("id","").lower() == request, "公证编号不匹配。")
    status = result.get("status","Unknown")
    if status == "In Progress":
        raise SystemExit("Apple 仍在处理。稍后重新运行 finish，无需重复上传。")
    if status != "Accepted":
        run("xcrun","notarytool","log",request,work/"notary-log.json","--keychain-profile",PROFILE)
        raise SystemExit("公证未通过，已在构建目录保存 notary-log.json。")
    # Keep the exact submitted bytes intact so a transient staple failure is retryable.
    with tempfile.TemporaryDirectory(dir=work) as folder:
        final = Path(folder)/NAME
        shutil.copyfile(image,final)
        run("xcrun","stapler","staple",final)
        run("xcrun","stapler","validate",final)
        verify_code(final,team,base+".dmg")
        run("hdiutil","verify",final)
        run("spctl","--assess","--type","open","--context","context:primary-signature","--verbose=2",final)
        installed = Path(folder)/"Nexora.app"
        run("ditto",app,installed)
        run("xcrun","stapler","staple",installed)
        run("syspolicy_check","distribution",installed)
        out = ROOT/"dist"/request
        out.mkdir(parents=True,exist_ok=False)
        final.rename(out/NAME)
        (out/(NAME+".sha256")).write_text(digest(out/NAME)+"  "+NAME+"\n")
        print("公证与系统检查通过，待真机验收",out/NAME)


if __name__ == "__main__":
    args = sys.argv[1:]
    check(args in (["prepare"],["submit","--upload-to-apple"],["finish"]),
          "Usage: python3 Native/distribution.py prepare | submit --upload-to-apple | finish")
    os.chdir(ROOT)
    base,team,identity,_ = bundle.settings(True)
    app = signed_app()
    if args == ["prepare"]:
        prepare(app,base,team,identity)
    else:
        publish(app,base,team,identity,args[0] == "submit")
