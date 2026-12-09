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
 * nir_builder::exact became nir_builder::fp_math_ctrl (nir_fp_math_control bits); "exact" is
 * nir_fp_exact (no contraction, no reassociation, no transform).
 */
#define AIR_EXACT_GET(b) (((b)->fp_math_ctrl & nir_fp_exact) == nir_fp_exact)
#define AIR_EXACT_SET(b, v) \
   ((b)->fp_math_ctrl = (v) ? ((b)->fp_math_ctrl | nir_fp_exact) : ((b)->fp_math_ctrl & ~(uint32_t)nir_fp_exact))


#ifdef S21_AIR
/* Gallium in Mesa 26: the shader stages are mesa_shader_stage (air_metal.c only). */
#define pipe_shader_type mesa_shader_stage
#define PIPE_SHADER_VERTEX MESA_SHADER_VERTEX
#define PIPE_SHADER_FRAGMENT MESA_SHADER_FRAGMENT
#define PIPE_SHADER_COMPUTE MESA_SHADER_COMPUTE
#define PIPE_SHADER_TYPES (MESA_SHADER_COMPUTE + 1)
#endif

/* unreachable() is UNREACHABLE() in Mesa 26 */
#ifndef unreachable
#define unreachable(s) __builtin_unreachable()
#endif

/* nir_def::parent_instr and nir_metadata_preserve(): see the log's S21_AIR group */
#define S21_DEF_INSTR(d) nir_def_instr(d)
#define S21_METADATA_PRESERVE(impl, m) nir_progress(true, (impl), (m))

#endif
