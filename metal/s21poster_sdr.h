#ifndef S21POSTER_SDR_H
#define S21POSTER_SDR_H
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
/* Only Aegir. Do not change any other process, the compositor, or GPU capabilities. */
static inline bool s21_poster_sdr_process(const char *name) {
    return name && (strcmp(name, "AegirPoster") == 0 ||
        strcmp(name, "PridePoster") == 0 ||
        strcmp(name, "PridePosterExten") == 0 ||
        strcmp(name, "PridePosterExtension") == 0 ||
        strcmp(name, "UnityPoster") == 0 ||
        strcmp(name, "UnityPosterExten") == 0 ||
        strcmp(name, "UnityPosterExtension") == 0);
}
/* XR uses a biased representation which the current AIR backend does not implement.
 * Preserve ordinary formats including RGBA16Float (115). This is an SDR fallback,
 * not an assertion that the renderer supports XR or a full HDR implementation. */
static inline uintptr_t s21_poster_sdr_format(uintptr_t format) {
    return format >= 552 && format <= 555 ? ((format & 1) ? 81 : 80) : format;
}
#endif
