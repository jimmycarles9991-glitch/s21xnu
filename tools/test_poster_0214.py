#!/usr/bin/env python3
"""Compile the exact VFS lookup filter added by 0214 with a minimal host stub."""
from pathlib import Path
import re, subprocess, tempfile, sys
path = Path(sys.argv[1]) if len(sys.argv)>1 else next(Path(__file__).resolve().parents[1].glob("xnu/patches/0214-*.patch"))
s = "\n".join(line[1:] for line in path.read_text().splitlines() if line.startswith("+") and not line.startswith("+++"))
fn = re.search(r"static unsigned s21_poster_files;.*?\n}\n", s, re.S).group()
stub = '\n#include <assert.h>\n#include <stdbool.h>\n#include <stdio.h>\n#include <string.h>\n#define MAXPATHLEN 1024\n#define os_atomic_inc_orig(x, y) ((*(x))++)\nstruct proc { char p_comm[32]; };\ntypedef struct proc *proc_t;\nstatic int en=1, logs;\nstatic int PE_parse_boot_argn(const char *a, int *v, size_t n) { (void)a; (void)n; *v=en; return 1; }\nstatic const char *strnstr(const char *a,const char *b,size_t n) { (void)n; return strstr(a,b); }\nstatic void sweet_mali_log_str(const char *line) { assert(strstr(line,"S21POSTER:")); logs++; }\n'
test = 'int main(void) {\n  struct proc p={"AegirPoster"}, q={"backboardd"};\n  s21_poster_lookup_trace(&p,"/private/var/mobile/Media/Photo.car",2);\n  s21_poster_lookup_trace(&q,"/usr/bin/RedwoodMetal.bundle",0);\n  s21_poster_lookup_trace(&p,"/System/Library/A.car",0);\n  assert(logs==0);\n  en=0; s21_poster_lookup_trace(&p,"/usr/bin/RedwoodMetal.bundle",0); assert(logs==0);\n  en=1;\n  for(int i=0;i<80;i++) s21_poster_lookup_trace(&p,"/System/Library/Missing.metallib",2);\n  assert(logs==32);\n  for(int i=0;i<80;i++) s21_poster_lookup_trace(&p,"/usr/bin/RedwoodMetal.bundle/RedwoodMetal",0);\n  assert(logs==48);\n}\n'

with tempfile.TemporaryDirectory() as d:
    f=Path(d)/"test.c"
    exe=Path(d)/"test"
    f.write_text(stub+fn+test)
    subprocess.run(["cc","-Wall","-Wextra","-Werror",str(f),"-o",str(exe)],check=True)
    subprocess.run([str(exe)],check=True)
print("Poster lookup scope and limits: PASS")
