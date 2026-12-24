#!/usr/bin/env python3
"""Copies the PNGs `xcresulttool export attachments` wrote to their attachment names."""
import json
import pathlib
import re
import shutil
import sys

source, target = map(pathlib.Path, sys.argv[1:3])
target.mkdir(parents=True, exist_ok=True)
for test in json.loads((source / "manifest.json").read_text()):
    for item in test["attachments"]:
        exported = source / item["exportedFileName"]
        if exported.suffix != ".png":
            continue
        # "light-chats_0_<uuid>.png" -> "light-chats.png"
        name = re.sub(r"_\d+_[0-9A-Fa-f-]{36}(?=\.png$)", "", item["suggestedHumanReadableName"])
        shutil.copy(exported, target / name)
        print(name)
