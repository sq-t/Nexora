"""Explicit, post-install check on a Mac. Never invoked by build.sh or test.sh."""
import hashlib
import os
import platform
from pathlib import Path
import re
import select
import stat
import subprocess as sp
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
APP = Path("/Applications/Nexora.app")
CLIENT = APP / "Contents/MacOS/Nexora"
SERVICE = Path("/Library/PrivilegedHelperTools/local.Nexora.routing")
JOB = Path("/Library/LaunchDaemons/local.Nexora.routing.plist")
SOCKET = Path("/private/var/run/local.Nexora.routing.sock")
TARGET = "192.0.2.254"


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def read(*command):
    return sp.check_output(command, text=True, timeout=5)


def check_install():
    require(os.getuid() != 0, "Run this as the console user")
    stage = Path((ROOT / "build/bundled" / ("current-" + platform.machine())).read_text().strip())
    require(stage.resolve().parent == ROOT / "build/bundled", "Unexpected build directory")
    for path in [CLIENT, SERVICE, JOB, APP / "Contents/Resources/Network",
                 APP / "Contents/Resources/mihomo"]:
        info = path.lstat()
        require(info.st_uid == 0 and stat.S_ISREG(info.st_mode) and not info.st_mode & 0o022,
                "Unexpected installation permissions on " + path.name)
        require(path.read_bytes() == (stage / "root" / path.relative_to("/")).read_bytes(),
                "Installed file differs from verified package: " + path.name)
    require(b"--verify-service" in CLIENT.read_bytes(), "Missing isolated test entry point")
    require(SOCKET.is_socket() and SOCKET.lstat().st_uid == 0, "Missing system socket")
    for path in (APP, SERVICE):
        sp.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", path], check=True)
    print("PASS · installed files and signatures match staged package", flush=True)


def route(target):
    data = read("/sbin/route", "-n", "get", target)
    return dict(re.findall(r"^\s*(destination|interface|gateway|mask):\s*(\S+)", data, re.M))


def network():
    # Only compare local state in memory. Never print DNS or proxy details.
    def digest(option):
        return hashlib.sha256(read("/usr/sbin/scutil", option).encode()).digest()
    return route("default"), digest("--dns"), digest("--proxy"), route("198.18.0.2")


def active():
    paths = {str(CLIENT), str(SERVICE), str(APP / "Contents/Resources/Network"),
             str(APP / "Contents/Resources/mihomo")}
    return paths.intersection(p.strip() for p in read("/bin/ps", "-axo", "comm=").splitlines())


def job_status():
    raw = read("/bin/launchctl", "print", "system/local.Nexora.routing")
    for line in raw.splitlines():
        if re.match(r"^\s*(state|last exit code|runs|pid) =", line):
            print(line.strip(), flush=True)
    return raw


def check_cycle(i, original, before):
    require(not active(), "Installed app or service already in use")
    require(network() == original and route(TARGET) == before, "Network changed before test")
    print("Starting isolated cycle", i, flush=True)
    with sp.Popen([CLIENT, "--verify-service"], stdin=sp.DEVNULL, stdout=sp.PIPE,
                  stderr=sp.PIPE) as process:
        try:
            readable, _, _ = select.select([process.stdout], [], [], 26)
            require(readable, "Timed out waiting for diagnostic")
            ready = process.stdout.readline() == b"READY\n"
            if ready:
                routed = route(TARGET)
                during = network()
                count = len(active())
            _, error = process.communicate(timeout=8)
            if process.returncode or not ready:
                for line in error.decode(errors="replace").splitlines():
                    if line.startswith("Nexora self-test failed:"):
                        print(line[:200], flush=True)
                raise SystemExit("Diagnostic failed, exit " + str(process.returncode))
            iface = routed.get("interface", "")
            require(iface.startswith("utun") and iface != before["interface"]
                    and iface != original[-1].get("interface")
                    and routed.get("destination") == TARGET, "Unexpected test route")
            require(during == original, "Existing network state changed during self-test")
            print("PASS · READY on", iface, "with", count, "processes, default route, DNS,"
                  " proxy and existing tunnel unchanged", flush=True)
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=5)
            for _ in range(36):
                if not active() and route(TARGET) == before and "inet 192.0.2.249 " not in read("/sbin/ifconfig"):
                    break
                time.sleep(0.25)
            else:
                raise SystemExit("Diagnostic cleanup incomplete")
            status = job_status()
            require(network() == original and not re.search(r"^\s*pid = ", status, re.M),
                    "Network or service did not return to idle")
            print("PASS · temporary interface, route and processes removed", flush=True)


if __name__ == "__main__":
    require(sys.argv[1:] == ["--two-cycles"], "Explicit --two-cycles required")
    check_install()
    original, before = network(), route(TARGET)
    require(before.get("destination") == "default" and before.get("interface") == original[0].get("interface")
            and "inet 192.0.2." not in read("/sbin/ifconfig"), "Test range is in use")
    job_status()
    check_cycle(1, original, before)
    time.sleep(3)
    check_cycle(2, original, before)
