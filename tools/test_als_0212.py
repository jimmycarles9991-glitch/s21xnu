#!/usr/bin/env python3
"""Compile the exact ALS ramp helper in the patch and exercise four cycles."""
import pathlib
import re
import subprocess
import tempfile
import sys

patch = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else next(
    pathlib.Path(__file__).resolve().parents[1].glob("xnu/patches/*-s21-p3s-als-hid.patch"))
added = "\n".join(line[1:] for line in patch.read_text().splitlines()
                  if line.startswith("+") and not line.startswith("+++"))
defines = "\n".join(re.findall(r"^#define SWEET_ALS_[^\n]+", added, re.M))
helper = re.search(r"static UInt32\nsweet_als_ramp_level\(UInt32 step\)\n\{.*?\n\}", added, re.S).group()
source = "#include <cassert>\n#include <cstdint>\nusing UInt32 = uint32_t;\n" + defines + "\n" + helper + r"""
int main() {
    for (UInt32 s=0; s<160; ++s) {
        UInt32 v=sweet_als_ramp_level(s);
        assert(v<=150000);
        assert(v==sweet_als_ramp_level(s%40));
        assert(v==sweet_als_ramp_level(39-s%40));
        if (s%40<19) assert(v<sweet_als_ramp_level(s+1));
        if (s%40>=20 && s%40<39) assert(v>sweet_als_ramp_level(s+1));
    }
    assert(sweet_als_ramp_level(0)==0);
    assert(sweet_als_ramp_level(19)==150000);
    assert(sweet_als_ramp_level(20)==150000);
    assert(sweet_als_ramp_level(39)==0);
    assert(sweet_als_ramp_level(159)==0);
    assert(sweet_als_ramp_level(UINT32_MAX)<=150000);
    assert(SWEET_ALS_MAX_PERIOD_S*1000U/40U==90000U);
}
"""
with tempfile.TemporaryDirectory() as tmp:
    cpp=pathlib.Path(tmp)/"test.cpp"
    exe=pathlib.Path(tmp)/"test"
    cpp.write_text(source)
    subprocess.run(["c++","-std=c++17","-Wall","-Wextra","-Werror",str(cpp),"-o",str(exe)],check=True)
    subprocess.run([str(exe)],check=True)
print("ALS: 160 samples, four cycles, symmetry, endpoints, bounds: PASS")
