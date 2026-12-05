#!/bin/bash
# S21: register 0171's sweet_threadwatch.c (p3s threadwatch, created by 0171-s21-p3s-threadwatch-wifid.patch)
# in osfmk/conf/files. Appended at the end of the list instead of p3s's mid-file hunk, whose context
# (kdp.c/kern_stackshot.c neighbourhood) does not match this XNU's files list, so dxb skipped 0171 whole.
set -euo pipefail

[[ "${MACHINE_CONFIG:-}" == SWEET ]] || exit 0
[[ -f osfmk/conf/files ]] || exit 1

grep -q 'sweet_threadwatch' osfmk/conf/files || printf 'osfmk/kern/sweet_threadwatch.c\t\tstandard\n' >> osfmk/conf/files
