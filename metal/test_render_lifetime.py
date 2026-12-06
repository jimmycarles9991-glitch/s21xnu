"""Exercise the production binding helper with manually retained objects."""
from pathlib import Path
import subprocess
import tempfile

src = Path("metal/redwood/redwoodmetal.m").read_text()
begin = src.index("static void\nrw_replace_render_binding(")
end = src.index("@implementation RedwoodMetalRenderEncoder", begin)
helper = src[begin:end]
assert "rw_replace_render_binding(&_fragmentTextures[index], texture);" in src

with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "lifetime.m"
    path.write_text("#import <Foundation/Foundation.h>\n#include <assert.h>\n"
                    + helper + r"""
static unsigned destroyed;
@interface Binding : NSObject
@end
@implementation Binding
- (void)dealloc { ++destroyed; [super dealloc]; }
@end
int main(void) {
    @autoreleasepool {
        id slot = nil;
        id first = [[Binding alloc] init];
        rw_replace_render_binding(&slot, first);
        [first release];
        assert(destroyed == 0);
        rw_replace_render_binding(&slot, slot);
        assert(destroyed == 0);
        id recorded = [slot retain];
        id second = [[Binding alloc] init];
        rw_replace_render_binding(&slot, second);
        [second release];
        assert(destroyed == 0 && slot == second);
        [recorded release];
        assert(destroyed == 1);
        rw_replace_render_binding(&slot, nil);
        assert(destroyed == 2 && slot == nil);
    }
}
""")
    executable = path.with_suffix("")
    subprocess.run(["xcrun", "-sdk", "macosx", "clang", "-fno-objc-arc", "-Wall", "-Wextra",
                    "-Werror", "-framework", "Foundation", str(path), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
print("Render binding lifetime PASS")
