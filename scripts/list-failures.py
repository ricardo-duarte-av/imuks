#!/usr/bin/env python3
"""Prints each failed UI test with its message, file and line, from `xcresulttool get test-results tests`."""
import json
import sys


def walk(node, test=""):
    if node.get("nodeType") == "Test Case":
        test = node.get("name", "")
    if node.get("nodeType") == "Failure Message":
        print(f"FAILED {test}: {node.get('name')}")
    for child in node.get("children", []):
        walk(child, test)


for root in json.load(open(sys.argv[1])).get("testNodes", []):
    walk(root)
