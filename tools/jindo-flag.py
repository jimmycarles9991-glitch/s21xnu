#!/usr/bin/env python3
"""Host-only fix for the cosmetic rdar:45025538 red status-bar strip.

At native 360x800 points UIKit selects Jindo and finds no status-bar visual
provider, so it draws a red debug strip.  Overriding the SpringBoard feature
flag in /var/preferences makes UIKit fall back to the fixed-split provider.
The system-domain plist is not the right place; the runtime override must be
under private/var/preferences.

This is idempotent and never touches the device.

Usage (root, mounted iOS root):
    sudo python3 tools/jindo-flag.py MOUNTED_ROOT
"""
import hashlib
import os
import plistlib
import sys
from pathlib import Path

REL = Path("private/var/preferences/FeatureFlags/Domain/SpringBoard.plist")
WANT = {"Jindo": {"Enabled": False}}
DATA = plistlib.dumps(WANT, fmt=plistlib.FMT_XML, sort_keys=False)
SHA = hashlib.sha256(DATA).hexdigest()
NEW_DIR_MODE = 0o777
NEW_FILE_MODE = 0o666


def ensure_parent(path):
    parent = path.parent
    missing = []
    cursor = parent
    while not cursor.exists():
        missing.append(cursor)
        if cursor.parent == cursor:
            break
        cursor = cursor.parent
    parent.mkdir(parents=True, exist_ok=True)
    for directory in reversed(missing):
        os.chmod(directory, NEW_DIR_MODE)


def main():
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} MOUNTED_ROOT", file=sys.stderr)
        return 2
    if os.geteuid() != 0:
        print("STOP: run as root", file=sys.stderr)
        return 1

    root = Path(sys.argv[1]).resolve()
    if not (root / "System/Library/CoreServices/SpringBoard.app").is_dir():
        print(f"STOP: {root} does not look like an iOS root", file=sys.stderr)
        return 1

    target = root / REL
    if target.is_file() and target.read_bytes() == DATA:
        print(f"JINDO_FLAG_ALREADY_PASS sha={SHA}")
    else:
        ensure_parent(target)
        old_mode = target.stat().st_mode & 0o777 if target.exists() else None
        with open(target, "wb") as handle:
            handle.write(DATA)
        os.chmod(target, old_mode if old_mode is not None else NEW_FILE_MODE)
        print(f"JINDO_FLAG_WRITTEN sha={SHA} rel={REL}")

    raw = target.read_bytes()
    if raw != DATA or plistlib.loads(raw) != WANT:
        raise SystemExit("STOP: Jindo flag verification failed")
    print(f"JINDO_FLAG_PASS sha={SHA} rel={REL}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
