#!/usr/bin/env python3
"""Check packaged language resources and Xcode extraction for an iPhone Debug build."""
import argparse
import json
import plistlib
import re
from pathlib import Path


FORMATS = re.compile(r"%(?:([1-9][0-9]*)\$)?(?:[-+#0 ']*)(?:\d+)?(?:\.\d+)?(lld|llu|ld|lu|lf|zu|@|d|i|u|f|g|s|%)")


def signature(text):
    arguments = []
    for position, kind in FORMATS.findall(text):
        if kind != "%":
            arguments.append((int(position or len(arguments) + 1), kind))
    return sorted(arguments)


def check(derived_data):
    app = derived_data / "Build/Products/Debug-iphoneos/CellUseDemo.app"
    targets = derived_data / "Build/Intermediates.noindex/CellUseDemo.build/Debug-iphoneos"
    problems = []
    for name, bundle in [
        ("CellUseDemo", app),
        ("SkydiveActivity", app / "PlugIns/SkydiveActivity.appex"),
        ("GlideTunnel", app / "PlugIns/GlideTunnel.appex"),
    ]:
        english = {p.name for p in (bundle / "en.lproj").glob("*.strings")}
        chinese = {p.name for p in (bundle / "zh-Hans.lproj").glob("*.strings")}
        if english != chinese or not {"Localizable.strings", "InfoPlist.strings"} <= chinese:
            problems.append(f"{name}: differing or absent localization tables")
        tables = {}
        for filename in sorted(english & chinese):
            en = plistlib.loads((bundle / "en.lproj" / filename).read_bytes())
            zh = plistlib.loads((bundle / "zh-Hans.lproj" / filename).read_bytes())
            tables[Path(filename).stem] = zh
            if en.keys() != zh.keys():
                problems.append(f"{name}/{filename}: languages have different keys")
            for key in en.keys() & zh.keys():
                if not zh[key] or signature(en[key]) != signature(zh[key]):
                    problems.append(f"{name}/{filename}: invalid translation or placeholders for {key!r}")
                if filename == "AppShortcuts.strings" and en[key].count("${applicationName}") != zh[key].count("${applicationName}"):
                    problems.append(f"{name}: missing Siri applicationName token")
        seen = set()
        for p in sorted((targets / f"{name}.build" / "Objects-normal/arm64").glob("*.stringsdata")):
            for table, entries in json.loads(p.read_text()).get("tables", {}).items():
                for item in entries:
                    for key in [item["key"], *item.get("values", [])]:
                        if not key:
                            continue
                        seen.add((table, key))
                        if key not in tables.get(table, {}):
                            problems.append(f"{name}/{p.stem}/{table}: missing {key!r}")
        if name != "GlideTunnel" and not seen:
            problems.append(f"{name}: no compiler-extracted strings found; enable SWIFT_EMIT_LOC_STRINGS")
        print(f"{name}: {len(seen)} extracted, {len(tables.get('Localizable', {}))} packaged Localizable keys")
    if problems:
        raise SystemExit("\n".join(sorted(set(problems))))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("derived_data", type=Path)
    check(parser.parse_args().derived_data)
