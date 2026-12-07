#!/usr/bin/env python3
"""Reassemble the private Aegir vertex AIR capture from an S21 boot log."""

import argparse
import base64
import binascii
import hashlib
import os
from pathlib import Path
import re
import zlib


RECORD = re.compile(
    r"S21RWM69\[([0-9]+)\]: W (?:AIR81|PSO) S21AIR81 "
    r"(?:bytes=([0-9]{1,4}) chunks=([0-9]{1,3})"
    r"|([0-9]{1,3})/([0-9]{1,3}) ([A-Za-z0-9+/=]{1,76})"
    r"|(compression-failed))(?=\s|$)"
)


def read_capture(lines, requested_pid=None):
    pids = set()
    header = None
    chunks = {}
    chunk_totals = set()
    failed = False
    for line in lines:
        for record in RECORD.finditer(line):
            pid, size, total, index, reported_total, part, failure = record.groups()
            pid = int(pid)
            if requested_pid is not None and pid != requested_pid:
                continue
            pids.add(pid)
            if len(pids) > 1:
                raise ValueError("multiple Aegir processes in the log. Select one with --pid")
            if failure:
                failed = True
            if size is not None:
                current = (int(size), int(total))
                if header is not None and header != current:
                    raise ValueError("conflicting capture headers")
                header = current
            if part is not None:
                index = int(index)
                chunk_totals.add(int(reported_total))
                if not 1 <= index <= 159:
                    raise ValueError("chunk index outside the capture limit")
                if chunks.setdefault(index, part) != part:
                    raise ValueError(f"conflicting copies of chunk {index}")

    if failed:
        raise ValueError("Aegir reported compression failure")
    if header is None:
        raise ValueError("S21AIR81 capture header missing")
    size, total = header
    if not (4 <= size <= 8192 and 1 <= total <= 159):
        raise ValueError("capture size or chunk count outside the limits")
    if chunk_totals - {total} or any(index > total for index in chunks):
        raise ValueError("chunk numbering disagrees with the capture header")
    missing = [index for index in range(1, total + 1) if index not in chunks]
    if missing:
        missing_list = ", ".join(map(str, missing))
        raise ValueError(f"capture incomplete ({len(chunks)}/{total}). Missing: {missing_list}")
    if any(len(chunks[index]) != 76 or "=" in chunks[index] for index in range(1, total)):
        raise ValueError("truncated or padded intermediate chunk")

    try:
        compressed = base64.b64decode(
            "".join(chunks[index] for index in range(1, total + 1)), validate=True
        )
    except binascii.Error as exc:
        raise ValueError("invalid base64 capture") from exc

    # Accept both a bare DEFLATE stream and a zlib-framed stream.
    for window_bits in (-zlib.MAX_WBITS, zlib.MAX_WBITS):
        decoder = zlib.decompressobj(window_bits)
        try:
            data = decoder.decompress(compressed, size + 1)
        except zlib.error:
            continue
        if (len(data) == size and decoder.eof and not decoder.unused_data
                and data.startswith((b"BC\xc0\xde", b"\xde\xc0\x17\x0b"))):
            return data
    raise ValueError("capture failed DEFLATE, length or LLVM bitcode validation")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("output", type=Path, help="new private .bc file (keep outside git)")
    parser.add_argument("--pid", type=int)
    args = parser.parse_args()
    try:
        with args.log.open(encoding="utf-8", errors="replace") as log:
            data = read_capture(log, args.pid)
        descriptor = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "wb") as output:
            output.write(data)
    except (OSError, ValueError) as exc:
        parser.exit(1, f"{parser.prog}: {exc}\n")
    print(f"{len(data)} bytes. SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
