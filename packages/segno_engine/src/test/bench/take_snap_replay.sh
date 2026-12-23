#!/usr/bin/env bash
# Build and run the take snap replay (SEG-226): the first takes of a real
# capture through the engine with the snap on, offline (take_snap_replay.c).
#   ./take_snap_replay.sh <capture dir> [--input N]
# OUT_DIR, CC, CXX and EXTRA_CFLAGS as for bench_fx_parallel.sh.
set -euo pipefail
cd "$(dirname "$0")/../../.."   # src/test/bench -> packages/segno_engine

CC=${CC:-cc}
CXX=${CXX:-c++}
OUT_DIR="${OUT_DIR:-build/bench}"
mkdir -p "$OUT_DIR"
STD="-std=gnu11 -O2 -DNDEBUG -I src/core -I src/midi -I src/miniaudio"

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) LIBS="-lole32 -lwinmm -lstdc++ -lm" ;;
  Darwin) LIBS="-framework CoreAudio -framework AudioToolbox -framework AudioUnit -framework CoreFoundation -lpthread -lc++ -lm" ;;
  *) LIBS="-lpthread -lstdc++ -lm -ldl" ;;   # Linux: miniaudio dlopen()s its backends
esac

. src/test/engine_build.sh   # ENGINE_SRC, engine_objects, queue_compile

echo "== building the stretch shim ==" >&2
queue_compile "$OUT_DIR/le_stretch.o" $CXX -std=c++17 -O2 -DNDEBUG src/stretch/le_stretch.cpp
echo "== building take_snap_replay ==" >&2
engine_objects ENGINE_OBJS "$OUT_DIR/obj/take_snap_replay" $CC $STD ${EXTRA_CFLAGS:-}
run_queue
# shellcheck disable=SC2086
$CC $STD ${EXTRA_CFLAGS:-} src/test/bench/take_snap_replay.c $ENGINE_OBJS "$OUT_DIR/le_stretch.o" \
  $LIBS ${STATIC:+-static} -o "$OUT_DIR/take_snap_replay"
case "$OUT_DIR" in
  /*) BIN="$OUT_DIR/take_snap_replay" ;;
  *) BIN="$(pwd)/$OUT_DIR/take_snap_replay" ;;
esac
echo "binary: $BIN" >&2

"$BIN" "$@"
