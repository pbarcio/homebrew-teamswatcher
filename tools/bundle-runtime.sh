#!/bin/bash
# Builds the self-contained runtime that goes inside TeamsWatcher.app: its own Python with
# ownscribe, the audio helper and a small ffmpeg, so a Mac needs no Homebrew, uv or Xcode.
#
#   tools/bundle-runtime.sh [output folder]     default: build.noindex/runtime
#   tools/bundle-runtime.sh --ownscribe-only [output folder]     only our own code, in one made earlier
#
# Needs uv and the Xcode Command Line Tools, on the Mac that builds the release only.
set -euo pipefail
cd "$(dirname "$0")/.."
only=""; if [[ "${1:-}" == "--ownscribe-only" ]]; then only=1; shift; fi
OUT="${1:-build.noindex/runtime}"
CACHE="build.noindex/cache"
# The oldest macOS it has to run on. Without this, uv picks and builds libraries for the macOS of
# this Mac only, and they crash on an older one.
MACOS="14.2"
export MACOSX_DEPLOYMENT_TARGET="$MACOS"
export CMAKE_ARGS="-DCMAKE_OSX_DEPLOYMENT_TARGET=$MACOS -DGGML_NATIVE=OFF"
FFMPEG_VERSION="7.1.1"
FFMPEG_SHA256="733984395e0dbbe5c046abda2dc49a5544e7e0e1e2366bba849222ae9e3a03b1"
mkdir -p "$CACHE" "$(dirname "$OUT")"
CACHE="$(cd "$CACHE" && pwd)"

build_helper() {
  swiftc -O -target arm64-apple-macos14.2 -framework ScreenCaptureKit -framework CoreMedia -framework AVFAudio \
    -framework AppKit -framework CoreGraphics -framework CoreAudio -framework AudioToolbox \
    -o "$OUT/bin/ownscribe-audio" ownscribe/swift/Sources/AudioCapture.swift
}
# The launcher finds everything next to itself, and never writes into the signed app.
write_launcher() {
rm -f "$OUT/bin/ownscribe"
cat > "$OUT/bin/ownscribe" <<'L'
#!/bin/bash
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PATH="$here:/usr/bin:/bin:/usr/sbin:/sbin" PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1
export NUMBA_CACHE_DIR="${NUMBA_CACHE_DIR:-$HOME/Library/Caches/TeamsWatcher/numba}"
unset PYTHONHOME PYTHONPATH
exec "$here/python3.12" -c 'import sys; sys.argv[0] = "ownscribe"; from ownscribe.cli import cli; cli()' "$@"
L
chmod +x "$OUT/bin/ownscribe"
}
compile_python() { "$OUT/bin/python3.12" -m compileall -q --invalidation-mode unchecked-hash "$1" || true; }

if [[ -n "$only" ]]; then
  OUT="$(cd "$OUT" && pwd)"; ours="$OUT/lib/python3.12/site-packages/ownscribe"
  uv pip install --quiet --python "$OUT/bin/python3.12" --link-mode copy --no-deps --refresh-package ownscribe \
    --reinstall-package ownscribe "ownscribe @ file://${PWD// /%20}/ownscribe"
  find "$ours" -type d -name __pycache__ -prune -exec rm -rf {} +  # compiled from the code before
  build_helper
  write_launcher
  compile_python "$ours"
  exit 0
fi

# ffmpeg: only its own decoders (LGPL), nothing from Homebrew linked in.
build_ffmpeg() {
  local bin="$CACHE/ffmpeg-$FFMPEG_VERSION/ffmpeg" tar="$CACHE/ffmpeg-$FFMPEG_VERSION.tar.xz"
  [[ -x "$bin" ]] && return 0
  [[ -f "$tar" ]] || curl -fsSL -o "$tar" "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz"
  echo "$FFMPEG_SHA256  $tar" | shasum -a 256 -c - >/dev/null || { echo "ffmpeg's checksum doesn't match" >&2; rm -f "$tar"; return 1; }
  tar -xf "$tar" -C "$CACHE"
  cd "$CACHE/ffmpeg-$FFMPEG_VERSION"
  ./configure --disable-autodetect --disable-doc --disable-debug --disable-network --disable-ffplay \
    --disable-ffprobe --disable-avdevice --disable-encoders --enable-encoder=pcm_s16le,pcm_f32le,flac \
    --disable-muxers --enable-muxer=wav,flac,pcm_s16le,null --extra-cflags=-mmacosx-version-min=14.2 \
    --extra-ldflags=-mmacosx-version-min=14.2 >/dev/null
  make -j"$(( $(sysctl -n hw.ncpu) * 3 / 4 ))" ffmpeg >/dev/null 2>&1
}
build_ffmpeg & ffmpeg_job=$!

# Python: uv's standalone build, which runs from any folder.
uv python install --quiet --managed-python 3.12
py="$(uv python find --managed-python --no-project 3.12)"
home="$("$py" -c 'import sys; print(sys.base_prefix)')"
rm -rf "$OUT"
cp -R "$home" "$OUT"
OUT="$(cd "$OUT" && pwd)"
rm -f "$OUT"/lib/python3.12/EXTERNALLY-MANAGED

# The backup transcriber (whisperx, pyannote, torch) stays out: most of the size, and MLX is used
# on every Apple Silicon Mac.
overrides="$(mktemp)"; trap 'rm -f "$overrides"' EXIT
for p in whisperx pyannote-audio torch torchaudio; do echo "$p ; sys_platform == 'never'"; done > "$overrides"
uv pip install --quiet --python "$OUT/bin/python3.12" --python-platform aarch64-apple-darwin --link-mode copy \
  --refresh-package llama-cpp-python --reinstall-package llama-cpp-python --overrides "$overrides" "ownscribe[mlx] @ file://${PWD// /%20}/ownscribe"

build_helper

write_launcher
wait "$ffmpeg_job"
cp "$CACHE/ffmpeg-$FFMPEG_VERSION/ffmpeg" "$OUT/bin/ffmpeg"
strip -x "$OUT/bin/ffmpeg" 2>/dev/null || true

# Not needed to run it.
find "$OUT/bin" -mindepth 1 ! -name python3.12 ! -name ownscribe ! -name ownscribe-audio ! -name ffmpeg -delete
rm -rf "$OUT"/lib/python3.12/site-packages/{pip,pip-*,mlx/include,bin}
rm -rf "$OUT"/{include,share} "$OUT"/lib/{tcl*,tk*,itcl*,thread*,pkgconfig} \
  "$OUT"/lib/python3.12/{test,idlelib,tkinter,ensurepip,lib2to3,turtledemo} "$OUT"/lib/python3.12/lib-dynload/_tkinter*
find "$OUT/lib" -type d \( -name tests -o -name __pycache__ \) -prune -exec rm -rf {} +
compile_python "$OUT/lib/python3.12"

# Every library and program has to run on that macOS.
bad="$(find "$OUT" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -100 \) -print0 | while IFS= read -r -d '' f; do
  needs="$(vtool -show-build "$f" 2>/dev/null | awk '/minos|^ *version [0-9]/{print $2; exit}')"
  [[ -n "$needs" ]] || continue
  [[ "$(printf '%s\n%s\n' "$needs" "$MACOS" | sort -V | tail -1)" == "$MACOS" ]] || echo "  $needs  ${f#"$OUT"/}"
done)"
[[ -z "$bad" ]] || { printf 'These need a newer macOS than %s:\n%s\n' "$MACOS" "$bad" >&2; exit 1; }
echo "Runtime: $OUT ($(du -sh "$OUT" | cut -f1 | tr -d ' '))"
