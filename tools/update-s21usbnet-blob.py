#!/usr/bin/env python3
"""Regenerate the embedded s21usbnet payload in the XNU installer patch.

The installer patch carries a signed CI binary as base64 and a SHA-256 gate.
This helper replaces both from a verified artifact, or checks that they already
match.  It only edits the two generated fields and preserves the file's line
endings.
"""
import argparse
import base64
import hashlib
import re
import sys
from pathlib import Path

DEFAULT_PATCH = Path(__file__).resolve().parents[1] / "xnu/patches/0150-s21usbnet-install.sh"
WIDTH = 76
B64_RE = re.compile(r'(?ms)^B64 = """(?P<nl>\r?\n)(?P<body>.*?)^"""$')
WANT_RE = re.compile(r'(?m)^WANT = "[0-9a-f]{64}"$')


def fail(message):
    print("update-s21usbnet-blob: %s" % message, file=sys.stderr)
    return 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", help="verified signed arm64 s21usbnet from CI")
    parser.add_argument("patch", nargs="?", default=str(DEFAULT_PATCH), help="installer patch to update")
    parser.add_argument("--check", action="store_true", help="verify without writing")
    args = parser.parse_args()

    binary = Path(args.binary)
    patch = Path(args.patch)
    if not binary.is_file():
        return fail("not a file: %s" % binary)
    if not patch.is_file():
        return fail("not a file: %s" % patch)

    data = binary.read_bytes()
    if not data:
        return fail("empty binary: %s" % binary)

    digest = hashlib.sha256(data).hexdigest()
    encoded = base64.b64encode(data).decode("ascii")
    body = "\n".join(encoded[i:i + WIDTH] for i in range(0, len(encoded), WIDTH))

    raw = patch.read_bytes()
    newline = "\r\n" if b"\r\n" in raw else "\n"
    text = raw.decode("utf-8")
    matches_b64 = list(B64_RE.finditer(text))
    matches_want = list(WANT_RE.finditer(text))
    if len(matches_b64) != 1 or len(matches_want) != 1:
        return fail("expected exactly one B64 block and one WANT line; found %d/%d" %
                    (len(matches_b64), len(matches_want)))

    replacement_b64 = 'B64 = """%s%s%s"""' % (newline, body, newline)
    replacement_want = 'WANT = "%s"' % digest
    expected = B64_RE.sub(lambda _: replacement_b64, text, count=1)
    expected = WANT_RE.sub(lambda _: replacement_want, expected, count=1)

    decoded = base64.b64decode("".join(B64_RE.search(expected).group("body").split()), validate=True)
    if decoded != data:
        return fail("generated base64 does not round-trip")

    if args.check:
        if expected == text:
            print("OK: %s matches %s (%d bytes, sha256 %s)" % (patch, binary, len(data), digest))
            return 0
        print("MISMATCH: %s does not match %s (%d bytes, sha256 %s)" %
              (patch, binary, len(data), digest), file=sys.stderr)
        return 1

    if expected == text:
        print("unchanged: %s (%d bytes, sha256 %s)" % (patch, len(data), digest))
        return 0
    patch.write_bytes(expected.encode("utf-8"))
    print("updated: %s from %s (%d bytes, sha256 %s)" % (patch, binary, len(data), digest))
    return 0


if __name__ == "__main__":
    sys.exit(main())
