# RedwoodMetal (Metal driver for Mesa) — third-party code

`redwoodmetal.m`, `redwooddrawable.m`, `redwood_drawable.h`, `m2m.h`,
`metal_argument_indices.h` and `Info.plist` (their `metal_plugin.plist`) come from
Jesvi-iOS (HakiOS, "Darwin on redwood"), `userland/src/` at commit `1b184e5`. License: MIT,
Copyright (c) 2025-2026 the HakiOS authors; full text in
`../../tools/linux-mesa-ios/air/LICENSE.jesvi-ios`.

The driver hands Metal's shaders to `libredwoodair` (`tools/linux-mesa-ios/air`, same
origin), which runs them on our Mesa 26.2.4 Panfrost through libs21drm.

S21 changes, each marked `S21`: `m2m.h` logs through `s21_iokit_log` (our kernel has no
`/dev/m2m`).

Status: build only; not on the phone yet.
