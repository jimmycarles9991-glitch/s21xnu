"""Run the real resolver block against two local libraries, independent of iOS."""
from pathlib import Path
import subprocess
import tempfile
src = Path('metal/redwood/redwooddrawable.m').read_text()
block = src[src.index('typedef struct rwa_texture *(*rwd_import_call)'):src.index('struct rwa_texture *\nrwd_texture_for_surface')]
assert 'dlopen(' not in block
assert 'rwd_texture_for_surface(mesa.handle, _mesa, s, p,' in Path('metal/redwood/redwoodmetal.m').read_text()
with tempfile.TemporaryDirectory() as tmp:
    p = Path(tmp)
    (p/'air.c').write_text('void *rwa_texture_from_surface(void) { return 0; }\nvoid *rwa_texture_from_surface_planes(void) { return 0; }\n')
    (p/'empty.c').write_text('void unrelated(void) {}\n')
    (p/'test.c').write_text('#include <assert.h>\n#include <stddef.h>\n#include <dlfcn.h>\nstruct rwa_device; struct rwa_texture; struct rwd_texture_shape;\n'+block+r'''
int main(int argc, char **argv) {
    assert(argc == 3);
    void *empty = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    void *air = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
    assert(empty && air);
    rwd_import_planes_call planes;
    assert(!rwd_import(NULL, &planes) && !planes);
    assert(!rwd_import_available(empty));
    assert(rwd_import_available(air));
    assert(rwd_import(air, &planes) && planes);
    assert(!rwd_import(empty, &planes) && !planes);
    assert(rwd_import(air, &planes) && planes);
    dlclose(empty);
    dlclose(air);
    return 0;
}
''')
    for name in ('air','empty'):
        subprocess.run(['clang','-dynamiclib',str(p/(name+'.c')),'-o',str(p/(name+'.dylib'))],check=True)
    subprocess.run(['clang','-Wall','-Wextra','-Werror',str(p/'test.c'),'-o',str(p/'test')],check=True)
    subprocess.run([str(p/'test'),str(p/'empty.dylib'),str(p/'air.dylib')],check=True)
print('S21SURF72 resolver regression PASS')
