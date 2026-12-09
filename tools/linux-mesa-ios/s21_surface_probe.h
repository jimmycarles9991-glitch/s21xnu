/* Shared BGRA sampling for the Aegir producer and EAGL consumer. */
#ifndef S21_SURFACE_PROBE_H
#define S21_SURFACE_PROBE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct s21_surface_grid {
    uint64_t rgb;
    uint64_t alpha;
    uint64_t digest;
};

/* One point at the center of each eighth. Bit 0 is the top-left point.
 * The digest covers the four raw BGRA bytes per point, in row-major order. */
static inline bool
s21_surface_sample(const uint8_t *base, size_t alloc, size_t row,
                   size_t width, size_t height, struct s21_surface_grid *grid)
{
    if (!base || !width || !height || width > SIZE_MAX / 15 ||
        height > SIZE_MAX / 15 || row < 4 * width || alloc < 4 * width ||
        height - 1 > (alloc - 4 * width) / row)
        return false;

    grid->rgb = grid->alpha = 0;
    grid->digest = UINT64_C(14695981039346656037);
    for (unsigned y = 0; y < 8; y++) {
        const uint8_t *line = base + row * ((2 * y + 1) * height / 16);
        for (unsigned x = 0; x < 8; x++) {
            const uint8_t *p = line + 4 * ((2 * x + 1) * width / 16);
            uint64_t bit = UINT64_C(1) << (8 * y + x);
            if (p[0] || p[1] || p[2])
                grid->rgb |= bit;
            if (p[3])
                grid->alpha |= bit;
            for (unsigned c = 0; c < 4; c++)
                grid->digest = (grid->digest ^ p[c]) * UINT64_C(1099511628211);
        }
    }
    return true;
}

#endif
