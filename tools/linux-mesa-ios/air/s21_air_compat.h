/*
 * S21_AIR: what Mesa 26.2.4 renamed or removed since the Mesa 25.0.7 this frontend was
 * written against (Jesvi-iOS / HakiOS, MIT; see NOTICE.md). Ours, MIT.
 */
#ifndef S21_AIR_COMPAT_H
#define S21_AIR_COMPAT_H

#include "compiler/shader_enums.h"

/* gl_shader_stage became mesa_shader_stage. */
#define gl_shader_stage mesa_shader_stage

/* gl_shader_stage_name() is gone under that name; the frontend only prints it. */
static inline const char *
air_s21_stage_name(int stage)
{
   switch (stage) {
   case MESA_SHADER_VERTEX: return "vertex";
   case MESA_SHADER_FRAGMENT: return "fragment";
   case MESA_SHADER_COMPUTE: return "compute";
   case MESA_SHADER_KERNEL: return "kernel";
   default: return "other";
   }
}
#define gl_shader_stage_name(s) air_s21_stage_name((int)(s))

/*
 * nir_builder::exact is gone. The frontend sets it so that float arithmetic Metal did not
 * mark fast-math is not reassociated. Until the 26.2 replacement is wired here, both are
 * no-ops: the shaders are still correct, NIR may only reassociate more than Metal allows.
 */
#define AIR_EXACT_GET(b) ((void)(b), false)
#define AIR_EXACT_SET(b, v) ((void)(b), (void)(v))

#endif
