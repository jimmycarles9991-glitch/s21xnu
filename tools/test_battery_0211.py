#!/usr/bin/env python3
"""Reconstruct the 0211 sources and execute their low-battery/time helpers on the host."""
from pathlib import Path
import os
import re
import subprocess
import tempfile

PATCHES = Path(__file__).resolve().parents[1] / "xnu" / "patches"
C = "bsd/dev/sweet_max77705.c"
CPP = "iokit/Kernel/arm/S21Battery.cpp"


def reconstruct(root):
    for prefix, rel in [("0123", C), ("0127", CPP)]:
        file = next(PATCHES.glob(prefix + "-*.sh"))
        source = file.read_text().split(f"cat > {rel} <<'EOF_SWEET_SRC'\n", 1)[1]
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source.split("\nEOF_SWEET_SRC\n", 1)[0] + "\n")
    for prefix in ["0182", "0187", "0188", "0191", "0211"]:
        patch = next(PATCHES.glob(prefix + "-*.patch")).read_text()
        selected = [
            "diff --git " + section
            for section in patch.split("diff --git ")[1:]
            if section.startswith(("a/" + C + " ", "a/" + CPP + " "))
        ]
        subprocess.run(["patch", "-p1", "--batch", "--fuzz=0"], input="".join(selected),
                       text=True, cwd=root, check=True)


def extract(source, name):
    start = source.index(name + "(")
    # These helpers each use a two-line signature and complete block.
    end = source.index("\n}\n", start) + 3
    return source[start:end]


def main():
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        reconstruct(root)
        c = (root / C).read_text()
        cpp = (root / CPP).read_text()
        def fields(src):
            struct = re.search(r"struct sweet_batt_info \{.*?\n\};", src, re.S).group()
            return re.sub(r"\s+", " ", re.sub(r"/\*.*?\*/", "", struct, flags=re.S))
        assert fields(c) == fields(cpp), "cross-TU ABI mismatch"
        assert re.search(r"mx_info.valid = 0;\s*mx_lowcnt = 0;[^\n]*\n\s*return;", c)
        assert "cc != 0xffff" in c and "cycles_valid" in c
        assert 'removeProperty("Temperature")' in cpp and "2500" not in cpp
        assert "mx_info.temp_live = 0;" in c and "mx_info.temp_live = 1;" in c
        assert "draining && s21_warn" in cpp and "draining && s21_crit" in cpp
        host = r"""
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstdarg>
""" + fields(c) + r"""
static sweet_batt_info mx_info;
static unsigned mx_low_pct = 2, mx_lowcnt;
static int read_error, input_bits, sync_input_bits = -1;
static int synced, rebooted, sync_read_error;
static constexpr int MX_ADDR_CHG = 0x69;
static void mx_log(const char *, ...) {}
static int mx_r8(int address, int reg, uint8_t *out) {
    assert(address == MX_ADDR_CHG && reg == 0xB2);
    if (read_error) return -1;
    *out = (uint8_t)input_bits;
    return 0;
}
static int sync_internal() {
    ++synced;
    if (sync_input_bits >= 0) input_bits = sync_input_bits;
    if (sync_read_error) read_error = 1;
    return 0;
}
static void sweet_reboot_recovery_ext(const char *) { assert(synced); ++rebooted; }
""" + "static int\n" + extract(c, "mx_no_external_power") + "static void\n" + extract(c, "mx_low_guard") + "static int\n" + extract(cpp, "s21_time_remaining") + r"""
static void reset() {
    mx_info = {}; mx_info.valid = 1; mx_info.soc_x10 = 20; mx_info.mv = 3500;
    mx_low_pct = 2; mx_lowcnt = 0; read_error = input_bits = synced = rebooted = sync_read_error = 0;
    sync_input_bits = -1;
}
int main() {
    reset(); mx_low_guard(); assert(mx_lowcnt == 1 && !rebooted); mx_low_guard(); assert(synced == 1 && rebooted == 1);
    reset(); mx_info.chgin = 1; mx_low_guard(); mx_low_guard(); assert(rebooted == 1); // old cabled state not trusted
    reset(); mx_info.chgin = 0; input_bits = 0x40; mx_low_guard(); mx_low_guard(); assert(!mx_lowcnt && !rebooted);
    reset(); input_bits = 0x20; mx_low_guard(); mx_low_guard(); assert(!mx_lowcnt && !rebooted); // wireless
    reset(); mx_low_guard(); read_error = 1; mx_low_guard(); assert(!mx_lowcnt); read_error = 0; mx_low_guard(); assert(!rebooted);
    reset(); mx_low_guard(); mx_info.valid = 0; mx_low_guard(); assert(!mx_lowcnt); mx_info.valid = 1; mx_low_guard(); assert(!rebooted);
    reset(); sync_input_bits = 0x40; mx_low_guard(); mx_low_guard(); assert(synced == 1 && !rebooted && !mx_lowcnt);
    reset(); sync_read_error = 1; mx_low_guard(); mx_low_guard(); assert(synced == 1 && !rebooted && !mx_lowcnt);
    reset(); mx_low_pct = 0; mx_info.mv = 3000; mx_low_guard(); mx_low_guard(); assert(!rebooted);
    reset(); mx_info.soc_x10 = 500; mx_info.mv = 3300; mx_low_guard(); mx_low_guard(); assert(rebooted == 1);
    reset(); mx_info.soc_x10 = 21; mx_info.mv = 3301; mx_low_guard(); mx_low_guard(); assert(!rebooted);
    sweet_batt_info b{}; b.valid = 1; b.avg_ma = -500;
    assert(s21_time_remaining(b, false, false, false, 2500, 5000) == 300);
    b.avg_ma = 1000; assert(s21_time_remaining(b, false, true, true, 2500, 5000) == 150);
    b.avg_ma = 0; assert(s21_time_remaining(b, true, false, true, 5000, 5000) == 0);
    assert(s21_time_remaining(b, false, false, false, 2500, 5000) == -1);
    b.avg_ma = -50; assert(s21_time_remaining(b, false, false, false, 8000, 8000) == -1);
    b.avg_ma = -51; assert(s21_time_remaining(b, false, false, false, 8000, 8000) == -1);
    b.avg_ma = -100; assert(s21_time_remaining(b, false, false, false, 2400, 5000) == 1440);
    assert(s21_time_remaining(b, false, false, true, 2500, 5000) == -1);
    b.valid = 0; assert(s21_time_remaining(b, true, false, true, 5000, 5000) == -1);
    puts("0211 battery: ABI, patch chain, 11 low guards and 9 time estimates OK");
}
"""
        program = root / "host.cpp"
        program.write_text(host)
        exe = root / "host"
        subprocess.run([os.environ.get("CXX", "c++"), "-std=c++17", "-Wall", "-Wextra",
                        "-Werror", str(program), "-o", str(exe)], check=True)
        subprocess.run([str(exe)], check=True)


if __name__ == "__main__":
    main()
