"""Validate the two language catalogs and bundle standard .lproj resources."""
import json
import pathlib
import plistlib
import re
import sys

root = pathlib.Path(__file__).resolve().parents[1]
out = pathlib.Path(sys.argv[1])
pairs = json.loads((root / "Resources/English.json").read_text(encoding="utf8"))
keys = set()
for source in [*(root / "Sources").glob("*.swift"), *(root / "Native/App").glob("*.swift")]:
    code = source.read_text(encoding="utf8")
    keys.update(re.findall(r'\bL\("([^"\n]*)"', code))
    keys.update(re.findall(r'\bissue = "([^"\n]*)"', code))
    if source.name == "Localization.swift":
        keys.update(re.findall(r'\bstring\("([^"\n]*)"', code))
missing = sorted(keys - set(pairs))
if missing:
    raise SystemExit("Missing English translations: " + repr(missing))
for key, text in pairs.items():
    if not text.strip() or key.count("%@") != text.count("%@"):
        raise SystemExit("Invalid translation: " + key)
    if "%@" in key and any("%" in s.replace("%@", "") for s in [key, text]):
        raise SystemExit("Unexpected format specifier: " + key)
for name, table in [("en", pairs), ("zh-Hans", {k: k for k in pairs})]:
    path = out / (name + ".lproj")
    path.mkdir(parents=True, exist_ok=True)
    (path / "Localizable.strings").write_bytes(plistlib.dumps(table, fmt=plistlib.FMT_BINARY))
print(f"Validated {len(pairs)} localized strings")
