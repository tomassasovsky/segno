/*
 * engine_memory.c — how much memory may still be taken, and what is given up
 * for it (engine_memory.h).
 *
 * Making room has two halves. The plan counts, track by track, how many steps
 * would go and what that gives back, and changes nothing; only a plan that is
 * enough is carried out. So a request that cannot be met costs no step.
 *
 * Steps go from the bottom of a track's Undo stack and from the far end of its
 * Redo stack, never from the middle, so every step that is left still leads
 * where it did.
 */
#include "engine_memory.h"
#include "engine_hold.h"
#include "engine_image.h"
#include "engine_instruments.h"

#include <stdio.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <time.h>
#endif

#include "engine_core.h"
#include "engine_heard.h"
#include "engine_own_copy.h"
#include "engine_own_rate.h"
#include "engine_prefault.h"
#include "engine_private.h"
#include "engine_take.h"

#ifdef LE_NATIVE_TESTS
int64_t (*le_test_mem_available_hook)(void) = NULL;
int64_t le_test_mem_sounds = 0;
#endif

int64_t le_mem_available(void) {
#ifdef LE_NATIVE_TESTS
  if (le_test_mem_available_hook != NULL) return le_test_mem_available_hook();
#endif
#if defined(__linux__)
  FILE* f = fopen("/proc/meminfo", "r");
  if (f == NULL) return -1;
  char line[128];
  int64_t kb = -1;
  while (fgets(line, sizeof(line), f) != NULL) {
    long long v = 0;
    if (sscanf(line, "MemAvailable: %lld kB", &v) == 1) {
      kb = (int64_t)v;
      break;
    }
  }
  fclose(f);
  return kb < 0 ? -1 : kb * 1024;
#else
  return -1;
#endif
}

/* ---- a thread that is not control asks ---- */

/* One request at a time. The thread that holds [taken] writes [bytes] and
 * [sounds], then [asked]; control answers with [answered], the same number,
 * after [fits]. */
static struct {
  atomic_int taken;
  _Atomic int64_t bytes;
  _Atomic int64_t sounds;
  _Atomic uint32_t asked;
  _Atomic uint32_t answered;
  atomic_int fits;
} g_mem_request;

enum { LE_MEM_WAIT_MS = 250, LE_MEM_WAIT_STEP_MS = 2 };

static void le_mem_sleep(void) {
#if defined(_WIN32)
  Sleep(LE_MEM_WAIT_STEP_MS);
#else
  const struct timespec ts = {0, LE_MEM_WAIT_STEP_MS * 1000000L};
  nanosleep(&ts, NULL);
#endif
}

/* What is promised and not written yet, as of control's last drain
 * (le_mem_publish), for the threads that have no engine. */
static _Atomic int64_t g_mem_promised;

static int le_mem_allows(int64_t bytes) {
  const int64_t promised = atomic_load(&g_mem_promised);
  const int64_t avail = le_mem_available();
  return avail < 0 || avail - promised - bytes >= LE_MEM_RESERVE_BYTES;
}

int le_mem_wait(int64_t bytes, int64_t sounds) {
  if (le_mem_allows(bytes + sounds)) return 1;
  int mine = 0;
  int fits = 0;
  uint32_t id = 0;
  for (int ms = 0; ms < LE_MEM_WAIT_MS; ms += LE_MEM_WAIT_STEP_MS) {
    if (!mine) {
      int none = 0;
      mine = atomic_compare_exchange_strong(&g_mem_request.taken, &none, 1);
      if (mine) {
        id = atomic_load(&g_mem_request.asked) + 1;
        atomic_store(&g_mem_request.bytes, bytes);
        atomic_store(&g_mem_request.sounds, sounds);
        atomic_store(&g_mem_request.asked, id);
      }
    } else if (atomic_load(&g_mem_request.answered) == id) {
      fits = atomic_load(&g_mem_request.fits);
      break;
    }
    le_mem_sleep();
  }
  if (mine) {
    /* Unanswered, it is withdrawn: control finds it answered. */
    if (!fits) atomic_store(&g_mem_request.answered, id);
    atomic_store(&g_mem_request.taken, 0);
  }
  return fits;
}

static int le_mem_opening(le_engine* e);

/* Control's side: LE_ERR_NOT_READY leaves the request for the next drain. */
static void le_mem_answer(le_engine* e) {
  const uint32_t id = atomic_load(&g_mem_request.asked);
  if (atomic_load(&g_mem_request.answered) == id) return;
  const int64_t bytes = atomic_load(&g_mem_request.bytes);
  int32_t rc = le_mem_ask(e, -1, bytes, le_take_step_bytes(e),
                          atomic_load(&g_mem_request.sounds), LE_MEM_LAP);
  /* No step can go before an Open is done, which takes longer than the wait. */
  if (le_mem_opening(e) && le_mem_free(e) >= bytes) rc = LE_OK;
  if (rc == LE_ERR_NOT_READY) return;
  atomic_store(&g_mem_request.fits, rc == LE_OK);
  atomic_store(&g_mem_request.answered, id);
}

/* What is handed out and not filled yet, and what the takes may still write,
 * less what the converted copies give back when it is needed
 * (engine_own_copy.h). */
static int64_t le_mem_promised(le_engine* e) {
  return le_prefault_unfilled_bytes(e) + le_take_claimed(e) -
         le_own_copy_lent(e);
}

void le_mem_publish(le_engine* e) {
  atomic_store(&g_mem_promised, e != NULL ? le_mem_promised(e) : 0);
}

int64_t le_mem_free(le_engine* e) {
  /* The promised part first: a page that lands between the two readings then
   * counts twice, never not at all. */
  const int64_t promised = le_mem_promised(e);
  const int64_t avail = le_mem_available();
  return avail < 0 ? INT64_MAX : avail - promised - LE_MEM_RESERVE_BYTES;
}

/* ---- what may go now ---- */

/* Whether an event waits for control's next drain: a layer, a take or the tail
 * of its effects has ended. */
static int le_mem_event_waits(le_engine* e) {
  return atomic_load_explicit(&e->evt_ring.tail, memory_order_acquire) !=
         atomic_load_explicit(&e->evt_ring.head, memory_order_relaxed);
}

/* Whether every posted command has run and no event waits. Until then a buffer
 * that no step names may still be in a command, or in the callback's hands. */
static int le_mem_quiet(le_engine* e) {
  return e->commands_posted <=
             atomic_load_explicit(&e->a_commands_published,
                                  memory_order_acquire) &&
         !le_mem_event_waits(e);
}

/* Whether [ch]'s history is about to change: a Clear, an Undo or a Redo the
 * callback has not carried out or control has not filed, a length edit, a
 * Bounce, an image on its way in, or an Undo that waits for an overdub to end
 * (with a step gone it would empty the track). */
static int le_mem_track_busy(le_engine* e, int32_t ch) {
  const le_track* t = &e->tracks[ch];
  if (e->mem_copying == ch + 1) return 1; /* le_mem_ask_copy */
  const int cleared = t->undo_count > 0 &&
                      t->undo_stack[t->undo_count - 1].kind == LE_HIST_CLEAR;
  return t->state_cmds_posted >
             atomic_load_explicit(&t->a_state_acks, memory_order_acquire) ||
         /* le_clear_track: posted, its entry not on the stack yet */
         t->clear_cmd_ack > t->state_cmds_posted ||
         (cleared && !t->undo_stack[t->undo_count - 1].fade_ready) ||
         t->clear_restore_pending || t->cancel_pending || t->length_pending ||
         t->bounce_inflight != NULL || t->queued_undo > 0 ||
         le_heard_attach_pending(e, ch);
}

/* Whether a session is being opened: an EMPTY track that has a length was
 * staged and waits for le_engine_commit_session. */
static int le_mem_opening(le_engine* e) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (load_i32(&t->a_state) == LE_TRACK_EMPTY &&
        load_i32(&t->lanes[0].a_len) > 0) {
      return 1;
    }
  }
  return 0;
}

/* Whether a take on EMPTY [ch] may still start without another press: a command
 * is on its way, or the track waits for a count-in, a level or the grid. */
static int le_mem_start_waits(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  /* The commands first: a wait that one of them began is published by then. */
  return e->commands_posted >
             atomic_load_explicit(&e->a_commands_published,
                                  memory_order_acquire) ||
         e->armed[ch] || load_i32(&t->a_pending) ||
         load_i32(&t->a_pending_launch);
}

int le_mem_settled(le_engine* e, int32_t ch) {
  return le_mem_quiet(e) && !le_mem_track_busy(e, ch) &&
         !le_mem_start_waits(e, ch);
}

/* Whether the callback has finished with an EMPTY [ch]'s own buffer, and no
 * take that waits to start will write it. The callback ends a wait and starts
 * its take in two stores, so what is read here of the two may not fit together.
 * The ticket does not depend on that: le_mem_look draws it when nothing waits,
 * and once its block is over, a take that had begun by then reads as begun. */
static int le_mem_at_rest(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  return e->empty_ticket[ch] != 0 && le_block_over(e, e->empty_ticket[ch]) &&
         load_i32(&t->a_state) == LE_TRACK_EMPTY &&
         load_i32(&t->lanes[0].a_len) == 0 && le_mem_quiet(e);
}

/* Whether pool slot [slot] of [t] is live, posted to the callback, or named by
 * a step, without the first [undo] Undo and [redo] Redo entries. */
static int le_mem_named(le_track* t, int32_t slot, int32_t undo, int32_t redo) {
  if (slot == load_i32(&t->lanes[0].a_live)) return 1;
  for (int32_t i = undo; i < t->undo_count; ++i) {
    if (t->undo_stack[i].slot == slot) return 1;
  }
  for (int32_t i = redo; i < t->redo_count; ++i) {
    if (t->redo_stack[i].slot == slot) return 1;
  }
  for (int32_t i = 0; i < t->outstanding_count; ++i) {
    if (t->outstanding_slots[i] == slot) return 1;
  }
  return 0;
}

/* ---- freeing ---- */

/* What the buffers of pool slot [slot] of [ch] give back when it is freed. One
 * as long as the longest take is only filled as far as its own take went: [len].
 * One that a loop at a rate of its own was given to be overdubbed (SEG-288) is
 * not filled at all before that, and what a converted copy fills counts as
 * free already. */
static int64_t le_mem_slot_bytes(le_engine* e, int32_t ch, int32_t slot,
                                 int32_t len) {
  const struct le_own_slot* own = le_own_at(e, ch, slot);
  int64_t frames = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    float* bufs[1 + LE_HEARD_PLANES];
    const int n = le_lane_slot_buffers(e, ch, l, slot, bufs) -
                  le_own_owed_buffers(own, l);
    if (n <= 0) continue;
    const int32_t cap = e->tracks[ch].lanes[l].pool_cap[slot];
    frames += (int64_t)n * (cap < e->max_loop_frames || cap < len ? cap : len);
  }
  return frames * (int64_t)sizeof(float);
}

/* What an image at a rate of its own (SEG-288) gives back when one that has it
 * lets go: all of it with the last, since a loop and its steps share one. [plan]
 * is the plan that drops them, after those it dropped already, 0 for one that
 * goes now. */
static int64_t le_mem_own_bytes(struct le_own_image* img, uint32_t plan) {
  if (img == NULL) return 0;
  if (plan == 0 || img->mem_plan != plan) img->mem_refs = 0;
  img->mem_plan = plan;
  return ++img->mem_refs ==
                 atomic_load_explicit(&img->refs, memory_order_acquire)
             ? le_own_bytes(img)
             : 0;
}

static int64_t le_mem_image_bytes(le_engine* e, int32_t ch, int32_t slot,
                                  uint32_t plan) {
  const struct le_own_slot* own = le_own_at(e, ch, slot);
  return le_mem_own_bytes(own != NULL ? le_own_image_of(own) : NULL, plan);
}

/* Forgets what is known about the content of pool slot [slot]: the number is
 * given out again. */
static void le_mem_forget_slot(le_engine* e, int32_t ch, int32_t slot) {
  atomic_store_explicit(&e->tracks[ch].a_slot_key[slot], 0u,
                        memory_order_relaxed);
  atomic_store_explicit(&e->perf.slot_image[ch][slot], 0u,
                        memory_order_relaxed);
}

/* Frees pool slot [slot] of [ch] on every lane. Nothing names it. */
static void le_mem_free_slot(le_engine* e, int32_t ch, int32_t slot) {
  le_hold_lose(e, ch, slot);
  le_own_free(e, ch, slot);
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    le_lane* ln = &e->tracks[ch].lanes[l];
    (void)le_heard_match(e, ch, l, slot, 0, LE_HEARD_FREE);
    le_free_audio_buffer(e, ln->pool[slot]);
    ln->pool[slot] = NULL;
    ln->pool_cap[slot] = 0;
  }
  le_mem_forget_slot(e, ch, slot);
}

/* Whether [ch] still holds a take nothing can bring back: it is EMPTY, its
 * history is gone, and its own buffer was not replaced since. */
static int le_mem_erased(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  return t->undo_count == 0 && t->redo_count == 0 && !e->empty_clean[ch] &&
         le_mem_at_rest(e, ch);
}

/* Gives that take back. Each lane that has a buffer gets a new one that no page
 * of is in memory yet. One without, where the take was kept at a rate of its
 * own (SEG-288), gets its buffer with the next take. */
static void le_mem_drop_erased(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  const int32_t live = load_i32(&t->lanes[0].a_live);
  le_own_free(e, ch, live);
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    le_lane* ln = &t->lanes[l];
    if (ln->pool[live] == NULL) continue;
    float* fresh = le_lane_take_zeroed_cap(e, ln);
    if (fresh == NULL) return; /* no address space: it keeps the old one */
    (void)le_heard_match(e, ch, l, live, 0, LE_HEARD_FREE);
    float* old = ln->pool[live];
    ln->pool[live] = fresh;
    ln->pool_cap[live] = e->max_loop_frames;
    le_free_audio_buffer(e, old);
  }
  le_mem_forget_slot(e, ch, live);
  e->empty_clean[ch] = 1;
}

/* Whether pool slot [slot] of [ch] has buffers that no loop, no step and no save
 * uses: it is left over from a step that is gone. */
static int le_mem_unused(le_engine* e, int32_t ch, int32_t slot) {
  le_track* t = &e->tracks[ch];
  int held = le_own_at(e, ch, slot) != NULL;
  for (int32_t l = 0; l < LE_MAX_LANES && !held; ++l) {
    held = t->lanes[l].pool[slot] != NULL;
  }
  return held && !le_mem_named(t, slot, 0, 0) && !le_hold_keeps(e, ch, slot);
}

/* What such a slot gives back, or -1 when [slot] is none or a performance still
 * writes it. */
static int64_t le_mem_left_over(le_engine* e, int32_t ch, int32_t slot) {
  if (!le_mem_unused(e, ch, slot) || le_image_keeps(e, ch, slot) > 0) return -1;
  return le_mem_slot_bytes(e, ch, slot,
                           load_i32(&e->tracks[ch].lanes[0].a_len)) +
         le_mem_image_bytes(e, ch, slot, 0);
}

/* What comes back once a performance has written its files: what only they still
 * need, in a slot or without one. */
static int64_t le_mem_files_give_back(le_engine* e) {
  int64_t bytes = le_image_gives_back(e);
  if (++e->mem_plans == 0) e->mem_plans = 1;
  for (const le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    bytes += le_mem_own_bytes(y->own, e->mem_plans);
  }
  for (int32_t c = 0; c < e->track_count; ++c) {
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      const int32_t frames = le_image_keeps(e, c, s);
      if (frames == 0 || !le_mem_unused(e, c, s)) continue;
      bytes += le_mem_slot_bytes(e, c, s, frames) +
               le_mem_image_bytes(e, c, s, e->mem_plans);
    }
  }
  return bytes;
}

/* Frees what no loop and no step uses, until [bytes] fit: the takes nothing can
 * bring back, then the buffers left over from steps that are gone. [left] is
 * what le_mem_free says; returns what it is afterwards. */
static int64_t le_mem_sweep(le_engine* e, int64_t bytes, int64_t left) {
  if (!le_mem_quiet(e)) return left;
  int erased = le_hold_give_up(e);
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (le_mem_track_busy(e, c) || !le_mem_erased(e, c)) continue;
    le_mem_drop_erased(e, c);
    erased = 1;
  }
  if (erased) left = le_mem_free(e); /* nothing says how long they were */
  int freed = 0;
  for (int32_t c = 0; c < e->track_count && left < bytes; ++c) {
    if (le_mem_track_busy(e, c)) continue;
    for (int32_t s = 0; s < LE_POOL_SLOTS && left < bytes; ++s) {
      const int64_t gain = le_mem_left_over(e, c, s);
      if (gain < 0 || !le_block_over(e, e->slot_ticket[c][s])) continue;
      left += gain;
      le_mem_free_slot(e, c, s);
      freed = 1;
    }
  }
  if (!freed || left >= bytes) return left;
  /* Nor how far a buffer as long as the longest take was filled, once its
   * track is EMPTY: that one was counted as nothing. */
  const int64_t now = le_mem_free(e);
  return now > left ? now : left;
}

int32_t le_engine_release_loops(le_engine* engine) {
  if (engine == NULL) return LE_ERR_INVALID;
  le_engine_drain_events(engine); /* what waits would keep it from ever ending */
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    if (load_i32(&t->a_state) != LE_TRACK_EMPTY ||
        load_i32(&t->lanes[0].a_len) > 0 ||
        t->undo_count + t->redo_count > 0) {
      return LE_ERR_INVALID;
    }
  }
  if (!le_mem_quiet(engine)) return LE_ERR_NOT_READY;
  /* What a performance still writes of them goes when it is written. */
  int32_t rc = engine->perf.images != NULL ? LE_ERR_NOT_READY : LE_OK;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    if (le_mem_track_busy(engine, c) || !le_mem_at_rest(engine, c)) {
      rc = LE_ERR_NOT_READY;
      continue;
    }
    if (le_mem_erased(engine, c)) le_mem_drop_erased(engine, c);
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      if (le_mem_left_over(engine, c, s) < 0) continue;
      /* A save that still reads a step keeps it until it is done. */
      if (t->held[s] == 0 &&
          le_block_over(engine, engine->slot_ticket[c][s])) {
        le_mem_free_slot(engine, c, s);
      } else {
        rc = LE_ERR_NOT_READY;
      }
    }
  }
  return rc;
}

/* How long the image of pool slot [slot] of [t] is, as far as its loop and its
 * steps say: 0 where neither uses it, and a buffer as long as the longest take
 * then counts as nothing, since it may well be empty. */
static int32_t le_mem_slot_len(le_track* t, int32_t slot) {
  if (!le_mem_named(t, slot, 0, 0)) return 0;
  int32_t len = 0;
  if (slot == load_i32(&t->lanes[0].a_live)) {
    len = load_i32(&t->lanes[0].a_len);
    if (t->empty_len > len) len = t->empty_len;
  }
  for (int32_t i = 0; i < t->undo_count; ++i) {
    const le_hist_entry* h = &t->undo_stack[i];
    if (h->slot == slot && h->len > len) len = h->len;
  }
  for (int32_t i = 0; i < t->redo_count; ++i) {
    const le_hist_entry* h = &t->redo_stack[i];
    if (h->slot == slot && h->len > len) len = h->len;
  }
  return len > 0 ? len : load_i32(&t->lanes[0].a_len); /* a layer has none */
}

int64_t le_engine_session_room(le_engine* engine, int32_t loops) {
  if (engine == NULL) return 0;
  le_engine_drain_events(engine);
  le_instruments_collect(engine);
  int64_t room = le_mem_free(engine);
  if (room == INT64_MAX) return room;
  /* Read again: what the sweep returns is what it expected to free. */
  (void)le_mem_sweep(engine, INT64_MAX, room);
  room = le_mem_free(engine);
  if (++engine->mem_plans == 0) engine->mem_plans = 1;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      room += le_mem_slot_bytes(engine, c, s, le_mem_slot_len(t, s)) +
              le_mem_image_bytes(engine, c, s, engine->mem_plans);
    }
  }
  return loops ? room + LE_MEM_RESERVE_BYTES / 2 : room;
}

/* ---- the plan ---- */

typedef struct le_mem_plan {
  uint32_t id;                   /* never 0 */
  int32_t undo[LE_MAX_TRACKS];   /* steps to drop from the bottom of Undo */
  int32_t redo[LE_MAX_TRACKS];   /* and from the far end of Redo */
  int32_t opened[LE_MAX_TRACKS]; /* Undo steps that came with a session */
  int32_t newest;                /* seq of the newest step of all tracks */
  uint32_t busy;                 /* tracks that keep theirs for now */
  int waits;                     /* a step was passed over that may go later */
  int later;                     /* counts one that cannot go yet as well */
  int32_t steps;
  int64_t bytes;                 /* what the plan gives back */
} le_mem_plan;

static void le_mem_plan_begin(le_engine* e, le_mem_plan* p) {
  if (++e->mem_plans == 0) e->mem_plans = 1;
  *p = (le_mem_plan){.id = e->mem_plans};
  for (int32_t c = 0; c < e->track_count; ++c) {
    const le_track* t = &e->tracks[c];
    if (le_mem_track_busy(e, c)) {
      p->busy |= 1u << c;
      if (t->undo_count + t->redo_count > 0) p->waits = 1;
    }
    while (p->opened[c] < t->undo_count &&
           t->undo_stack[p->opened[c]].seq <= e->opened_seq) {
      ++p->opened[c];
    }
    if (t->undo_count > 0 &&
        t->undo_stack[t->undo_count - 1].seq > p->newest) {
      p->newest = t->undo_stack[t->undo_count - 1].seq;
    }
  }
}

/* How many Redo steps, from the far end, need one of the first [undo] Undo
 * steps. Only a Peel does: its Redo takes the top overdub off again. So this
 * redoes them in order without the dropped steps, and ends where a Peel finds
 * no overdub. */
static int32_t le_mem_redo_lost(const le_track* t, int32_t undo) {
  int32_t kinds[2 * LE_POOL_SLOTS];
  int32_t n = 0;
  for (int32_t i = undo; i < t->undo_count; ++i) {
    kinds[n++] = t->undo_stack[i].kind;
  }
  for (int32_t i = t->redo_count - 1; i >= 0; --i) {
    const int32_t kind = t->redo_stack[i].kind;
    if (kind != LE_HIST_PEEL) {
      kinds[n++] = kind;
      continue;
    }
    int32_t at = n - 1; /* as le_peel_target finds it */
    while (at >= 0 && kinds[at] == LE_HIST_PEEL) --at;
    if (at < 0 || kinds[at] != LE_HIST_LAYER) return i + 1;
    memmove(&kinds[at], &kinds[at + 1], (size_t)(n - at - 1) * sizeof(int32_t));
    kinds[n - 1] = LE_HIST_PEEL;
  }
  return 0;
}

/* Whether a step on pool slot [slot] can go now: the callback is through with
 * the slot, and with an EMPTY track's own buffer if it is that one, and so is
 * the file that is written of it: until then it would give nothing back. */
static int le_mem_can_go(le_engine* e, int32_t ch, int32_t slot) {
  le_track* t = &e->tracks[ch];
  if (slot < 0) return 1; /* a Peel on Redo names none */
  if (!le_block_over(e, e->slot_ticket[ch][slot])) return 0;
  if (le_image_keeps(e, ch, slot) > 0) return 0;
  return slot != load_i32(&t->lanes[0].a_live) ||
         load_i32(&t->a_state) != LE_TRACK_EMPTY || le_mem_at_rest(e, ch);
}

/* What step [h] of [ch] gives back, once the plan has counted it. */
static int64_t le_mem_gain(le_engine* e, const le_mem_plan* p, int32_t ch,
                           const le_hist_entry* h) {
  le_track* t = &e->tracks[ch];
  if (h->slot < 0) return 0;
  if (h->slot == load_i32(&t->lanes[0].a_live)) {
    /* The loop itself, or an EMPTY track's take: that one is given back when
     * no step can bring it back any more. */
    if (load_i32(&t->a_state) != LE_TRACK_EMPTY ||
        p->undo[ch] < t->undo_count || p->redo[ch] < t->redo_count) {
      return 0;
    }
  } else if (le_mem_named(t, h->slot, p->undo[ch], p->redo[ch]) ||
             le_hold_keeps(e, ch, h->slot)) {
    return 0;
  }
  int32_t len = h->len;
  if (len <= 0) len = load_i32(&t->lanes[0].a_len);
  if (len <= 0) len = t->empty_len;
  if (len <= 0 && t->undo_count > 0) len = t->undo_stack[t->undo_count - 1].len;
  return le_mem_slot_bytes(e, ch, h->slot, len) +
         le_mem_image_bytes(e, ch, h->slot, p->id);
}

/* Moves [ch]'s share of the plan to [undo] and [redo] steps, with every Redo
 * step that needs one of them. Returns 0, and changes nothing, when one of the
 * steps cannot go now. */
static int le_mem_plan_add(le_engine* e, le_mem_plan* p, int32_t ch,
                           int32_t undo, int32_t redo) {
  const le_track* t = &e->tracks[ch];
  if (undo > p->undo[ch]) {
    const int32_t lost = le_mem_redo_lost(t, undo);
    if (lost > redo) redo = lost;
  }
  if (e->mem_copying != 0 &&
      ((undo > p->undo[ch] && undo >= t->undo_count) ||
       (redo > p->redo[ch] && redo >= t->redo_count))) {
    return 0; /* le_mem_ask_copy: the step reached next stays */
  }
  for (int32_t i = p->undo[ch]; i < undo; ++i) {
    if (!p->later && !le_mem_can_go(e, ch, t->undo_stack[i].slot)) {
      p->waits = 1;
      return 0;
    }
  }
  for (int32_t i = p->redo[ch]; i < redo; ++i) {
    if (!p->later && !le_mem_can_go(e, ch, t->redo_stack[i].slot)) {
      p->waits = 1;
      return 0;
    }
  }
  while (p->undo[ch] < undo) {
    const le_hist_entry* h = &t->undo_stack[p->undo[ch]++];
    p->bytes += le_mem_gain(e, p, ch, h);
    ++p->steps;
  }
  while (p->redo[ch] < redo) {
    const le_hist_entry* h = &t->redo_stack[p->redo[ch]++];
    p->bytes += le_mem_gain(e, p, ch, h);
    ++p->steps;
  }
  return 1;
}

/* Whether the next step of track [a] goes before the next one of [b]: the
 * older edit. The steps of an opened session are older than any made since,
 * and among them the track that has the most gives first, since a session
 * does not say in which order they were made. */
static int le_mem_older(const le_engine* e, const le_mem_plan* p, int32_t a,
                        int32_t b) {
  const int32_t na = p->opened[a] - p->undo[a];
  const int32_t nb = p->opened[b] - p->undo[b];
  if ((na > 0 || nb > 0) && na != nb) return na > nb;
  return e->tracks[a].undo_stack[p->undo[a]].seq <
         e->tracks[b].undo_stack[p->undo[b]].seq;
}

/* Plans the oldest Undo step of all tracks that can go now; the newest one
 * only with [newest]. Returns 0 when there is none. */
static int le_mem_plan_undo(le_engine* e, le_mem_plan* p, int newest) {
  uint32_t skip = p->busy;
  for (;;) {
    int32_t best = -1;
    for (int32_t c = 0; c < e->track_count; ++c) {
      const le_track* t = &e->tracks[c];
      if ((skip & (1u << c)) || p->undo[c] >= t->undo_count) continue;
      if (!newest && t->undo_stack[p->undo[c]].seq == p->newest) continue;
      if (best < 0 || le_mem_older(e, p, c, best)) best = c;
    }
    if (best < 0) return 0;
    if (le_mem_plan_add(e, p, best, p->undo[best] + 1, p->redo[best])) return 1;
    skip |= 1u << best;
  }
}

/* Plans the farthest Redo step of the track that has the most. */
static int le_mem_plan_redo(le_engine* e, le_mem_plan* p) {
  uint32_t skip = p->busy;
  for (;;) {
    int32_t best = -1;
    int32_t most = 0;
    for (int32_t c = 0; c < e->track_count; ++c) {
      const int32_t left = e->tracks[c].redo_count - p->redo[c];
      if ((skip & (1u << c)) || left <= most) continue;
      best = c;
      most = left;
    }
    if (best < 0) return 0;
    if (le_mem_plan_add(e, p, best, p->undo[best], p->redo[best] + 1)) return 1;
    skip |= 1u << best;
  }
}

/* Plans one more step. Returns 0 when nothing is left that may go. */
static int le_mem_plan_next(le_engine* e, le_mem_plan* p, int32_t ch,
                            le_mem_who who) {
  if (ch >= 0 && !(p->busy & (1u << ch)) &&
      p->redo[ch] < e->tracks[ch].redo_count &&
      le_mem_plan_add(e, p, ch, p->undo[ch], p->redo[ch] + 1)) {
    return 1;
  }
  return le_mem_plan_undo(e, p, 0) || le_mem_plan_redo(e, p) ||
         (who == LE_MEM_OVERDUB && le_mem_plan_undo(e, p, 1));
}

/* Plans steps until [bytes] fit beside the [left] that is free. Returns whether
 * they do. */
static int le_mem_plan_fit(le_engine* e, le_mem_plan* p, int32_t ch,
                           int64_t left, int64_t bytes, le_mem_who who) {
  while (left + p->bytes < bytes && le_mem_plan_next(e, p, ch, who)) {
  }
  return left + p->bytes >= bytes;
}

static void le_mem_carry_out(le_engine* e, const le_mem_plan* p) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    const int32_t undo = p->undo[c];
    const int32_t redo = p->redo[c];
    if (undo + redo == 0) continue;
    le_track* t = &e->tracks[c];
    int32_t slots[2 * LE_POOL_SLOTS];
    int32_t n = 0;
    for (int32_t i = 0; i < undo; ++i) slots[n++] = t->undo_stack[i].slot;
    for (int32_t i = 0; i < redo; ++i) slots[n++] = t->redo_stack[i].slot;
    le_undo_remove(t, 0, undo);
    t->redo_count -= redo;
    memmove(&t->redo_stack[0], &t->redo_stack[redo],
            (size_t)t->redo_count * sizeof(t->redo_stack[0]));
    if (t->redo_count == 0) t->empty_len = 0;
    le_publish_undo_depth(t);
    store_i32(&t->a_redo_depth, t->redo_count);
    le_track_drop_recoverable_if_dead(t);
    for (int32_t i = 0; i < n; ++i) {
      if (slots[i] >= 0 && !le_mem_named(t, slots[i], 0, 0)) {
        le_mem_free_slot(e, c, slots[i]);
      }
    }
    if (le_mem_erased(e, c)) le_mem_drop_erased(e, c);
    e->steps_dropped += (uint64_t)n;
  }
  /* A Bounce that lost one of its tracks. In the middle of an edit it waits for
   * the next drain, which every edit begins with. */
  if (e->mem_copying == 0) le_bounce_groups_settle(e);
}

int64_t le_mem_free_unused(le_engine* e, int64_t bytes) {
  const int64_t left = le_mem_free(e);
  return left >= bytes || le_mem_opening(e) ? left
                                            : le_mem_sweep(e, bytes, left);
}

int le_mem_make_room(le_engine* e, int32_t ch, int64_t bytes, le_mem_who who) {
  int64_t left = le_mem_free(e);
  if (left >= bytes) return 1;
  if (le_mem_opening(e)) return 0;
  left = le_mem_sweep(e, bytes, left);
  if (left >= bytes) return 1;
  le_mem_plan p;
  le_mem_plan_begin(e, &p);
  const int fits = le_mem_plan_fit(e, &p, ch, left, bytes, who);
  if (fits || who == LE_MEM_LOOK) le_mem_carry_out(e, &p);
  return fits;
}

/* le_mem_ask. With [would] no step goes: it is told how many bytes the steps
 * that would go give back. */
static int32_t le_mem_ask_or_see(le_engine* e, int32_t ch, int64_t bytes,
                                 int64_t keep, int64_t sounds, le_mem_who who,
                                 int64_t* would) {
  const int64_t whole = bytes + keep + sounds;
  int64_t left = le_mem_free(e);
  if (left == INT64_MAX || left >= whole) return LE_OK;
  if (le_mem_opening(e)) return LE_ERR_NOT_READY;
  const int quiet = le_mem_quiet(e);
  left = le_mem_sweep(e, whole, left);
  if (left >= whole) return LE_OK;
  le_mem_plan p;
  le_mem_plan_begin(e, &p);
  int fits = le_mem_plan_fit(e, &p, ch, left, bytes, who);
  /* What is left of the steps counts for the rest: it goes when it is needed.
   * The newest never goes for a sound, so who may take it does so now. */
  le_mem_plan all = p;
  if (fits && !le_mem_plan_fit(e, &all, ch, left, bytes + sounds, LE_MEM_LAP)) {
    fits = le_mem_plan_fit(e, &all, ch, left, bytes + sounds, who);
    p = all;
  }
  if (!fits || !le_mem_plan_fit(e, &all, ch, left, whole, LE_MEM_OVERDUB)) {
    return !quiet || p.waits || all.waits || le_mem_files_give_back(e) > 0
               ? LE_ERR_NOT_READY
               : LE_ERR_CAPACITY;
  }
  if (would != NULL) {
    *would = p.bytes;
  } else {
    le_mem_carry_out(e, &p);
  }
  return LE_OK;
}

int32_t le_mem_ask(le_engine* e, int32_t ch, int64_t bytes, int64_t keep,
                   int64_t sounds, le_mem_who who) {
  return le_mem_ask_or_see(e, ch, bytes, keep, sounds, who, NULL);
}

/* Whether [bytes] that do not fit yet, with [keep] beside them, will in a
 * moment: with the steps and the left-over buffers that a command, an edit under
 * way or a performance's files hold up. An Open lasts a moment itself, and what it gives back
 * cannot be told before it is done. */
static int le_mem_fits_later(le_engine* e, int64_t bytes, int64_t keep) {
  if (le_mem_opening(e)) return 1;
  int64_t left = le_mem_free(e) + le_mem_files_give_back(e);
  int64_t steps = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      const int64_t gain = le_mem_left_over(e, c, s);
      if (gain > 0) left += gain;
    }
    /* So do the spare laps of an overdub that is ending (SEG-343). The lap on
     * its way out becomes a step: it can only go for the next overdub. */
    le_track* t = &e->tracks[c];
    const int32_t st = load_i32(&t->a_state);
    if ((st != LE_TRACK_PLAYING && st != LE_TRACK_STOPPED) ||
        le_mem_start_waits(e, c) || t->length_pending ||
        t->bounce_inflight != NULL) {
      continue;
    }
    int32_t leaving = load_i32(&t->a_layer_in_flight) != 0;
    for (int32_t k = 0; k < t->outstanding_count; ++k) {
      const int32_t slot = t->outstanding_slots[k];
      if (slot + 1 == t->ahead_slot) continue;
      const int64_t lap =
          le_mem_slot_bytes(e, c, slot, load_i32(&t->lanes[0].a_len));
      if (leaving) {
        steps += lap;
      } else {
        left += lap;
      }
      leaving = 0;
    }
  }
  le_mem_plan p;
  le_mem_plan_begin(e, &p);
  p.later = 1;
  p.busy = 0;
  return le_mem_plan_fit(e, &p, -1, left, bytes, LE_MEM_LAP) &&
         le_mem_plan_fit(e, &p, -1, left + steps, bytes + keep, LE_MEM_OVERDUB);
}

static int le_mem_sound(le_engine* e, int64_t bytes, int64_t keep,
                        int64_t* would) {
  /* The copies hold more than the reserve can lend until they are gone. The last
   * line would refuse it, but only after steps had gone for it. */
  if (le_own_copy_lent(e) > LE_MEM_RESERVE_BYTES / 2 && le_mem_free(e) < bytes) {
    return 0;
  }
  const int fits = le_mem_ask_or_see(e, -1, bytes, keep, 0, LE_MEM_LAP,
                                     would) == LE_OK ||
                   le_mem_fits_later(e, bytes, keep);
  /* it is written at once, and a converted copy takes a few blocks to go */
  return fits && le_mem_free(e) - le_own_copy_lent(e) >=
                     bytes - LE_MEM_RESERVE_BYTES / 2 -
                         (would != NULL ? *would : 0);
}

int le_mem_ask_sound(le_engine* e, int64_t bytes, int64_t keep) {
  return le_mem_sound(e, bytes, keep, NULL);
}

int le_mem_sound_fits(le_engine* e, int64_t bytes, int64_t keep) {
  int64_t would = 0;
  return le_mem_sound(e, bytes, keep, &would);
}

int32_t le_mem_ask_copy(le_engine* e, int32_t ch, int64_t bytes) {
  e->mem_copying = ch + 1;
  const int32_t rc = le_mem_ask(e, ch, bytes, 0, 0, LE_MEM_LAP);
  e->mem_copying = 0;
  return rc;
}

void le_mem_look(le_engine* e) {
  le_mem_answer(e);
  int capturing = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t st = atomic_load_explicit(&t->a_state, memory_order_acquire);
    if (st != LE_TRACK_EMPTY || load_i32(&t->lanes[0].a_len) > 0) {
      e->empty_ticket[c] = 0;
      e->empty_clean[c] = 0;
    } else if (e->empty_ticket[c] == 0 && !le_mem_start_waits(e, c)) {
      e->empty_ticket[c] = le_block_ticket(e);
    }
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
        load_i32(&t->a_layer_in_flight)) {
      capturing = 1;
    }
  }
  const uint64_t now = atomic_load_explicit(&e->a_frames, memory_order_relaxed);
  if (!capturing || now - e->mem_looked_at < (uint64_t)e->sample_rate / 4) {
    return;
  }
  e->mem_looked_at = now;
  (void)le_mem_make_room(e, -1, 0, LE_MEM_LOOK);
}
