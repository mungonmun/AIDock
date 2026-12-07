#!/usr/bin/env python3
"""Checks AIDock's localization.

- Every L("...") key in Sources has a Turkish translation (and the table has no unused keys).
- Format specifiers (%d, %@, %.1f ...) match between key and translation.
- No Turkish text is left in code, tests, scripts or Info.plist (translations live only in
  Support/Localization). A line containing `l10n-ignore` is skipped: use it for data that must
  stay Turkish, such as keywords that match Turkish app names.
- Warns about UI string literals that do not go through L(...).

Usage: scripts/check-l10n.py   (exit code 1 on errors)
"""
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TABLE = ROOT / "Support/Localization/tr.lproj/Localizable.strings"
TURKISH = re.compile(r"[çğıöşüÇĞİÖŞÜ]")
KEY = re.compile(r'\bL\(\s*"((?:[^"\\]|\\.)*)"')
SPEC = re.compile(r"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(lld|ld|lu|llu|d|i|u|lf|f|@|s|x)")
UNWRAPPED = re.compile(
    r'(?:\b(?:Text|TextField|SecureField|Button|Label|Toggle|Picker|Section|Menu|Stepper|LabeledContent|ClosureMenuItem|GroupBox|ContentUnavailableView)\(\s*'
    r'|\.(?:navigationTitle|help|accessibilityLabel|accessibilityHint|confirmationDialog|alert)\(\s*'
    r'|\b(?:messageText|informativeText|placeholderString|stringValue|title)\s*=\s*'
    r'|\b(?:withTitle|title|prompt|message|placeholder):\s*)'
    r'"([^"\\]*[A-Za-z][^"\\]*)"'
)


def unescape(s: str) -> str:
    return re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), s)


def specs(s: str) -> list[str]:
    return sorted(SPEC.findall(s.replace("%%", "")))


def main() -> int:
    errors: list[str] = []
    warnings: list[str] = []

    keys: dict[str, str] = {}
    for path in sorted((ROOT / "Sources").rglob("*.swift")):
        for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            where = f"{path.relative_to(ROOT)}:{n}"
            if line.lstrip().startswith("//"):
                continue
            for m in KEY.finditer(line):
                keys.setdefault(unescape(m.group(1)), where)
            if "l10n-ignore" in line:
                continue
            for m in UNWRAPPED.finditer(line):
                warnings.append(f"{where}: UI text not in L(...): \"{m.group(1)}\"")

    raw = subprocess.run(["plutil", "-convert", "json", "-o", "-", str(TABLE)],
                         capture_output=True, text=True, check=True).stdout
    table: dict[str, str] = json.loads(raw)

    for key, where in sorted(keys.items(), key=lambda kv: kv[1]):
        if key not in table:
            errors.append(f"{where}: missing Turkish translation: \"{key}\"")
        elif specs(key) != specs(table[key]):
            errors.append(f"{where}: format mismatch: \"{key}\" -> \"{table[key]}\"")
    for key in sorted(set(table) - set(keys)):
        errors.append(f"{TABLE.relative_to(ROOT)}: unused key: \"{key}\"")

    scanned = [*(ROOT / "Sources").rglob("*.swift"), *(ROOT / "Tests").rglob("*.swift"),
               *(ROOT / "scripts").glob("*"), ROOT / "Support/Info.plist", ROOT / "Support/AIDock.entitlements",
               ROOT / "Package.swift", ROOT / "README.md"]
    for path in scanned:
        if not path.is_file():
            continue
        for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if TURKISH.search(line) and "l10n-ignore" not in line and path.name != "check-l10n.py":
                errors.append(f"{path.relative_to(ROOT)}:{n}: Turkish text: {line.strip()[:100]}")

    for w in warnings:
        print("warning:", w)
    for e in errors:
        print("error:", e)
    print(f"{len(keys)} keys, {len(table)} translations, {len(errors)} errors, {len(warnings)} warnings")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
