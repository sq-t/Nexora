"""Fetch build inputs from upstream. Never read Nexora profiles or credentials."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
GEO = ROOT / "Vendor/Geo"
SOURCE = ROOT / "Core/mihomo-v1.19.35.tar.gz"
SOURCE_SHA = "e12ba99db5c0d551c32d1701e86e06827942c2e87e675570cdcffacc08fa5647"
RELEASE = "MetaCubeX/meta-rules-dat"
RULES = {"Country.mmdb": "country.mmdb", "geosite.dat": "geosite.dat"}


def fetch(url):
    return subprocess.check_output([
        "curl", "--proto", "=https", "--proto-redir", "=https", "--fail",
        "--silent", "--show-error", "--location", "--retry", "2", "--max-time", "120", url
    ])


def digest(data):
    return hashlib.sha256(data).hexdigest()


def ensure(path, expected, url, refresh=False):
    if path.is_file():
        if digest(path.read_bytes()) == expected:
            print("OK", path.name)
            return
        if not refresh:
            raise SystemExit(f"Local checksum mismatch for {path.name}. File left untouched.")
    data = fetch(url)
    if digest(data) != expected:
        hint = " Use --refresh-geo to update both rule files." if path.parent == GEO else ""
        raise SystemExit(f"Checksum mismatch for {path.name}." + hint)
    print("Verified", path.name)
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--refresh-geo", action="store_true",
                        help="Update the local rule files and their checksum manifest from GitHub Releases")
    args = parser.parse_args()
    source = ensure(SOURCE, SOURCE_SHA,
                    "https://github.com/MetaCubeX/mihomo/archive/refs/tags/v1.19.35.tar.gz")
    if source is not None:
        SOURCE.write_bytes(source)
    manifest = GEO / "sha256"
    expected = {name: sha for sha, name in (line.split() for line in manifest.read_text().splitlines())}
    if args.refresh_geo:
        metadata = json.loads(fetch(f"https://api.github.com/repos/{RELEASE}/releases/tags/latest"))
        checksums = {a["name"]: a.get("digest") or "" for a in metadata["assets"]}
        for name, asset in RULES.items():
            value = checksums.get(asset, "")
            if not re.fullmatch("sha256:[a-f0-9]{64}", value):
                raise SystemExit(f"Missing SHA-256 for {asset}")
            expected[name] = value[7:]
    with tempfile.TemporaryDirectory(dir=GEO) as folder:
        stage = Path(folder)
        for name, asset in RULES.items():
            data = ensure(GEO / name, expected[name],
                          f"https://github.com/{RELEASE}/releases/download/latest/{asset}", args.refresh_geo)
            if data is not None:
                (stage / name).write_bytes(data)
        for item in stage.iterdir():
            item.replace(GEO / item.name)
        if args.refresh_geo:
            (stage / "sha256").write_text("".join(f"{expected[n]}  {n}\n" for n in RULES))
            (stage / "sha256").replace(manifest)


if __name__ == "__main__":
    main()
