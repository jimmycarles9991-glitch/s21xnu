#!/usr/bin/env python3
"""Apply the fresh S21/iOS glue patches to a pristine Mesa 26.2.4 tree.

This is new code for the Linux-Mesa-based port. It does not consume patches
from the deleted Mesa branch. All edits are guarded by S21_IOS, which the
cross-build script defines.

Patches:
  * enable the DRI2 target on Darwin for the Panfrost-only build
  * use s21_drm_open() for the fake DRM fd
  * report "panfrost" for that fd so the pipe loader picks the right driver
  * make surfaceless EGL probe directly instead of scanning /sys/class/drm
  * create the Panfrost screen directly (Darwin has no libdrm pipe loader)
  * route BO mmap/munmap through the cached SweetMali mappings in the shim
  * survive a failed staging-resource allocation instead of dereferencing NULL
  * limit the eager Aegir tiler heap to 32 MiB
"""
import argparse
import pathlib
import sys

MARK = "S21_IOS"


def edit(path, replacements):
    text = path.read_text()
    if MARK in text:
        print(f"  {path.relative_to(MESA)}: already patched")
        return
    for old, new in replacements:
        n = text.count(old)
        if n != 1:
            print(f"ERROR: anchor count {n} in {path}: {old[:80]!r}", file=sys.stderr)
            raise SystemExit(1)
        text = text.replace(old, new)
    path.write_text(text)
    print(f"  patched {path.relative_to(MESA)}")


def main() -> int:
    global MESA
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("mesa_dir", type=pathlib.Path)
    args = ap.parse_args()
    MESA = args.mesa_dir.resolve()

    required = [
        "meson.build",
        "src/gallium/frontends/dri/dri2.c",
        "src/panfrost/lib/kmod/pan_kmod.h",
        "src/panfrost/lib/kmod/pan_kmod.c",
        "src/gallium/drivers/panfrost/pan_bo.c",
        "src/gallium/drivers/panfrost/pan_screen.c",
        "src/gallium/drivers/panfrost/pan_fence.c",
        "src/gallium/drivers/panfrost/pan_context.c",
        "src/gallium/drivers/panfrost/pan_resource.c",
        "src/loader/loader.c",
        "src/egl/drivers/dri2/platform_surfaceless.c",
    ]
    for rel in required:
        if not (MESA / rel).is_file():
            print(f"ERROR: {MESA / rel} not found", file=sys.stderr)
            return 1

    print("Patching Mesa 26.2.4 for S21/iOS:")

    edit(MESA / "meson.build", [
        ('''if with_gallium and (system_has_kms_drm or (with_gallium_zink and (freedreno_kmds.contains('kgsl') or host_machine.system() == 'darwin')))
''',
         '''if with_gallium and (system_has_kms_drm or (with_gallium_zink and (freedreno_kmds.contains('kgsl') or host_machine.system() == 'darwin')) or
                     (host_machine.system() == 'darwin' and with_gallium_panfrost)) # S21_IOS
'''),
    ])

    edit(MESA / "src/gallium/frontends/dri/dri2.c", [
        ('#include "pipe-loader/pipe_loader.h"\n',
         '''#include "pipe-loader/pipe_loader.h"
#ifdef S21_IOS
#include "util/xmlconfig.h"
#include "util/driconf.h"
#include "pipe-loader/pipe_loader_priv.h"
#include "gallium/winsys/panfrost/drm/panfrost_drm_public.h"
#include <string.h>

static void
s21_pipe_loader_release(struct pipe_loader_device **dev)
{
   free((*dev)->driver_name);
   pipe_loader_base_release(dev);
}
#endif
'''),
        ('''dri2_init_screen(struct dri_screen *screen, bool driver_name_is_inferred)
{
   struct pipe_screen *pscreen = NULL;

   screen->can_share_buffer = true;

#ifdef HAVE_LIBDRM
''',
         '''dri2_init_screen(struct dri_screen *screen, bool driver_name_is_inferred)
{
   struct pipe_screen *pscreen = NULL;

   screen->can_share_buffer = true;

#ifdef S21_IOS
   /* No libdrm pipe loader on iOS. The DRI core still expects a
    * pipe_loader_device for option caches and release, so provide a minimal
    * one and create the only compiled driver directly.  The option info must
    * include both the common Gallium options (queried by
    * u_driconf_fill_st_options) and the Panfrost driver options, matching
    * what pipe_loader_load_options() does in the normal path.
    */
   static const driOptionDescription s21_gallium_options_desc[] = {
#include "pipe-loader/driinfo_gallium.h"
   };
   static const driOptionDescription s21_pan_options_desc[] = {
#include "panfrost/driinfo_panfrost.h"
   };
   driOptionDescription s21_options_desc[
      sizeof(s21_gallium_options_desc) / sizeof(s21_gallium_options_desc[0]) +
      sizeof(s21_pan_options_desc) / sizeof(s21_pan_options_desc[0])];
   memcpy(s21_options_desc, s21_gallium_options_desc,
          sizeof(s21_gallium_options_desc));
   memcpy(&s21_options_desc[sizeof(s21_gallium_options_desc) /
                            sizeof(s21_gallium_options_desc[0])],
          s21_pan_options_desc, sizeof(s21_pan_options_desc));
   static const struct pipe_loader_ops s21_pipe_loader_ops = {
      .release = s21_pipe_loader_release,
   };
   struct pipe_loader_device *dev = CALLOC_STRUCT(pipe_loader_device);
   if (!dev)
      return NULL;
   dev->type = PIPE_LOADER_DEVICE_PLATFORM;
   dev->driver_name = strdup("panfrost");
   if (!dev->driver_name) {
      FREE(dev);
      return NULL;
   }
   dev->ops = &s21_pipe_loader_ops;
   driParseOptionInfo(&dev->option_info, s21_options_desc,
                      sizeof(s21_options_desc) / sizeof(s21_options_desc[0]));
   driParseConfigFiles(&dev->option_cache, &dev->option_info,
                       &(driConfigFileParseParams) { .driverName = "panfrost" });
   screen->dev = dev;
   struct pipe_screen_config s21_config = {
      .driver_name_is_inferred = driver_name_is_inferred,
      .options = &dev->option_cache,
      .options_info = &dev->option_info,
   };
   pscreen = panfrost_drm_screen_create(screen->fd, &s21_config);
   if (!pscreen) {
      pipe_loader_release(&screen->dev, 1);
      return NULL;
   }
#else
#ifdef HAVE_LIBDRM
'''),
        ('''   if (pipe_loader_drm_probe_fd(&screen->dev, screen->fd, false))
      pscreen = pipe_loader_create_screen(screen->dev, driver_name_is_inferred);
#endif

   return pscreen;
}
''',
         '''   if (pipe_loader_drm_probe_fd(&screen->dev, screen->fd, false))
      pscreen = pipe_loader_create_screen(screen->dev, driver_name_is_inferred);
#endif
#endif

   return pscreen;
}
'''),
    ])

    edit(MESA / "src/panfrost/lib/kmod/pan_kmod.h", [
        ('#include <xf86drm.h>\n',
         '#include <xf86drm.h>\n#ifdef S21_IOS\n#include "s21_drm.h"\n#endif\n'),
        ('''   host_addr =
      os_mmap(host_addr, bo->size, prot, flags, bo->dev->fd, mmap_offset);
''',
         '''#ifdef S21_IOS
   host_addr = s21_drm_bo_map(bo->dev->fd, bo->size, prot, flags,
                              (uint64_t)mmap_offset);
#else
   host_addr =
      os_mmap(host_addr, bo->size, prot, flags, bo->dev->fd, mmap_offset);
#endif
'''),
    ])

    edit(MESA / "src/gallium/drivers/panfrost/pan_device.c", [
        ('#include <xf86drm.h>\n',
         '''#include <xf86drm.h>
#ifdef S21_IOS
#include <stdlib.h>
#include <string.h>
#include "s21_iokit.h"
#endif
'''),
        ('''   if (dev->arch < 10) {
      dev->tiler_heap = panfrost_bo_create(
         dev, 128 * 1024 * 1024, PAN_BO_INVISIBLE | PAN_BO_GROWABLE, "Tiler heap");
''',
         '''   if (dev->arch < 10) {
      size_t tiler_heap_bytes = 128 * 1024 * 1024;
#ifdef S21_IOS
      /* The S21 shim maps the heap eagerly. Keep a smaller complete BO for
       * Aegir so concurrent wallpaper startup needs fewer MMU tables. */
      const char *process = getprogname();
      if (process != NULL && strcmp(process, "AegirPoster") == 0) {
         tiler_heap_bytes = 32 * 1024 * 1024;
         s21_iokit_log("S21HEAP75 Aegir tiler heap 32 MiB");
      }
#endif
      dev->tiler_heap = panfrost_bo_create(
         dev, tiler_heap_bytes, PAN_BO_INVISIBLE | PAN_BO_GROWABLE, "Tiler heap");
'''),
    ])

    edit(MESA / "src/gallium/drivers/panfrost/pan_bo.c", [
        ('#include <xf86drm.h>\n',
         '#include <xf86drm.h>\n#ifdef S21_IOS\n#include "s21_drm.h"\n#endif\n'),
        ('   if (os_munmap((void *)(uintptr_t)bo->ptr.cpu, panfrost_bo_size(bo))) {\n',
         '''#ifdef S21_IOS
   if (s21_drm_bo_unmap((void *)(uintptr_t)bo->ptr.cpu,
                        panfrost_bo_size(bo))) {
#else
   if (os_munmap((void *)(uintptr_t)bo->ptr.cpu, panfrost_bo_size(bo))) {
#endif
'''),
    ])

    edit(MESA / "src/panfrost/lib/kmod/pan_kmod.c", [
        ('#include <xf86drm.h>\n',
         '#include <xf86drm.h>\n#ifdef S21_IOS\n#include "s21_drm.h"\n#endif\n'),
        ('''   } else {
      size_t size = lseek(fd, 0, SEEK_END);
      if (size == 0 || size == (size_t)-1) {
         mesa_loge("invalid dmabuf size");
         goto err_close_handle;
      }
''',
         '''   } else {
#ifdef S21_IOS
      /* V22: IOSurface dma-bufs are synthetic fds, not real descriptors;
       * lseek() on them cannot report a size. The shim owns the wrapped BO. */
      int64_t size64 = s21_drm_prime_fd_size(fd);
      if (size64 <= 0) {
         mesa_loge("invalid dmabuf size");
         goto err_close_handle;
      }
      size_t size = (size_t)size64;
#else
      size_t size = lseek(fd, 0, SEEK_END);
      if (size == 0 || size == (size_t)-1) {
         mesa_loge("invalid dmabuf size");
         goto err_close_handle;
      }
#endif
'''),
    ])

    edit(MESA / "src/gallium/drivers/panfrost/pan_screen.c", [
        ('#include "drm-uapi/panfrost_drm.h"\n',
         '#include "drm-uapi/panfrost_drm.h"\n#ifdef S21_IOS\n#include "drm-uapi/drm.h"\n#endif\n'),
        ('   caps->vendor_id = ARM_VENDOR_ID;\n',
         '''   caps->vendor_id = ARM_VENDOR_ID;
#ifdef S21_IOS
   /* V22: EGL's dma-buf image import is gated on this pipe-screen cap. The
    * shim accepts PRIME handles for IOSurface memory, so advertise import. */
   caps->dmabuf = DRM_PRIME_CAP_IMPORT;
#endif
'''),
    ])

    edit(MESA / "src/gallium/drivers/panfrost/pan_fence.c", [
        ('''int
panfrost_fence_get_fd(struct pipe_screen *screen, struct pipe_fence_handle *f)
{
   struct panfrost_device *dev = pan_device(screen);
   int fd = -1;

   drmSyncobjExportSyncFile(panfrost_device_fd(dev), f->syncobj, &fd);
   return fd;
}
''',
         '''int
panfrost_fence_get_fd(struct pipe_screen *screen, struct pipe_fence_handle *f)
{
#ifdef S21_IOS
   /* No sync-file export on the fake DRM fd; the shim signals syncobj directly. */
   (void)screen;
   (void)f;
   return -1;
#else
   struct panfrost_device *dev = pan_device(screen);
   int fd = -1;

   drmSyncobjExportSyncFile(panfrost_device_fd(dev), f->syncobj, &fd);
   return fd;
#endif
}
'''),
        ('''struct pipe_fence_handle *
panfrost_fence_create(struct panfrost_context *ctx)
{
   struct panfrost_device *dev = pan_device(ctx->base.screen);
   int fd = -1, ret;

   /* Snapshot the last rendering out fence. We'd rather have another
    * syncobj instead of a sync file, but this is all we get.
    * (HandleToFD/FDToHandle just gives you another syncobj ID for the
    * same syncobj).
    */
   ret = drmSyncobjExportSyncFile(panfrost_device_fd(dev), ctx->syncobj, &fd);
   if (ret || fd == -1) {
      mesa_loge("export failed\\n");
      return NULL;
   }

   struct pipe_fence_handle *f =
      panfrost_fence_from_fd(ctx, fd, PIPE_FD_TYPE_NATIVE_SYNC);

   close(fd);

   return f;
}
''',
         '''struct pipe_fence_handle *
panfrost_fence_create(struct panfrost_context *ctx)
{
#ifdef S21_IOS
   /* V22: the shim's SUBMIT is synchronous and signals ctx->syncobj. Transfer
    * that syncobj into a fresh fence instead of exporting a fake sync file;
    * V18's exported-standby-fd path removed one error but caused BO churn. */
   struct panfrost_device *dev = pan_device(ctx->base.screen);
   struct pipe_fence_handle *f = calloc(1, sizeof(*f));
   if (!f)
      return NULL;

   int ret = drmSyncobjCreate(panfrost_device_fd(dev), 0, &f->syncobj);
   if (ret) {
      mesa_loge("fence syncobj create failed\\n");
      free(f);
      return NULL;
   }
   ret = drmSyncobjTransfer(panfrost_device_fd(dev), f->syncobj, 0,
                            ctx->syncobj, 0, 0);
   if (ret) {
      mesa_loge("fence syncobj transfer failed\\n");
      drmSyncobjDestroy(panfrost_device_fd(dev), f->syncobj);
      free(f);
      return NULL;
   }

   pipe_reference_init(&f->reference, 1);
   return f;
#else
   struct panfrost_device *dev = pan_device(ctx->base.screen);
   int fd = -1, ret;

   /* Snapshot the last rendering out fence. We'd rather have another
    * syncobj instead of a sync file, but this is all we get.
    * (HandleToFD/FDToHandle just gives you another syncobj ID for the
    * same syncobj).
    */
   ret = drmSyncobjExportSyncFile(panfrost_device_fd(dev), ctx->syncobj, &fd);
   if (ret || fd == -1) {
      mesa_loge("export failed\\n");
      return NULL;
   }

   struct pipe_fence_handle *f =
      panfrost_fence_from_fd(ctx, fd, PIPE_FD_TYPE_NATIVE_SYNC);

   close(fd);

   return f;
#endif
}
'''),
    ])

    edit(MESA / "src/gallium/drivers/panfrost/pan_context.c", [
        ('''static void
panfrost_fence_server_sync(struct pipe_context *pctx,
                           struct pipe_fence_handle *f,
                           uint64_t value)
{
   struct panfrost_device *dev = pan_device(pctx->screen);
   struct panfrost_context *ctx = pan_context(pctx);
   ASSERTED int ret;
   int fd = -1;
   assert(!value);

   ret = drmSyncobjExportSyncFile(panfrost_device_fd(dev), f->syncobj, &fd);
   assert(!ret);

   sync_accumulate("panfrost", &ctx->in_sync_fd, fd);
   close(fd);
}
''',
         '''static void
panfrost_fence_server_sync(struct pipe_context *pctx,
                           struct pipe_fence_handle *f,
                           uint64_t value)
{
#ifdef S21_IOS
   /* Every SUBMIT is synchronous in the shim, so there is no pending server
    * fence to accumulate and no sync file to export. */
   (void)pctx;
   (void)f;
   assert(!value);
#else
   struct panfrost_device *dev = pan_device(pctx->screen);
   struct panfrost_context *ctx = pan_context(pctx);
   ASSERTED int ret;
   int fd = -1;
   assert(!value);

   ret = drmSyncobjExportSyncFile(panfrost_device_fd(dev), f->syncobj, &fd);
   assert(!ret);

   sync_accumulate("panfrost", &ctx->in_sync_fd, fd);
   close(fd);
#endif
}
'''),
    ])

    edit(MESA / "src/gallium/drivers/panfrost/pan_resource.c", [
        ('''      struct panfrost_resource *staging =
         pan_alloc_staging(ctx, rsrc, level, box);
      assert(staging);
''',
          '''      struct panfrost_resource *staging =
         pan_alloc_staging(ctx, rsrc, level, box);
#ifdef S21_IOS
      /* V21: pan_alloc_staging() calls screen->resource_create(), which can
       * legitimately fail when the SweetMali BO table is full. Upstream only
       * asserts here, so a release build dereferenced NULL in backboardd and
       * caused the SpringBoard respring spiral. Return a failed transfer
       * instead; glReadPixels() then reports the error without crashing. */
      if (staging == NULL)
         return NULL;
#else
      assert(staging);
#endif
'''),
    ])

    edit(MESA / "src/loader/loader.c", [
        ('#include "git_sha1.h"\n',
         '#include "git_sha1.h"\n#ifdef S21_IOS\n#include "s21_drm.h"\n#endif\n'),
        ('''int
loader_open_device(const char *device_name)
{
   int fd;
''',
         '''int
loader_open_device(const char *device_name)
{
#ifdef S21_IOS
   (void)device_name;
   return s21_drm_open();
#else
   int fd;
'''),
        ('''   if (fd == -1 && errno == EACCES) {
      log_(_LOADER_WARNING, "failed to open %s: %s\\n",
           device_name, strerror(errno));
   }
   return fd;
}
''',
         '''   if (fd == -1 && errno == EACCES) {
      log_(_LOADER_WARNING, "failed to open %s: %s\\n",
           device_name, strerror(errno));
   }
   return fd;
#endif
}
'''),
        ('''loader_get_driver_for_fd(int fd)
{
   char *driver;
''',
         '''loader_get_driver_for_fd(int fd)
{
#ifdef S21_IOS
   if (fd == S21_DRM_FD)
      return strdup("panfrost");
#endif
   char *driver;
'''),
    ])

    edit(MESA / "src/egl/drivers/dri2/platform_surfaceless.c", [
        ('#include "dri_screen.h"\n',
         '#include "dri_screen.h"\n#ifdef S21_IOS\n#include "s21_drm.h"\n#endif\n'),
        ('''   _EGLDevice *dev_list = _eglGlobal.DeviceList;
   drmDevicePtr device;

   while (dev_list) {
''',
         '''   _EGLDevice *dev_list = _eglGlobal.DeviceList;
   drmDevicePtr device;

#ifdef S21_IOS
   /* No /dev/dri or sysfs on iOS: one fixed SweetMali render node. */
   (void)node_type;
   (void)dev_list;
   (void)device;
   if (swrast || zink)
      return false;
   dri2_dpy->fd_render_gpu = s21_drm_open();
   if (dri2_dpy->fd_render_gpu < 0)
      return false;
   dri2_dpy->fd_display_gpu = dri2_dpy->fd_render_gpu;
   dri2_dpy->driver_name = strdup("panfrost");
   dri2_dpy->loader_extensions = image_loader_extensions;
   if (!dri2_create_screen(disp)) {
      _eglLog(_EGL_WARNING, "S21: failed to create panfrost screen");
      return false;
   }
   return true;
#endif

   while (dev_list) {
'''),
    ])

    print("done")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
