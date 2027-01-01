/*
 * engine_memory.h — how much memory may still be taken, and what is given up
 * for it (SEG-300).
 *
 * The console has 8 GB and no swap, and the loops are locked in RAM
 * (rt_alloc.h). The kernel grants a mapping whatever is free, so running out
 * never shows as a failed allocation: it shows later, when the pages are
 * written, and then the kernel ends the app. So a buffer is asked for here
 * before it is taken, and LE_MEM_RESERVE_BYTES always stay free for the system
 * and the app.
 *
 * What stays in memory also leaves LE_MEM_SOUNDS_BYTES for the sounds of the
 * instruments: their samples, their effects and what a rack is made of. A
 * sound that is loaded while the loops have taken all they may still fits
 * then. Undo steps may lie there until one needs it (SEG-330).
 *
 * What is free is what the kernel reports as available, less what was handed
 * out and is not filled yet: a mapping costs nothing until its pages are
 * faulted in, which the background prefaulter does at a steady pace
 * (engine_prefault.h). Where the kernel does not report it (macOS and Windows,
 * the development builds) there is no limit.
 *
 * The converted copies of loops recorded at another rate count as free: those
 * loops play on without them (engine_own_copy.h).
 *
 * What does not play gives way, in this order:
 *   1. buffers that no loop and no Undo or Redo step uses;
 *   2. the oldest Undo steps, of all tracks together;
 *   3. Redo steps, the farthest first.
 * An Undo step is a copy of the loop from before an edit. The loop itself holds
 * everything that was played, so a step that goes takes no sound with it.
 *
 * All of it runs on the control thread. The callback only reports which blocks
 * it has finished (le_block_over, engine_core.h), so no buffer is freed that it
 * may still read.
 */
#ifndef SEGNO_ENGINE_MEMORY_H
#define SEGNO_ENGINE_MEMORY_H

#include <stdint.h>

#include "segno_engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Bytes the kernel says can be allocated without swapping, or -1 when it does
 * not say (not Linux, or /proc unreadable). Any thread. */
int64_t le_mem_available(void);

/* What is left for sounds: the [sounds] of what stays in memory. What is soon
 * gone again leaves 0. */
#define LE_MEM_SOUNDS_BYTES (1024ll * 1024 * 1024)
#ifdef LE_NATIVE_TESTS
extern int64_t le_test_mem_sounds; /* the tests' own; 0 at first */
#define LE_MEM_FOR_SOUNDS le_test_mem_sounds
#else
#define LE_MEM_FOR_SOUNDS LE_MEM_SOUNDS_BYTES
#endif

/* Whether [bytes] more can be allocated and still leave [sounds] and
 * LE_MEM_RESERVE_BYTES, for a thread that is not the control thread (the
 * decoder, the renderer of a performance's stems). When they do not fit, it asks
 * the control thread to give up old steps, and waits for the answer a quarter of
 * a second at most. Never on the audio thread; on the control thread it only
 * waits in vain. */
int le_mem_wait(int64_t bytes, int64_t sounds);

/* Bytes that may still be taken: what is available, less the reserve and what
 * is handed out and not filled yet. Negative when the reserve is being used,
 * INT64_MAX when the free memory is not known. Control thread. */
int64_t le_mem_free(le_engine* e);

/* Whether nothing is on its way to [ch] or from it, and no take or overdub waits
 * to start on it. Control thread. */
int le_mem_settled(le_engine* e, int32_t ch);

/* The same once what no loop and no step uses is given back, as far as [bytes]
 * need it. Control thread, when le_mem_make_room may be called. */
int64_t le_mem_free_unused(le_engine* e, int64_t bytes);

/* Who asks for room, which decides whether the newest step of all tracks may
 * go for it. */
typedef enum {
  /* A further lap of an overdub: it stays. Without a buffer of its own the lap
   * joins the step before it. */
  LE_MEM_LAP = 0,
  /* The first lap of an overdub: it goes, last of all. */
  LE_MEM_OVERDUB = 1,
  /* le_mem_look: whatever can go does, even when that is not enough. The
   * newest step stays. */
  LE_MEM_LOOK = 2
} le_mem_who;

/* Makes room for [bytes] more on [ch] (-1: on no track), giving up steps if it
 * has to. The Redo steps of [ch] go first, since an overdub ends them anyway.
 * Returns whether the bytes fit. When they do not, no step was given up, except
 * for LE_MEM_LOOK. Control thread, never between choosing a pool slot and using
 * it: a buffer no step names yet may be freed. */
int le_mem_make_room(le_engine* e, int32_t ch, int64_t bytes, le_mem_who who);

/* The same for what does not become a step: [bytes] on [ch] that leave [keep]
 * and [sounds] more, free or in steps that can still go. The newest step counts
 * for [keep] alone, since it never goes for a sound. LE_OK when they fit;
 * LE_ERR_NOT_READY when what would make them fit cannot go yet, and
 * LE_ERR_CAPACITY when there is nothing left to go. Then no step was given
 * up. */
int32_t le_mem_ask(le_engine* e, int32_t ch, int64_t bytes, int64_t keep,
                   int64_t sounds, le_mem_who who);

/* The same for a sound of an instrument, on no track. What would make it fit and
 * cannot go yet, a converted copy too, comes out of the reserve, half of which
 * stays: whatever asks or records next gives that back. Returns whether the
 * bytes fit. */
int le_mem_ask_sound(le_engine* e, int64_t bytes, int64_t keep);

/* What le_mem_ask_sound would answer now. No step goes for it. */
int le_mem_sound_fits(le_engine* e, int64_t bytes, int64_t keep);

/* The same for a copy that is made in the middle of an edit of [ch] and is soon
 * gone again (what a performance recording keeps): nothing on [ch] goes, nor
 * the step that Undo or Redo reaches next on any track. */
int32_t le_mem_ask_copy(le_engine* e, int32_t ch, int64_t bytes);

/* Tells the other threads what is promised and not written yet (le_mem_free
 * leaves it out), so that le_mem_wait does not hand it out again. At the end of
 * the event drain; NULL: the engine is gone. */
void le_mem_publish(le_engine* e);

/* Answers le_mem_wait. Four times a second while something records: restores
 * the reserve when anything has used it, the app itself included. From the
 * event drain. */
void le_mem_look(le_engine* e);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_MEMORY_H */
