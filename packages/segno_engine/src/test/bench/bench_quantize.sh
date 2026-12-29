#!/usr/bin/env bash
# Build + run the Quantize bench (SEG-306): what it costs, and what it does to
# a recording. NOT part of the test gate. Usage in bench_quantize.c; with no
# arguments it times. The binary lands in packages/segno_engine/build/bench/
# (git-ignored).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"   # packages/segno_engine
CC=${CC:-cc}
CXX=${CXX:-c++}
OUT="$ROOT/build/bench"
mkdir -p "$OUT"
case "$(uname -s)" in
  Darwin) LIBS="-framework CoreAudio -framework AudioToolbox -framework AudioUnit -framework CoreFoundation -lpthread -lm" ;;
  *) LIBS="-lpthread -lm -ldl" ;;
esac
FLAGS="-O2 -DNDEBUG -I $ROOT/src/core -I $ROOT/src/miniaudio"
OBJS="$OUT/quantize_stretch.o"
# shellcheck disable=SC2086
$CXX -std=c++17 $FLAGS -c "$ROOT/src/stretch/le_stretch.cpp" -o "$OBJS"
for src in test/bench/bench_quantize core/engine_quantize core/le_aubio \
           miniaudio/miniaudio_impl; do
  obj="$OUT/quantize_$(basename "$src").o"
  # shellcheck disable=SC2086
  $CC -std=gnu11 $FLAGS -c "$ROOT/src/$src.c" -o "$obj"
  OBJS="$OBJS $obj"
done
# shellcheck disable=SC2086
$CXX $OBJS $LIBS -o "$OUT/bench_quantize"
if [ $# -eq 0 ]; then set -- time; fi
"$OUT/bench_quantize" "$@"
