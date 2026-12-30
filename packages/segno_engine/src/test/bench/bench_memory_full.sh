#!/usr/bin/env bash
# Build and run the full-memory bench (SEG-300): what happens when loops and
# Undo layers fill the RAM (bench_memory_full.c). Linux only, and only where
# the memory is limited: a container (docker run --memory 1g --memory-swap 1g
# --cap-add IPC_LOCK) or a small VM.
#   ./bench_memory_full.sh overdub|loops [--heard] [--lanes N] [--loop S]
#     [--rate HZ] [--minutes N]
# BUILD_ONLY=1 stops after the build. OUT_DIR, CC, CXX, STATIC and
# EXTRA_CFLAGS as for bench_fx_parallel.sh.
set -euo pipefail
cd "$(dirname "$0")/../../.."   # src/test/bench -> packages/segno_engine

CC=${CC:-cc}
CXX=${CXX:-c++}
OUT_DIR="${OUT_DIR:-build/bench}"
mkdir -p "$OUT_DIR"
STD="-std=gnu11 -O2 -DNDEBUG -I src/core -I src/midi -I src/miniaudio"
LIBS="-lpthread -lstdc++ -lm -ldl"

. src/test/engine_build.sh   # ENGINE_SRC, engine_objects, queue_compile

queue_compile "$OUT_DIR/le_stretch.o" $CXX -std=c++17 -O2 -DNDEBUG src/stretch/le_stretch.cpp
echo "== building bench_memory_full ==" >&2
engine_objects ENGINE_OBJS "$OUT_DIR/obj/bench_memory_full" $CC $STD ${EXTRA_CFLAGS:-}
run_queue
# shellcheck disable=SC2086
$CC $STD ${EXTRA_CFLAGS:-} src/test/bench/bench_memory_full.c $ENGINE_OBJS "$OUT_DIR/le_stretch.o" \
  $LIBS ${STATIC:+-static} -o "$OUT_DIR/bench_memory_full"
case "$OUT_DIR" in
  /*) BIN="$OUT_DIR/bench_memory_full" ;;
  *) BIN="$(pwd)/$OUT_DIR/bench_memory_full" ;;
esac
echo "binary: $BIN" >&2
[ -n "${BUILD_ONLY:-}" ] && exit 0

"$BIN" "$@"
