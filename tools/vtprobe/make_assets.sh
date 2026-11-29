#!/bin/sh
# Generate the loopback assets used by `vtprobe web` without touching the device.
# Output defaults to /home/tom/Downloads/vt-assets; pass another directory if needed.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUT=${1:-/home/tom/Downloads/vt-assets}

command -v ffmpeg >/dev/null 2>&1 || { echo "ffmpeg not found" >&2; exit 1; }
mkdir -p "$OUT"
TMP=$(mktemp -d "$OUT/.make.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

cp "$HERE/page.html" "$TMP/page.html"

# H.264 High + AAC, 10 s.  The probe checks VideoToolbox, AVAssetReader and AVPlayer.
ffmpeg -y -loglevel error \
  -f lavfi -i 'testsrc2=size=640x360:rate=30:duration=10' \
  -f lavfi -i 'sine=frequency=440:sample_rate=44100:duration=10' \
  -c:v libx264 -profile:v high -level 3.1 -pix_fmt yuv420p \
  -g 60 -keyint_min 60 -sc_threshold 0 \
  -c:a aac -b:a 64k -shortest -movflags +faststart \
  "$TMP/test.mp4"

# Fragmented MP4 HLS (Safari's native path), 2 s segments.
ffmpeg -y -loglevel error -i "$TMP/test.mp4" \
  -map 0:v:0 -map '0:a:0?' -c copy -f hls \
  -hls_time 2 -hls_playlist_type vod -hls_segment_type fmp4 \
  -hls_fmp4_init_filename init.mp4 \
  -hls_segment_filename "$TMP/seg%d.m4s" "$TMP/stream.m3u8"

cat > "$TMP/master.m3u8" <<'EOF'
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,CODECS="avc1.64001f,mp4a.40.2"
stream.m3u8
EOF

for f in page.html test.mp4 master.m3u8 stream.m3u8 init.mp4 seg0.m4s seg1.m4s seg2.m4s seg3.m4s seg4.m4s; do
  [ -s "$TMP/$f" ] || { echo "missing generated file: $f" >&2; exit 1; }
  rm -f "$OUT/$f"
  mv "$TMP/$f" "$OUT/$f"
done

cd "$OUT"
sha256sum page.html test.mp4 master.m3u8 stream.m3u8 init.mp4 seg*.m4s
echo "assets ready in $OUT"
