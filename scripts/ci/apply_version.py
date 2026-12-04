#!/usr/bin/env python3
"""Set CFBundleShortVersionString / CFBundleVersion in an Info.plist.

The repository plist is XML and should keep its formatting, so the common
case rewrites only the two <string> values.  Binary plists fall back to
plistlib.
"""
from __future__ import annotations

import argparse
import plistlib
import re
import sys
from pathlib import Path
from xml.sax.saxutils import escape


def set_xml_key(text: str, key: str, value: str) -> str | None:
    pattern = re.compile(
        rf"(<key>{re.escape(key)}</key>\s*<string>)(.*?)(</string>)",
        re.DOTALL,
    )
    updated, count = pattern.subn(
        lambda match: f"{match.group(1)}{escape(value)}{match.group(3)}",
        text,
        count=1,
    )
    return updated if count else None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--plist", required=True, help="Info.plist to update")
    parser.add_argument("--version", required=True, help="CFBundleShortVersionString")
    parser.add_argument(
        "--build",
        help="CFBundleVersion (defaults to --version)",
    )
    parser.add_argument(
        "--base-only",
        action="store_true",
        help="also write CFBundleVersion = --version",
    )
    args = parser.parse_args()

    path = Path(args.plist)
    if not path.is_file():
        print(f"apply-version: missing {path}", file=sys.stderr)
        return 1

    build = args.version if args.base_only else (args.build or args.version)
    values = {
        "CFBundleShortVersionString": args.version,
        "CFBundleVersion": build,
    }

    data = path.read_bytes()
    if data.startswith(b"bplist"):
        plist = plistlib.loads(data)
        plist.update(values)
        path.write_bytes(plistlib.dumps(plist, fmt=plistlib.FMT_BINARY, sort_keys=False))
        return 0

    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        text = None

    if text is not None:
        updated = text
        for key, value in values.items():
            next_text = set_xml_key(updated, key, value)
            if next_text is None:
                updated = None
                break
            updated = next_text
        if updated is not None:
            path.write_text(updated, encoding="utf-8")
            return 0

    plist = plistlib.loads(data)
    plist.update(values)
    path.write_bytes(plistlib.dumps(plist, sort_keys=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
