#!/usr/bin/env python3
"""Brings the String Catalog in line with the `Text("…", bundle: .module)` in ImuksUI, as Xcode would.

Keeps translations and plurals of the strings still used. Run it after changing any text.
"""
import json
import pathlib
import re

UI = pathlib.Path(__file__).parent.parent / "Packages/ImuksUI/Sources/ImuksUI"
CATALOG = UI / "Resources/Localizable.xcstrings"
NUMBERS = re.compile(r"(count|newMessages|threadReplies)$")


def keys(source):
    for start in re.finditer(r'Text\(\s*"', source):
        i, key = start.end(), ""
        while source[i] != '"':
            if source[i : i + 2] == "\\(":
                depth, begin = 1, i + 2
                i = begin
                while depth:
                    depth += {"(": 1, ")": -1}.get(source[i], 0)
                    i += 1
                key += "%lld" if NUMBERS.search(source[begin : i - 1]) else "%@"
            elif source[i] == "\\":
                key += {"n": "\n"}.get(source[i + 1], source[i + 1])
                i += 2
            else:
                key += source[i]
                i += 1
        if re.match(r'",\s*bundle: \.module\)', source[i:]):
            yield key


used = {key for file in UI.rglob("*.swift") for key in keys(file.read_text())}
catalog = json.loads(CATALOG.read_text())
old = catalog["strings"]
catalog["strings"] = {key: old.get(key, {}) for key in sorted(used)}
CATALOG.write_text(json.dumps(catalog, indent=2, ensure_ascii=False) + "\n")
print("added:", sorted(used - old.keys()), "\nremoved:", sorted(old.keys() - used))
