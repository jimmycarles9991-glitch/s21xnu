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
