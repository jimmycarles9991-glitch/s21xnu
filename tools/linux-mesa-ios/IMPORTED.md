# Origin of this directory

Copied unchanged from `jimmycarles9991-glitch/s21xnu`, branch `testing-mesa-port`,
commit `f4de1cf` (the S21+ Mesa 26.2.4 Panfrost iOS port, which this fork follows).
Licences as stated there: `eagl/NOTICE.md` and `eagl/LICENSE.hakios` (MIT, HakiOS
authors); the rest is that repository's own work.

Used here (p3s, Galaxy S21 Ultra) by `.github/workflows/mesa-ios.yml` to build the
same userland artifacts (`libs21drm`, Mesa EGL/GLESv2/gallium, `libs21eagl`,
`s21-gpu-test`) for the p3s. Nothing here runs on the build machine of this
session; the build runs on GitHub's macOS runner. The Mesa tarball is pinned by
SHA-256 in `build-ios-mesa.sh`.

Local changes since the import:

- 2026-12-02, `eagl/src/eagl.c` V34 (p3s): empty-texture check before CoreAnimation's
  textured draws (the black box over the status-bar clock), per-thread record of
  texture bindings, a short history per texture name, boot-args `glempty=0` and
  `glrebind=0`. See `NOTES.md` ("V34").
- 2026-12-02, `eagl/src/eagl.c` V35 (p3s): the texture-name history keeps 10 events,
  counts repeats, and adds glGenTextures ('G') and colour attachments ('R'); one V35 line
  per new (texture, program) pair.
- 2026-12-03, `eagl/src/eagl.c` V36 (p3s): a small texture (at most 512 x 512) that
  CoreAnimation deletes is kept alive under its name until nothing has bound it for 300
  frames (32 at most), so that a deleted name is not handed out again at once; boot-arg
  `glkeep=0` deletes at once.
- 2026-12-03, `eagl/src/eagl.c` V37 (p3s): which program last drew with which texture
  ('P' events, "last drew with" lines); the kept deleted textures get up to 3600 frames,
  128 entries and 32 MB.
- 2026-12-03, `eagl/src/eagl.c` V38 (p3s): the eight-argument
  `-texImageIOSurface:target:internalFormat:width:height:format:type:plane:` is replaced too
  (as the nine-argument one with invert NO), and EAGLContext's methods are listed at start.
- 2026-12-03, `eagl/src/eagl.c` V39 (p3s): `__attribute__((constructor))` is back on
  `install()` (V38 had moved it onto its new function, so nothing was installed), on the same
  line; `build-ios-mesa.sh` stops the build if `install()` is not the one constructor.
- 2026-12-03, `eagl/src/eagl.c` V40 (p3s): a `glDrawElements` with an offset for indices and no
  element buffer bound is left out (log 37: backboardd died in Mesa's copy from address 0);
  `-texImageIOSurface:` / `-attachImage:` refusals (a context EAGL did not make, no surface) are
  written down; install()'s report and EAGLContext's method list are written at frame 600 as
  `gl-at:` lines; V37 episode lines capped at 3.
- 2026-12-03, `eagl/src/eagl.c` V41 (p3s): after the first bind of a name glGenTextures just
  gave, the next 24 calls of that thread are kept (every slot, the passed-through ones too, with
  a mark for a call that left an error); a texture drawn empty gets a `gl-at: V41` line with
  them, in place of V37's "last drew with" line. The method list is now a normal log line.
- 2026-12-03, `eagl/src/eagl.c` V42 (p3s): a deleted texture that is an IOSurface's own memory
  (shared) is kept under its name too, whatever its size (V36 kept only small ones), for 120
  frames and at most 8 at a time; boot-arg `glkeepbig=0` turns it off.
- 2026-12-03, `eagl/src/eagl.c` V43 (p3s): options also from `/usr/bin/s21-gl.args` (put there by
  the GPU drop, `gpu_drop_write.py --gl-args`), written back at frame 600 (`gl-at: V43 gl.args`);
  each "after N frames" summary adds a `V43 kept:` line (quarantine and empty-texture counts).
- 2026-12-03, `eagl/src/eagl.c` V44 (p3s): `gltrace_place` leaves out draws whose scissor box
  keeps them away from the rectangle.
- 2026-12-03, `eagl/src/eagl.c` V45 (p3s): a draw with no program listed by `gltrace_place` gets
  one more `gl-at` line: CoreAnimation's function, its numbers and the pixel before the draw.
- 2026-12-03, `eagl/src/ca_hooks.c` (new, EAGL V46, p3s): imported from `egemengunel/ios-a5xelte`
  commit `76abd2e` (`gpu/hakios-gl/src/ca_hooks.c`, MIT, from HakiOS's `inject.c`), with the
  user's approval; built into `libs21eagl` by `build-ios-mesa.sh`. Only change: its lines go
  through `eagl.c`'s `say()` and are kept for the summaries ("V46 CoreAnimation hooks:").
  `eagl.c`: `hakios_gl_log()`, and that line in each summary. See `eagl/NOTICE.md`.
- 2026-12-03, `eagl/src/ca_hooks.c` V47 (p3s): `glsb3=1` (CoreAnimation's function 40, "sb3", given
  a shader) is looked for also in the first line of `/usr/bin/s21-gl.args`, not only in kern.bootargs.
