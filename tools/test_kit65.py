#!/usr/bin/env python3
"""Reconstruct battery source and exercise 0212 current and fast input helpers."""
import tempfile, subprocess, re
from pathlib import Path
from test_battery_0211 import reconstruct, extract, C, CPP, PATCHES
with tempfile.TemporaryDirectory() as d:
    root=Path(d)
    reconstruct(root)
    patch=next(PATCHES.glob('0212-*.patch')).read_text()
    for section in patch.split('diff --git ')[1:]:
        if section.startswith(('a/'+C+' ', 'a/'+CPP+' ')):
            subprocess.run(['patch','-p1','--batch','--fuzz=0'],input='diff --git '+section,text=True,cwd=root,check=True)
    c=(root/C).read_text()
    cpp=(root/CPP).read_text()
    fields=re.search(r'struct sweet_batt_info \{.*?\n\};',c,re.S).group()
    assert 'setCycleCount(' not in cpp
    assert cpp.count('setTimeoutMS(1000)')==2
    assert c.count('clock_interval_to_deadline(1, NSEC_PER_SEC')==2
    assert '#define MX_FULL_POLL_TICKS 10U' in c
    src=r'''
#include <cassert>
#include <cstdint>
'''+fields+r'''
static sweet_batt_info mx_info;
static int mx_invert_current, errreg, ok, dtls;
static constexpr int MX_ADDR_CHG=0x69;
static void mx_log(const char*,...) {}
static int mx_r8(int addr,int reg,uint8_t*out) {
    assert(addr==MX_ADDR_CHG);
    if (reg==errreg) return -1;
    assert(reg==0xB2||reg==0xB4);
    *out=reg==0xB2?ok:dtls;
    return 0;
}
'''+ 'static int\n'+extract(c,'mx_current_ma')+'static void\n'+extract(c,'mx_fast_input')+r'''
int main() {
    assert(mx_current_ma(0)==0);
    assert(mx_current_ma(3200)==1000);
    assert(mx_current_ma((uint16_t)-3200)==-1000);
    assert(mx_current_ma(0x8000)==-10240);
    mx_invert_current=1; assert(mx_current_ma((uint16_t)-3200)==1000);
    ok=0x40; dtls=0x31; mx_fast_input();
    assert(mx_info.chgin && mx_info.charging && !mx_info.full);
    ok=0; errreg=0xB4; mx_fast_input(); // partial status read: retain state
    assert(mx_info.chgin && mx_info.charging);
    errreg=0; mx_fast_input();
    assert(!mx_info.chgin && !mx_info.charging && !mx_info.full);
    ok=0x40; dtls=0x33; mx_fast_input();
    assert(mx_info.chgin && !mx_info.charging && mx_info.full);
    ok=0; errreg=0xB2; mx_fast_input();
    assert(mx_info.chgin && mx_info.full);
    errreg=0; mx_fast_input();
    assert(!mx_info.chgin && !mx_info.full);
}
'''
    (root/'test.cpp').write_text(src)
    subprocess.run(['c++','-std=c++17','-Wall','-Wextra','-Werror',str(root/'test.cpp'),'-o',str(root/'test')],check=True)
    subprocess.run([str(root/'test')],check=True)
print('0212 host current polarity, plug/unplug/full, two read failure cases: PASS')
