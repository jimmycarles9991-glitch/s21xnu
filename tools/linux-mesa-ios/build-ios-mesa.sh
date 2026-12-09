#!/usr/bin/env bash
# Fresh Mesa 26.2.4 Panfrost iOS cross-build for the S21 Mali-G78 port.
#
# This script never uses the deleted Mesa tree/branch. It downloads the pinned
# upstream tarball, applies tools/linux-mesa-ios/patch_mesa_{ios,g78}.py, builds
# libs21drm.dylib plus EGL/GLES, and writes signed artifacts to OUT_DIR.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
HERE="$ROOT/tools/linux-mesa-ios"
MESA_VERSION=${MESA_VERSION:-26.2.4}
MESA_SHA256=${MESA_SHA256:-bce5f7fbebb934373b86c999a064d52fb5065878dc57f287f95346648ec832e9}
MESA_URL=${MESA_URL:-https://archive.mesa3d.org/mesa-${MESA_VERSION}.tar.xz}
WORK_DIR=${WORK_DIR:-/tmp/opencode/s21-ios-mesa}
OUT_DIR=${OUT_DIR:-$ROOT/out/linux-mesa-ios}
IOS_MIN=${IOS_MIN:-16.0}
SDK=${SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}

command -v curl >/dev/null || { echo "curl missing" >&2; exit 1; }
command -v xcrun >/dev/null || { echo "xcrun/iOS SDK required" >&2; exit 1; }
command -v meson >/dev/null || { echo "meson required (pip install meson ninja)" >&2; exit 1; }
command -v ninja >/dev/null || { echo "ninja required (pip install meson ninja)" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 required" >&2; exit 1; }
[[ -d "$SDK" ]] || { echo "SDK missing: $SDK" >&2; exit 1; }

SPIRV_TOOLS_PREFIX=""
if command -v brew >/dev/null 2>&1; then
   SPIRV_TOOLS_PREFIX=$(brew --prefix spirv-tools 2>/dev/null || true)
   LLVM_PREFIX=$(brew --prefix llvm 2>/dev/null || true)
   if [[ -n "$LLVM_PREFIX" && -x "$LLVM_PREFIX/bin/llvm-config" ]]; then
      export PATH="$LLVM_PREFIX/bin:$PATH"
   fi
   # spirv-llvm-translator is keg-only; meson needs its .pc file to find
   # LLVMSPIRVLib at the version that matches Homebrew's LLVM.
   for pkg in llvm spirv-llvm-translator spirv-tools; do
      p=$(brew --prefix "$pkg" 2>/dev/null || true)
      if [[ -n "$p" && -d "$p/lib/pkgconfig" ]]; then
         export PKG_CONFIG_PATH="$p/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
      fi
   done
fi
command -v llvm-config >/dev/null || { echo "llvm-config required (brew install llvm)" >&2; exit 1; }
LLVM_CONFIG=$(command -v llvm-config)
export LLVM_CONFIG

mkdir -p "$WORK_DIR" "$OUT_DIR"
TARBALL="$WORK_DIR/mesa-${MESA_VERSION}.tar.xz"
if [[ ! -f "$TARBALL" ]]; then
   curl -fL --retry 3 -o "$TARBALL" "$MESA_URL"
fi
ACTUAL=$(shasum -a 256 "$TARBALL" | awk '{print $1}')
if [[ "$ACTUAL" != "$MESA_SHA256" ]]; then
   echo "ERROR: Mesa tarball SHA-256 $ACTUAL != $MESA_SHA256" >&2
   exit 1
fi

MESA="$WORK_DIR/mesa"
rm -rf "$MESA"
mkdir -p "$MESA"
tar xf "$TARBALL" -C "$MESA" --strip-components=1
python3 "$HERE/patch_mesa_ios.py" "$MESA"
python3 "$HERE/patch_mesa_g78.py" "$MESA"
# S21_AIR=1: Jesvi-iOS's AIR frontend (Metal shaders -> NIR) and libredwoodair, built after
# everything else and never fatal while it is being ported to Mesa 26.2 (air/NOTICE.md).
if [[ "${S21_AIR:-0}" == 1 ]]; then
   rm -rf "$MESA/src/compiler/air"
   mkdir -p "$MESA/src/compiler/air"
   cp "$HERE"/air/*.c "$HERE"/air/*.h "$HERE"/air/meson.build "$MESA/src/compiler/air/"
   python3 - "$MESA" <<'PY'
import sys
m = sys.argv[1] + "/src/compiler/meson.build"
s = open(m).read()
assert "subdir('spirv')\n" in s, "no subdir('spirv') in src/compiler/meson.build"
s = s.replace("subdir('spirv')\n", "subdir('spirv')\nsubdir('air')\n", 1)
open(m, "w").write(s)
PY
   cat "$HERE/air/panfrost-s21.meson" >> "$MESA/src/gallium/drivers/panfrost/meson.build"
fi

# Host-model test must pass before an iOS build is attempted.
CC=${CC:-cc} MESA_DIR="$MESA" "$HERE/shim/build-host-test.sh"

# Shared shim. Both EGL and the Panfrost DRI dylib link this one dylib, so
# BO/syncobj state is not duplicated across the two images.
SHIM="$OUT_DIR/libs21drm.dylib"
xcrun clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$IOS_MIN" \
   -O2 -fPIC -dynamiclib \
   -I"$HERE/shim" -I"$HERE/include" -I"$MESA/include" \
   "$HERE/shim/s21_drm.c" "$HERE/shim/s21_iokit_darwin.c" \
   -framework CoreFoundation -framework IOKit \
   -Wl,-install_name,@rpath/libs21drm.dylib -o "$SHIM"
codesign -f -s - "$SHIM"

# Native (build-machine) shim: the native panfrost compiler links pan_kmod.c,
# which includes our fake <xf86drm.h>. Only the host-test IOKit backend is needed.
NATIVE_SHIM="$WORK_DIR/native-shim"
mkdir -p "$NATIVE_SHIM"
xcrun -sdk macosx clang -arch x86_64 -dynamiclib -DS21_HOST_TEST \
   -I"$HERE/shim" -I"$HERE/include" -I"$MESA/include" \
   "$HERE/shim/s21_drm.c" "$HERE/shim/s21_iokit_host.c" -pthread \
   -o "$NATIVE_SHIM/libs21drm.dylib"

# Mesa's CLC shader compiler tools must be built for the Mac (build machine)
# and then reused with -Dmesa-clc=system; a cross build cannot link its native
# vtn_bindgen2 against host libraries.
CLC_BUILD="$WORK_DIR/native-clc"
rm -rf "$CLC_BUILD"
meson setup "$CLC_BUILD" "$MESA" \
   --wrap-mode=nofallback --buildtype=release \
   -Dprefix="$WORK_DIR/clc-prefix" -Dlibdir=lib \
   -Dgallium-drivers=panfrost -Dvulkan-drivers= -Dplatforms= \
   -Dglx=disabled -Dgles1=disabled -Dgles2=disabled -Degl=disabled -Dgbm=disabled \
   -Dglvnd=disabled -Dllvm=enabled -Dmesa-clc=enabled -Dinstall-mesa-clc=true \
   -Dprecomp-compiler=enabled -Dinstall-precomp-compiler=true \
   -Dzstd=disabled -Dxmlconfig=disabled -Dexpat=disabled \
   -Dvalgrind=disabled -Dlibunwind=disabled -Dvideo-codecs= -Dtools= \
   -Dbuild-tests=false -Dgallium-va=disabled -Dlmsensors=disabled \
   -Dc_args="-DS21_IOS -I$HERE/shim -I$HERE/include" \
   -Dc_link_args="-L$NATIVE_SHIM -ls21drm -Wl,-rpath,$NATIVE_SHIM"
ninja -C "$CLC_BUILD" \
   src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2 \
   src/panfrost/clc/panfrost_compile

export PATH="$CLC_BUILD/src/compiler/clc:$CLC_BUILD/src/compiler/spirv:$CLC_BUILD/src/panfrost/clc:$PATH"

CROSS="$WORK_DIR/ios-arm64.cross"
cat > "$CROSS" <<EOF
[binaries]
c = ['xcrun', '-sdk', 'iphoneos', 'clang']
cpp = ['xcrun', '-sdk', 'iphoneos', 'clang++']
objc = ['xcrun', '-sdk', 'iphoneos', 'clang']
objcxx = ['xcrun', '-sdk', 'iphoneos', 'clang++']
ar = ['xcrun', '-sdk', 'iphoneos', 'ar']
strip = ['xcrun', '-sdk', 'iphoneos', 'strip']
pkg-config = ['pkg-config']
llvm-config = ['$LLVM_CONFIG']

[properties]
sys_root = '$SDK'
# iOS has no KMS/DRM sysfs, so Mesa's meson.build normally leaves HAVE_LIBDRM
# undefined and compiles out all EGL_LINUX_DMA_BUF_EXT handling. The S21 port
# supplies libdrm-shaped functions through libs21drm.dylib and fake headers in
# $HERE/include, so define it explicitly to enable dma-buf EGLImage imports.
c_args = ['-arch', 'arm64', '-isysroot', '$SDK', '-miphoneos-version-min=$IOS_MIN',
          '-DS21_IOS', '-DHAVE_LIBDRM', '-I$HERE/shim', '-I$HERE/include'
          ${SPIRV_TOOLS_PREFIX:+, '-I$SPIRV_TOOLS_PREFIX/include'}]
cpp_args = ['-arch', 'arm64', '-isysroot', '$SDK', '-miphoneos-version-min=$IOS_MIN',
            '-DS21_IOS', '-DHAVE_LIBDRM', '-I$HERE/shim', '-I$HERE/include'
            ${SPIRV_TOOLS_PREFIX:+, '-I$SPIRV_TOOLS_PREFIX/include'}]
c_link_args = ['-arch', 'arm64', '-isysroot', '$SDK', '-miphoneos-version-min=$IOS_MIN',
               '-L$OUT_DIR', '-ls21drm']
cpp_link_args = ['-arch', 'arm64', '-isysroot', '$SDK', '-miphoneos-version-min=$IOS_MIN',
                 '-L$OUT_DIR', '-ls21drm']

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
EOF

BUILD="$WORK_DIR/build"
rm -rf "$BUILD"
# The iOS target must not link macOS/Homebrew LLVM or SPIRV-Tools. Shader
# compilation is handled by the native mesa_clc/panfrost_compile tools built above.
meson setup "$BUILD" "$MESA" --cross-file "$CROSS" \
   --wrap-mode=nofallback --buildtype=release \
   -Dprefix=/usr/local/s21-mesa -Dlibdir=lib \
   -Dgallium-drivers=panfrost -Dvulkan-drivers= -Dplatforms= \
   -Dglx=disabled -Dgles1=disabled -Dgles2=enabled -Degl=enabled -Dgbm=disabled \
   -Dglvnd=disabled -Dllvm=disabled -Dmesa-clc=system -Dprecomp-compiler=system -Dpanfrost-rust=false \
   -Dspirv-tools=disabled -Dzstd=disabled -Dxmlconfig=disabled -Dexpat=disabled \
   -Dshader-cache=enabled -Dshader-cache-default=false -Dvalgrind=disabled \
   -Dlibunwind=disabled -Dvideo-codecs= -Dtools= -Dbuild-tests=false \
   -Dgallium-va=disabled -Dlmsensors=disabled
ninja -C "$BUILD"

# Copy and normalise install names so the bundle is relocatable on iOS.
cp -v "$BUILD"/src/egl/libEGL*.dylib "$OUT_DIR/" 2>/dev/null || true
cp -v "$BUILD"/src/mesa/glapi/es2api/libGLESv2*.dylib "$OUT_DIR/" 2>/dev/null || true
cp -v "$BUILD"/src/gallium/targets/dri/libgallium*.dylib "$OUT_DIR/" 2>/dev/null || true

install_name_fix() {
   local f=$1 name
   name=$(basename "$f")
   install_name_tool -id "@rpath/$name" "$f"
   otool -L "$f" | awk '/lib(EGL|GLESv2|gallium|s21drm)/ {print $1}' | while read -r old; do
      [[ -n "$old" ]] || continue
      install_name_tool -change "$old" "@rpath/$(basename "$old")" "$f"
   done
   codesign -f -s - "$f"
}
for f in "$OUT_DIR"/*.dylib; do install_name_fix "$f"; done
# The EAGL shim is inserted into backboardd, whose own LC_RPATH list is empty.
# Give every Mesa dylib a fallback so @rpath dependencies resolve from the
# installed location in the iOS root (/usr/bin).
for f in "$OUT_DIR"/*.dylib; do
   install_name_tool -add_rpath /usr/bin "$f"
   codesign -f -s - "$f"
done

# Phase 4: HakiOS's EAGL bridge (MIT, see tools/linux-mesa-ios/eagl/NOTICE.md)
# patched into EAGLContext, with our surfaceless EGL/GLES3 backend.  iOS 16.7
# CoreAnimation falls back to its GLES renderer when Metal gives it no context.
EAGL="$HERE/eagl"
EAGL_OBJ="$WORK_DIR/eagl-obj"
rm -rf "$EAGL_OBJ"
mkdir -p "$EAGL_OBJ"
nm -gU "$OUT_DIR/libGLESv2.dylib" | awk '$3 ~ /^_gl/ { print substr($3, 2) }' \
   > "$EAGL_OBJ/exported-gl.txt"
# Mesa's ES3 library has no ES1 glAlphaFunc; HakiOS's slot table marks it as
# used by CoreAnimation. Supply a no-op in gl_s21.c rather than an "unmapped
# slot" log on the first frame.
echo glAlphaFunc >> "$EAGL_OBJ/exported-gl.txt"
GL_XML="$MESA/src/mesa/glapi/glapi/registry/gl.xml"
[[ -f "$GL_XML" ]] || GL_XML="$MESA/src/mapi/glapi/registry/gl.xml"
[[ -f "$GL_XML" ]] || { echo "ERROR: gl.xml not found in Mesa tree" >&2; exit 1; }
python3 "$EAGL/mkeagl.py" "$EAGL/src/eagl_slots.txt" \
   "$GL_XML" "$EAGL_OBJ/exported-gl.txt" \
   "$EAGL/src/eagl.c" > "$EAGL_OBJ/eagl_gen.h"
# The library does nothing unless install() runs when it is loaded; EAGL V38 lost that by putting a
# function between the attribute and install() (-w hides clang's warning), so check it here.
grep -Eq '^static void __attribute__\(\(constructor\)\) install\(void\)$' "$EAGL/src/eagl.c" &&
   [[ "$(grep -c '__attribute__((constructor))' "$EAGL/src/eagl.c")" == 1 ]] ||
   { echo "ERROR: eagl.c: install() must be the one load-time constructor" >&2; exit 1; }
CF_EAGL="-O2 -g -w -I$EAGL_OBJ -I$EAGL/src -I$EAGL/include -I$HERE/include -I$HERE/shim -I$MESA/include"
xcrun clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$IOS_MIN" \
   $CF_EAGL -c "$EAGL/src/eagl.c" -o "$EAGL_OBJ/eagl.o"
xcrun clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$IOS_MIN" \
   $CF_EAGL -c "$EAGL/src/gl_s21.c" -o "$EAGL_OBJ/gl_s21.o"
# EAGL V46: CoreAnimation's function_uniform()/function_supported() watched (from the Galaxy S7 port, MIT;
# eagl/NOTICE.md), so that the draws with no program know their function and its numbers.
xcrun clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$IOS_MIN" \
   $CF_EAGL -c "$EAGL/src/ca_hooks.c" -o "$EAGL_OBJ/ca_hooks.o"
xcrun clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$IOS_MIN" \
   -dynamiclib -o "$OUT_DIR/libs21eagl.dylib" "$EAGL_OBJ/eagl.o" "$EAGL_OBJ/gl_s21.o" "$EAGL_OBJ/ca_hooks.o" \
   -install_name @rpath/libs21eagl.dylib \
   -L"$OUT_DIR" -lGLESv2 -lEGL -ls21drm \
   -framework CoreFoundation -framework IOKit -framework IOSurface -lobjc \
   -Wl,-rpath,/usr/bin -Wl,-undefined,error
codesign -f -s - "$OUT_DIR/libs21eagl.dylib"

# libs21ci (kernel 0197 inserts it into apps and app extensions): CoreImage's OpenGL ES fallback answers nil
# instead of calling glDisable through a zeroed table (logs 45 and 47, SpringBoard at pc 0 with Bold Text on).
# The same source is first built and tried on this Mac against a stand-in CIContext.
CIG="$HERE/ciguard"
CIG_HOST="$WORK_DIR/ciguard-host"
mkdir -p "$CIG_HOST"
xcrun -sdk macosx clang -O2 -Wall -Werror -dynamiclib -DS21CI_HOST "$CIG/ci_guard.c" -lobjc \
   -o "$CIG_HOST/libs21ci.dylib"
xcrun -sdk macosx clang -O2 -Wall -Werror -dynamiclib "$CIG/fake_ci.m" -lobjc -o "$CIG_HOST/libfakeci.dylib"
xcrun -sdk macosx clang -O2 -Wall -Werror "$CIG/host_test.c" -lobjc -o "$CIG_HOST/host_test"
"$CIG_HOST/host_test" "$CIG_HOST/libs21ci.dylib" "$CIG_HOST/libfakeci.dylib"
xcrun clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$IOS_MIN" \
   -O2 -Wall -Werror -fblocks -dynamiclib "$CIG/ci_guard.c" -install_name /usr/bin/libs21ci.dylib \
   -framework IOKit -framework CoreFoundation -lobjc -Wl,-undefined,error -o "$OUT_DIR/libs21ci.dylib"
codesign -f -s - "$OUT_DIR/libs21ci.dylib"

# One-process GLES smoke test. It prints and writes the clear colour.
xcrun clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$IOS_MIN" \
   -O2 -I"$MESA/include" -I"$HERE/test" -I"$HERE/shim" \
   -L"$OUT_DIR" -lEGL -lGLESv2 -ls21drm -Wl,-rpath,@executable_path \
   "$HERE/test/s21_gpu_test.c" -o "$OUT_DIR/s21-gpu-test"
codesign -f -s - "$OUT_DIR/s21-gpu-test"

if [[ "${S21_AIR:-0}" == 1 ]]; then
   echo "::group::S21_AIR: what this Mesa calls things (for the port of the frontend)"
   grep -n "exact\|fp_math\|fp_fast" "$MESA/src/compiler/nir/nir_builder.h" | head -20 || true
   grep -n "fp_math_ctrl\|nir_fp_" "$MESA/src/compiler/nir/nir.h" | head -20 || true
   grep -n "stage_name\|_mesa_shader_stage_to\|mesa_shader_stage_name" "$MESA/src/compiler/shader_enums.h" | head || true
   ls "$MESA/src/gallium/winsys/sw" || true
   grep -n "parent_instr\|^nir_def_instr\|nir_def_instr(" "$MESA/src/compiler/nir/nir.h" | head -6 || true
   grep -n "nir_metadata_preserve\|^nir_progress\|nir_progress(" "$MESA/src/compiler/nir/nir.h" | head -6 || true
   grep -n "compute_caps\|nir_options\|get_compiler_options\|create_surface\|surface_destroy" "$MESA/src/gallium/include/pipe/p_screen.h" "$MESA/src/gallium/include/pipe/p_context.h" | head -12 || true
   grep -n "max_threads_per_block\|subgroup_sizes" "$MESA/src/gallium/include/pipe/p_defines.h" | head || true
   grep -n -B2 -A12 "^pipe_surface_reference\|pipe_surface_reference(" "$MESA/src/gallium/auxiliary/util/u_inlines.h" | head -30 || true
   grep -n -A4 "^driParseConfigFiles\|driParseConfigFiles(" "$MESA/src/util/xmlconfig.h" | head -12 || true
   grep -n -A16 "^struct pipe_framebuffer_state" "$MESA/src/gallium/include/pipe/p_state.h" || true
   grep -n -A24 "^struct pipe_surface$" "$MESA/src/gallium/include/pipe/p_state.h" || true
   grep -n -B2 -A10 "(\*clear)(" "$MESA/src/gallium/include/pipe/p_context.h" || true
   grep -n -B2 -A14 "driConfigFileParseParams" "$MESA/src/util/xmlconfig.h" | head -40 || true
   grep -rn "driParseConfigFiles(" "$MESA/src/gallium" | head -5 || true
   echo "::endgroup::"
   set +e
   ninja -C "$BUILD" -k 0 src/gallium/drivers/panfrost/libredwoodair.dylib > "$WORK_DIR/air-ninja.log" 2>&1
   air_rc=$?
   set -e
   echo "::group::libredwoodair (S21_AIR=1): ninja exit $air_rc, errors"
   grep -E "error:|FAILED:|undefined symbol" "$WORK_DIR/air-ninja.log" | head -200 || true
   grep -A80 "Undefined symbols" "$WORK_DIR/air-ninja.log" | grep -E "^  \"|Undefined" | head -120 || true
   echo "::endgroup::"
   grep -c "error:" "$WORK_DIR/air-ninja.log" | sed 's/^/libredwoodair errors: /' || true
   cp "$WORK_DIR/air-ninja.log" "$OUT_DIR/air-ninja.log.txt"
   if [[ $air_rc == 0 ]]; then
      cp "$BUILD/src/gallium/drivers/panfrost/libredwoodair.dylib" "$OUT_DIR/"
      install_name_fix "$OUT_DIR/libredwoodair.dylib"
      install_name_tool -add_rpath /usr/bin "$OUT_DIR/libredwoodair.dylib"
      codesign -f -s - "$OUT_DIR/libredwoodair.dylib"
      nm -gU "$OUT_DIR/libredwoodair.dylib" | grep -c " _rwa_" | sed 's/^/libredwoodair rwa_* functions: /'
   fi
   # RedwoodMetal.bundle: Jesvi-iOS's Metal driver (metal/redwood, MIT), which hands Metal's
   # shaders to libredwoodair. The iOS SDK has no IOKit headers: the macOS SDK's, for the types.
   RWM="$ROOT/metal/redwood"
   RWM_INC="$WORK_DIR/rwm-inc"
   mkdir -p "$RWM_INC"
   ln -sfn "$(xcrun --sdk macosx --show-sdk-path)/System/Library/Frameworks/IOKit.framework/Headers" "$RWM_INC/IOKit"
   mkdir -p "$OUT_DIR/RedwoodMetal.bundle"
   set +e
   xcrun clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$IOS_MIN" -O1 -fno-objc-arc -DS21 \
      -I"$RWM" -I"$RWM_INC" -bundle -framework Foundation -framework IOKit -framework Metal -lobjc \
      -Wl,-undefined,dynamic_lookup \
      -o "$WORK_DIR/RedwoodMetal" "$RWM/redwoodmetal.m" "$RWM/redwooddrawable.m" \
      > "$WORK_DIR/rwm.log" 2>&1
   rwm_rc=$?
   set -e
   echo "::group::RedwoodMetal.bundle: clang exit $rwm_rc"
   grep -E "error:|warning: .*undeclared|fatal" "$WORK_DIR/rwm.log" | head -120 || true
   grep -c "error:" "$WORK_DIR/rwm.log" | sed 's/^/RedwoodMetal errors: /' || true
   if [[ $rwm_rc == 0 ]]; then
      # signed on its own, outside the bundle: no _CodeSignature/ directory to carry (the drop
      # writes one level of bundle directory and nothing deeper)
      codesign -f -s - "$WORK_DIR/RedwoodMetal"
      cp "$WORK_DIR/RedwoodMetal" "$OUT_DIR/RedwoodMetal.bundle/RedwoodMetal"
      cp "$RWM/Info.plist" "$OUT_DIR/RedwoodMetal.bundle/Info.plist"
      echo "dynamic lookups left for load time:"
      nm -u "$OUT_DIR/RedwoodMetal.bundle/RedwoodMetal" | grep -E "OBJC_CLASS|OBJC_METACLASS|_rw|_s21" | head -40 || true
   else
      rm -rf "$OUT_DIR/RedwoodMetal.bundle"
   fi
   echo "::endgroup::"
   cp "$WORK_DIR/rwm.log" "$OUT_DIR/rwm.log.txt"
   # libs21metalon: the per-process switch (metal/s21metalon.c), inserted by the kernel (s21metal=1)
   xcrun clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$IOS_MIN" -O2 -Wall -Werror -dynamiclib \
      "$ROOT/metal/s21metalon.c" -install_name /usr/bin/libs21metalon.dylib \
      -framework CoreFoundation -framework IOKit -lobjc -Wl,-undefined,error -o "$OUT_DIR/libs21metalon.dylib" &&
      codesign -f -s - "$OUT_DIR/libs21metalon.dylib" ||
      echo "libs21metalon: build failed"
fi

echo "iOS Mesa artifacts in $OUT_DIR:"
ls -lh "$OUT_DIR"
