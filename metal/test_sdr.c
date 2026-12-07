#include "s21poster_sdr.h"
#include <assert.h>
int main(void) {
    assert(s21_poster_sdr_process("AegirPoster"));
    assert(!s21_poster_sdr_process("AegirPosterExtra"));
    assert(!s21_poster_sdr_process("PosterBoard"));
    assert(!s21_poster_sdr_process("SpringBoard"));
    assert(!s21_poster_sdr_process(NULL));
    assert(s21_poster_sdr_format(552)==80);
    assert(s21_poster_sdr_format(553)==81);
    assert(s21_poster_sdr_format(554)==80);
    assert(s21_poster_sdr_format(555)==81);
    for (uintptr_t n=0; n<1024; ++n) if (n<552||n>555) assert(s21_poster_sdr_format(n)==n);
}
