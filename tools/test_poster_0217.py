"""Exercise the actual thumbnail sampling helper from the XNU patch on host."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

patch = Path(__file__).resolve().parents[1] / "xnu/patches/0217-s21-wallpaper-thumbnail-samples.patch"
added = "\n".join(line[1:] for line in patch.read_text().splitlines()
                  if line.startswith("+") and not line.startswith("+++"))
helper = added.split("/* Sample only", 1)[1]
helper = "/* Sample only" + helper.split("sc_transfer(uint32_t", 1)[0]
source = r"""
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>
enum { SC_BGRA, SC_W30R };
struct sc_plane { uint8_t *p; uint32_t w, h, bpr; };
static int tracing = 0;
static std::string record;
static bool PE_parse_boot_argn(const char *name, int *value, size_t size) {
    assert(!strcmp(name, "s21postertrace") && size == sizeof(int));
    *value = tracing;
    return true;
}
static void sweet_mali_log_str(const char *line) { record = line; }
""" + helper + r"""
static void put(const sc_plane &p, unsigned x, unsigned y, uint32_t pixel) {
    memcpy(p.p + size_t(y) * p.bpr + 4 * x, &pixel, sizeof(pixel));
}
int main() {
    sc_plane upstream {nullptr, 1125, 2436, 4608};
    sc_plane src {nullptr, 282, 609, 1152};
    sc_plane dst {nullptr, 94, 203, 400};
    assert(!sc_thumb_wanted("SpringBoard", SC_BGRA, SC_BGRA, src, dst));
    tracing = 1;
    assert(!sc_thumb_wanted("mediaserverd", SC_BGRA, SC_BGRA, src, dst));
    assert(!sc_thumb_wanted("SpringBoard", SC_W30R, SC_BGRA, src, dst));
    assert(!sc_thumb_wanted("Preferences", SC_BGRA, SC_BGRA, dst, src));
    assert(sc_thumb_wanted("SpringBoard", SC_BGRA, SC_BGRA, upstream, src));
    assert(sc_thumb_wanted("PosterBoard", SC_BGRA, SC_BGRA, src, dst));
    assert(sc_thumb_wanted("Preferences", SC_BGRA, SC_BGRA, src, dst));

    std::vector<uint8_t> a(src.bpr * src.h), b(dst.bpr * dst.h);
    src.p = a.data();
    dst.p = b.data();
    for (unsigned y = 0; y < dst.h; ++y)
        for (unsigned x = 0; x < dst.w; ++x) {
            uint32_t pixel = (y < dst.h / 2 ? 0x00010101U : 0) |
                (x < dst.w / 2 ? 0xff000000U : 0);
            put(src, 3 * x, 3 * y, pixel);
            put(dst, x, y, pixel);
        }
    sc_thumb_grid sampled;
    sc_thumb_sample(src, dst.w, dst.h, 3U << 16, 3U << 16, sampled);
    assert(sampled.rgb == 0xffffffffULL);
    assert(sampled.alpha == 0x0f0f0f0f0f0f0f0fULL);
    sc_thumb_report("SpringBoard", 604, 605, dst, sampled);
    assert(record == "S21POSTER: THUMB85 SpringBoard 604->605 94x203 "
                     "rgb=00000000ffffffff/00000000ffffffff "
                     "a=0f0f0f0f0f0f0f0f/0f0f0f0f0f0f0f0f diff=0");
    put(dst, dst.w / 16, dst.h / 16, 0);
    sc_thumb_report("SpringBoard", 604, 605, dst, sampled);
    assert(record.find("diff=1") != std::string::npos);
    for (unsigned i = 0; i < 21; ++i)
        assert(sc_thumb_wanted("SpringBoard", SC_BGRA, SC_BGRA, src, dst));
    assert(!sc_thumb_wanted("SpringBoard", SC_BGRA, SC_BGRA, src, dst));
    puts("THUMB85 host tests passed");
}
"""
with TemporaryDirectory() as temp:
    test = Path(temp) / "test.cpp"
    test.write_text(source)
    program = test.with_suffix("")
    subprocess.run(["c++", "-std=c++17", "-Wall", "-Wextra", "-Werror", str(test),
                    "-o", str(program)], check=True)
    subprocess.run([program], check=True)
