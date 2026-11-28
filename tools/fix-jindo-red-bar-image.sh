#!/bin/bash
# Patch the already-built known-good/V33/gputest root to remove the cosmetic
# rdar:45025538 red status-bar strip.  Host-only; it never boots, pushes,
# kexecs, flashes, partitions or SSHes.
#
# The working image a8aa0b9e... booted to the UI but lacks the runtime Jindo
# override under private/var/preferences.  This script copies it to a new sparse
# image, writes the exact 255-byte XML plist proven on the older fixed image,
# verifies it read-only, fscks, hashes and writes .sha256.
#
# Run as root:
#   sudo /home/tom/s21xnu-linux-mesa/tools/fix-jindo-red-bar-image.sh
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

SRC=${SRC:-/mnt/7FEF-EA6C/ios/build/iosroot-s21-known-good-v33-gputest.img}
OUT=${OUT:-/mnt/7FEF-EA6C/ios/build/iosroot-s21-known-good-v33-gputest-no-redbar.img}
MNT=${MNT:-/mnt/iosroot-jindo-fix}
REPO=${REPO:-/home/tom/s21xnu-linux-mesa}
TMPROOT=${TMPROOT:-/tmp/opencode}

SIZE=17179869184
SRC_SHA=a8aa0b9e5235d8bf4ee0c5a821f426c5810f6387f5be4bf3b5bb1e96e9ed2196
JINDO_SHA=43f5bcaa928a01d242266726398f698bcc16dea9bb119de87b951aae0bac1d38
EAGL_SHA=b8b79eb8a2bbaf06427d92b11840e5a37d1157b4c4b280b72a7fc15e316d6b0a
GPU_TEST_SHA=a00d00ff4584e7b637d2c13619244895c3debae8fded33ffb9063ef7c6f3b6ea
JINDO_REL=iOSRoot/private/var/preferences/FeatureFlags/Domain/SpringBoard.plist

die() { echo "STOP: $*" >&2; exit 1; }
hash() { sha256sum "$1" | awk '{print $1}'; }
need_hash() { [ "$(hash "$1")" = "$2" ] || die "hash mismatch: $1 (expected $2)"; }

tmp=
cleanup() {
  if mountpoint -q "$MNT" 2>/dev/null; then
    sync || true
    umount "$MNT" 2>/dev/null || umount -l "$MNT" 2>/dev/null || true
  fi
  [ ! -d "$MNT" ] || rmdir "$MNT" 2>/dev/null || true
  [ -z "$tmp" ] || rm -rf "$tmp"
}
trap cleanup EXIT

[ "$(id -u)" -eq 0 ] || die 'must run as root via sudo'
[ -f "$SRC" ] || die "missing source image: $SRC"
[ "$(stat -c %s "$SRC")" = "$SIZE" ] || die 'source image size mismatch'
need_hash "$SRC" "$SRC_SHA"
[ ! -e "$OUT" ] || die "refusing to overwrite $OUT; move it aside first"
[ ! -e "$OUT.sha256" ] || die "refusing to overwrite $OUT.sha256"
[ ! -e "$MNT" ] || die "mountpoint already exists: $MNT"
[ -f "$REPO/tools/jindo-flag.py" ] || die 'missing tools/jindo-flag.py'
command -v fsck.hfsplus >/dev/null 2>&1 || die 'fsck.hfsplus required'
command -v 7z >/dev/null 2>&1 || die '7z required'
[ -d "$TMPROOT" ] || die "missing temp root: $TMPROOT"
tmp=$(mktemp -d "$TMPROOT/jindo-verify.XXXXXX")

echo "source verified: $SRC_SHA"
echo "copying sparse image (working root preserved)"
cp --sparse=always -- "$SRC" "$OUT"
[ "$(stat -c %s "$OUT")" = "$SIZE" ] || die 'copied image size mismatch'

mkdir -p "$MNT"
mount -t hfsplus -o loop,force,rw,nls=utf8 "$OUT" "$MNT"
python3 "$REPO/tools/jindo-flag.py" "$MNT"
sync
umount "$MNT"
mounted=0
rmdir "$MNT" 2>/dev/null || true

fsck.hfsplus -fy "$OUT" > "$tmp/fsck.log" 2>&1 || {
  tail -80 "$tmp/fsck.log" >&2
  die 'post fsck failed'
}
grep -q 'appears to be OK' "$tmp/fsck.log" || die 'post fsck did not report OK'

echo "verifying final plists and artifacts read-only"
7z e -so "$OUT" "$JINDO_REL" > "$tmp/jindo.plist" 2>/dev/null || die 'cannot read final Jindo plist'
need_hash "$tmp/jindo.plist" "$JINDO_SHA"
7z e -so "$OUT" iOSRoot/usr/bin/libs21eagl.dylib > "$tmp/libs21eagl.dylib" 2>/dev/null || die 'cannot read final EAGL'
need_hash "$tmp/libs21eagl.dylib" "$EAGL_SHA"
7z e -so "$OUT" iOSRoot/usr/bin/s21-gpu-test > "$tmp/s21-gpu-test" 2>/dev/null || die 'cannot read final gpu test'
need_hash "$tmp/s21-gpu-test" "$GPU_TEST_SHA"

sha256sum "$OUT" > "$OUT.sha256"
final_sha=$(awk '{print $1}' "$OUT.sha256")
[ "$final_sha" != "$SRC_SHA" ] || die 'final image identical to source'
stat -c '%n %s %U:%G %a' "$OUT"
cat "$OUT.sha256"
echo "JINDO_REDBAR_FIX_READY sha=$final_sha src=$SRC_SHA jindo=$JINDO_SHA eagl=$EAGL_SHA gpu_job=paint-once+jetsam"
