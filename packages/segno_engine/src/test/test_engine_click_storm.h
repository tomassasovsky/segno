/* Trying to break the click and the tempo lock (SEG-318): odd and random
 * presses in every looper mode, with a check on every frame.
 *
 * A session is a script: presses and waits, separated by spaces. The check
 * works out from the loop and the tempo that was set where every click
 * belongs, and never asks the engine's own schedule. What it holds to:
 *
 * - A click begins on every beat it should be heard on, and nowhere else,
 *   with the downbeat's pitch on a downbeat.
 * - The tempo that was set changes only when a tempo is set.
 * - A beat keeps its length for as long as the tempo stays.
 * - No press moves the beat while the loop plays, and the loop's clock
 *   never jumps.
 * - A take that waited for the bar, the beat or the loop starts on it.
 * - With a tempo set, a take that makes a loop makes it whole beats long,
 *   however it closes. Undo gives back the length it was closed at.
 *
 * A failure prints its script. Run that alone with SEGNO_STORM_SCRIPT, and
 * more with SEGNO_STORM_SESSIONS, the random sessions per mode; it also runs
 * every written sequence at all three tempos instead of one.
 *
 * Included by test_engine_core.c, after test_engine_click_lock.h. */

typedef struct {
  char key;
  const char* press;
} cks_name;

/* The presses. A digit after one is its track, or its value. */
static const cks_name cks_names[] = {
    {'R', "Record <track>"},     {'S', "Stop <track>"},
    {'P', "Play <track>"},       {'U', "Undo <track>"},
    {'Y', "Redo <track>"},       {'C', "Clear <track>"},
    {'Z', "Clear <track>, which Undo returns"},
    {'D', "Double <track>"},     {'H', "Keep the first half of <track>"},
    {'L', "Keep the last half of <track>"},
    {'M', "Mute or unmute <track>"},
    {'V', "Reverse <track>"},    {'A', "Once on or off, <track>"},
    {'E', "Make <track> the primary"},
    {'B', "Fade <track>"},       {'J', "End the take on <track>"},
    {'I', "Cancel what waits on <track>"},
    {'T', "Tempo <bpm>"},        {'t', "Tap"},
    {'n', "Clear the tempo"},    {'G', "Time signature <index>"},
    {'K', "Click mode <mode>"},  {'X', "Looper mode <mode>"},
    {'O', "Second press overdubs <0 or 1>"},
    {'W', "Recording starts on <timing>"},
    {'N', "Count-in <bars>"},    {'F', "Follow tempo <0 or 1>"},
    {'Q', "Bars and tempo <0 or 1>"},
    {'l', "Track length <bars>, on track 0"}};

#define CKS_TINY 100 /* a loop shorter than this is a slip of the test's */

typedef struct {
  int32_t mode, click, num, len, pos, beats, source;
  int counting, closing;
  float bpm;
  int32_t state[LE_MAX_TRACKS], own_len[LE_MAX_TRACKS], own_pos[LE_MAX_TRACKS];
  int timed[LE_MAX_TRACKS];
} cks_state;

typedef struct {
  le_engine* e;
  cks_state a, b; /* before and after the frame */
  char fail[200];
  char script[4096];
  long frame, clicks;
  int tiny;        /* a loop too short to be played came up */
  double beat_len; /* the shared loop's, 0 until it has a grid */
  float beat_bpm;  /* the tempo that length was read at */
  int regrid;      /* a mode change may count the loop again */
  long first_from; /* the frame the first take began, -1 with none */
  int ran;         /* a track ran on the frame before */
  long last_click; /* -1 when the count was not steady since */
  long any_click;
  int by_loop; /* the last beats of Free and Song came from a loop */
  long steady_from;
  int owed; /* frames left for a click that may come 2 ms late */
  int shown_wrong;
  int32_t timing;
  int muted;
  float bpm_was;   /* the tempo before the one that is set */
} cks_rig;

#define CKS_FAIL(r, ...)                                         \
  do {                                                           \
    if (!(r)->fail[0]) {                                         \
      snprintf((r)->fail, sizeof((r)->fail), __VA_ARGS__);       \
    }                                                            \
  } while (0)

static uint32_t cks_seed;

static int cks_rand(int n) {
  cks_seed ^= cks_seed << 13;
  cks_seed ^= cks_seed >> 17;
  cks_seed ^= cks_seed << 5;
  return (int)(cks_seed % (uint32_t)n);
}

/* Applies what was posted and reads the state it leaves. */
static void cks_read(cks_rig* r, cks_state* s, int apply) {
  le_engine* e = r->e;
  if (apply) le_engine_process(e, NULL, NULL, 0);
  s->mode = load_i32(&e->a_looper_mode);
  s->click = load_i32(&e->a_click_mode);
  s->num = load_i32(&e->a_ts_num);
  s->len = e->clock.length;
  s->pos = e->clock.position;
  s->beats = load_i32(&e->a_loop_beats);
  s->source = load_i32(&e->a_tempo_source);
  s->counting = e->count_in_total > 0;
  s->bpm = load_f32(&e->a_tempo_bpm_bits);
  s->closing = 0;
  for (int t = 0; t < e->track_count; ++t) {
    const le_track* tr = &e->tracks[t];
    s->state[t] = load_i32(&e->tracks[t].a_state);
    s->own_len[t] = tr->free_clock.length;
    s->own_pos[t] = tr->free_clock.position;
    s->timed[t] = le_track_timed(&e->tracks[t]);
    s->closing |= tr->xfade_capture > 0;
    const int32_t len = load_i32(&e->tracks[t].lanes[0].a_len);
    r->tiny |= len > 0 && len < CKS_TINY &&
               s->state[t] != LE_TRACK_RECORDING &&
               s->state[t] != LE_TRACK_EMPTY;
  }
  r->tiny |= s->len > 0 && s->len < CKS_TINY;
}

static int cks_own_clocks(const cks_state* s) {
  return s->mode == LE_LOOPER_MODE_FREE || s->mode == LE_LOOPER_MODE_SONG;
}

static int cks_captures(int32_t state) {
  return state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING;
}

static int cks_runs(const cks_rig* r, const cks_state* s) {
  for (int t = 0; t < r->e->track_count; ++t) {
    if (s->state[t] == LE_TRACK_PLAYING || cks_captures(s->state[t])) return 1;
  }
  return 0;
}

/* Whether the click mode wants the click heard. */
static int cks_heard(const cks_rig* r, const cks_state* s) {
  int captures = 0, records = 0, others = 0;
  for (int t = 0; t < r->e->track_count; ++t) {
    captures |= cks_captures(s->state[t]);
    records |= s->state[t] == LE_TRACK_RECORDING;
    others |= s->state[t] != LE_TRACK_RECORDING && s->state[t] != LE_TRACK_EMPTY;
  }
  switch (s->click) {
    case LE_CLICK_REC:
      return captures;
    case LE_CLICK_REC_FIRST:
      return s->len == 0 && records && !others;
    case LE_CLICK_PLAY_REC:
      return cks_runs(r, s);
    default:
      return 0;
  }
}

static int32_t cks_fpb(float bpm) {
  return (int32_t)llround(60.0 * CKL_SR / bpm);
}

static int32_t cks_whole_beats(int32_t len, float bpm) {
  const int32_t beats = (int32_t)llround((double)len * bpm / (60.0 * CKL_SR));
  return beats < 1 ? 1 : beats;
}

/* The click at [pos] of a loop divided into [beats]: 0, 1, or 2 on a
 * downbeat. Beat k begins at the first frame at or after k / beats. */
static int cks_beat(int32_t pos, int32_t len, int32_t beats, int32_t num) {
  const int64_t beat = (int64_t)pos * beats / len;
  if (pos > 0 && (int64_t)(pos - 1) * beats / len == beat) return 0;
  return beat % num == 0 ? 2 : 1;
}

/* The click [at] frames into beats of [fpb]. */
static int cks_count(int64_t at, int32_t fpb, int32_t num) {
  return at % fpb ? 0 : at / fpb % num ? 1 : 2;
}

static int cks_shared_beat(const cks_state* s, int32_t pos) {
  return s->beats > 0 ? cks_beat(pos, s->len, s->beats, s->num)
                      : cks_count(pos, cks_fpb(s->bpm), s->num);
}

/* The shared loop holds the nearest whole beats of the tempo when it is
 * made, and its beat keeps its length from then on. */
static void cks_check_grid(cks_rig* r, const char* when) {
  const cks_state* s = &r->a;
  if (cks_own_clocks(s) || s->len <= 0 || s->beats <= 0 ||
      s->source == LE_TEMPO_SOURCE_NONE ||
      s->source == LE_TEMPO_SOURCE_DERIVED) {
    r->beat_len = 0.0;
    return;
  }
  const double now = (double)s->len / s->beats;
  if (r->beat_len > 0.0 && !r->regrid) {
    const double want = r->beat_len * r->beat_bpm / s->bpm;
    if (fabs(now - want) > 1.0 + want / 200.0 &&
        s->beats != cks_whole_beats(s->len, s->bpm)) {
      CKS_FAIL(r, "%s: a beat of %.1f frames became %.1f (%d in %d)", when,
               want, now, s->beats, s->len);
    }
    if (s->bpm == r->beat_bpm && fabs(now - want) > 1.0 + want / 200.0) {
      CKS_FAIL(r, "%s: the beat changed from %.1f to %.1f frames at one tempo",
               when, want, now);
    }
  } else if (!r->regrid) {
    /* Either count when the loop is half a beat out. */
    if (s->beats != cks_whole_beats(s->len, s->bpm * 1.0001f) &&
        s->beats != cks_whole_beats(s->len, s->bpm * 0.9999f)) {
      CKS_FAIL(r, "%s: %d frames at %.0f BPM counted as %d beats", when, s->len,
               s->bpm, s->beats);
    }
  }
  r->regrid = 0;
  r->beat_len = now;
  r->beat_bpm = s->bpm;
}

/* A take that made a loop between [p] and [a] made it whole beats long. The
 * beat is chosen as the take is closed, which may be before a last change of
 * the tempo. */
static void cks_check_made(cks_rig* r, const cks_state* p, const char* when) {
  const cks_state* a = &r->b;
  if (a->bpm != p->bpm) r->bpm_was = p->bpm;
  if (p->source == LE_TEMPO_SOURCE_NONE || a->mode != p->mode ||
      !load_i32(&r->e->a_sync_tempo)) {
    return;
  }
  for (int t = 0; t < r->e->track_count; ++t) {
    const int own = cks_own_clocks(a);
    if (p->state[t] != LE_TRACK_RECORDING ||
        a->state[t] == LE_TRACK_RECORDING || a->state[t] == LE_TRACK_EMPTY ||
        (!own && p->len > 0) ||
        load_i32(&r->e->tracks[t].a_length_preset_bars) > 0) {
      continue;
    }
    const int32_t len = own ? a->own_len[t] : a->len;
    if (len + CKL_SR / 100 + cks_fpb(a->bpm) > r->e->max_loop_frames) continue;
    const float bpms[] = {a->bpm, r->bpm_was};
    double off = 1e9;
    for (int i = 0; i < 2; ++i) {
      if (!(bpms[i] > 0.0f)) continue;
      const double miss =
          fabs(len - cks_whole_beats(len, bpms[i]) * 60.0 * CKL_SR / bpms[i]);
      if (miss < off) off = miss;
    }
    if (off > 0.6) {
      CKS_FAIL(r, "%s: track %d made a loop of %d frames, %.1f off the beat",
               when, t, len, off);
    }
  }
}

/* The click over the shared loop. It may come up to 2 ms after its beat, as
 * a loop that closes after the mix does. */
static void cks_check_shared(cks_rig* r, int got) {
  const cks_state* s = &r->a;
  int want = cks_shared_beat(s, s->pos);
  for (int32_t back = 1; got && !want && back <= 2 && back <= s->pos; ++back) {
    want = cks_shared_beat(s, s->pos - back);
  }
  if (r->owed > 0) {
    if (got) {
      r->owed = 0;
    } else if (--r->owed == 0) {
      CKS_FAIL(r, "no click before %d of %d (%d beats)", s->pos, s->len,
               s->beats);
    }
  }
  if (want && !got) {
    /* The closing press's own beat has sounded, 10 ms before the loop top. */
    const int sounded = r->frame - r->any_click <= 14;
    if (!sounded && r->frame - r->steady_from >= 16) r->owed = 3;
    return;
  }
  if (got && !want) {
    CKS_FAIL(r, "a click off the beat, at %d of %d (%d beats)", s->pos, s->len,
             s->beats);
  } else if (got != want) {
    CKS_FAIL(r, "a downbeat and a beat swapped at %d of %d", s->pos, s->len);
  }
  r->clicks += got != 0;
}

/* The click over Free and Song: the beat of a loop that plays, and with none
 * a steady count. */
static void cks_check_own(cks_rig* r, int got) {
  const cks_state* s = &r->a;
  int playing = 0, want = 0, either = 0;
  for (int t = 0; t < r->e->track_count; ++t) {
    if ((s->state[t] != LE_TRACK_PLAYING &&
         s->state[t] != LE_TRACK_OVERDUBBING) ||
        s->own_len[t] <= 0 || !s->timed[t] || r->b.state[t] != s->state[t]) {
      continue;
    }
    ++playing;
    const int beat = cks_beat(s->own_pos[t], s->own_len[t],
                              cks_whole_beats(s->own_len[t], s->bpm), s->num);
    if (beat) want = beat;
    /* Either count when the loop is half a beat out. */
    either |= cks_whole_beats(s->own_len[t], s->bpm * 1.0001f) !=
              cks_whole_beats(s->own_len[t], s->bpm * 0.9999f);
  }
  const int32_t fpb = cks_fpb(s->bpm);
  if (playing && either) {
    r->by_loop = 1;
  } else if (playing) {
    if (got && !want && !s->closing) {
      CKS_FAIL(r, "a click on no playing loop's beat");
    }
    if (playing == 1 && !got && want && !s->closing) {
      CKS_FAIL(r, "no click on the beat of the only loop that plays");
    }
    r->by_loop = 1;
  } else if (r->last_click >= 0 && !r->by_loop) {
    /* A section that closes begins again 10 ms after the press. */
    const long gap = r->frame - r->last_click;
    if (got ? labs(gap - fpb) > 14 : gap > fpb + 14) {
      CKS_FAIL(r, "%ld frames between clicks, a beat is %d", gap, fpb);
    }
  }
  if (got && !playing) r->by_loop = 0;
  r->clicks += got != 0;
}

/* One frame, and every check on it. */
static void cks_frame(cks_rig* r) {
  le_engine* e = r->e;
  cks_state* a = &r->a;
  cks_state* b = &r->b;
  *a = *b; /* nothing was pressed since the last frame, or cks_press read it */
  if (r->tiny) return;
  const int got = ckl_frame(e);
  cks_read(r, b, 0);
  r->frame++;

  if (a->source != LE_TEMPO_SOURCE_NONE &&
      a->source != LE_TEMPO_SOURCE_DERIVED && a->bpm != b->bpm) {
    CKS_FAIL(r, "the tempo went from %.2f to %.2f by itself", a->bpm, b->bpm);
  }
  cks_check_made(r, a, "playing");
  cks_check_grid(r, "playing");
  const int runs = cks_runs(r, a);
  const int shared = !cks_own_clocks(a) && a->len > 0;
  if (shared && a->len == b->len && runs && cks_runs(r, b) &&
      b->pos != (a->pos + 1) % a->len) {
    CKS_FAIL(r, "the clock jumped from %d to %d of %d", a->pos, b->pos, a->len);
  }

  const int heard = cks_heard(r, a);
  const int counting = a->counting || b->counting;
  if (got && !counting && !heard && !cks_heard(r, b)) {
    CKS_FAIL(r, "a click while click mode %d is silent", a->click);
  }
  const int steady = heard && cks_heard(r, b) && !counting &&
                     a->len == b->len && a->beats == b->beats && a->bpm > 0.0f;

  int records = -1, others = 0;
  for (int t = 0; t < e->track_count; ++t) {
    if (a->state[t] == LE_TRACK_RECORDING) {
      records = t;
    } else if (a->state[t] != LE_TRACK_EMPTY) {
      others = 1;
    }
  }
  if (records < 0 || a->len > 0 || others) {
    r->first_from = -1;
  } else if (r->first_from < 0 && !r->ran) {
    r->first_from = r->frame - 1;
  }
  r->ran = runs || others;

  if (!steady) r->steady_from = r->frame;
  if (steady && shared) {
    cks_check_shared(r, got);
  } else {
    r->owed = 0;
  }
  if (steady && r->first_from >= 0 && !a->closing && !b->closing &&
      b->state[records] == a->state[records]) {
    const long at = r->frame - 1 - r->first_from;
    if (got != cks_count(at, cks_fpb(a->bpm), a->num)) {
      CKS_FAIL(r, "frame %ld of the first take: click %d", at, got);
    }
    r->clicks += got != 0;
  }
  if (steady && cks_own_clocks(a) && others) {
    cks_check_own(r, got);
  }
  if (got) r->any_click = r->frame;
  if (!steady || !cks_own_clocks(a)) {
    r->last_click = got ? r->frame : -1;
    r->by_loop = 0;
  } else if (got) {
    r->last_click = r->frame;
  }

  if (shared && a->len == b->len && a->beats > 0 && !counting) {
    /* 0 at once, 1 loop, 2 bar, 4 quarter. A wait of 0 is a section's. */
    const int32_t unit = r->timing <= 1   ? a->beats
                         : r->timing == 2 ? a->num
                         : r->timing == 4 ? 1
                                          : 0;
    for (int t = 0; unit > 0 && a->num < 6 && t < e->track_count; ++t) {
      if (a->state[t] != LE_TRACK_EMPTY || b->state[t] != LE_TRACK_RECORDING) {
        continue;
      }
      const double at = (double)a->pos * a->beats / a->len;
      const double slack = 3.0 * a->beats / a->len;
      double off = fmod(at, unit);
      if (off > unit / 2.0) off = unit - off;
      if (off > slack && a->beats - at > slack) {
        CKS_FAIL(r, "a take waited (%d) and began at %d of %d (%d beats)",
                 r->timing, a->pos, a->len, a->beats);
      }
    }
  }

  if (r->frame % 16 == 0) {
    le_snapshot s;
    le_engine_get_snapshot(e, &s);
    if (shared && a->beats > 0 && a->beats == b->beats && a->len == b->len &&
        runs && cks_runs(r, b) && !counting) {
      const int64_t beat = (int64_t)a->pos * a->beats / a->len % a->num;
      r->shown_wrong = s.current_beat == beat ? 0 : r->shown_wrong + 16;
      /* A count-in's last beat stays up until the loop's next. */
      if (r->shown_wrong > a->len / a->beats * 3 / 2 + 32) {
        CKS_FAIL(r, "beat %d is shown at %d of %d (%d beats)", s.current_beat,
                 a->pos, a->len, a->beats);
      }
    } else {
      r->shown_wrong = 0;
    }
  }
}

static void cks_wait(cks_rig* r, int32_t frames) {
  for (int32_t i = 0; i < frames && !r->fail[0] && !r->tiny; ++i) cks_frame(r);
}

/* How far into its beat the shared loop is, in frames, or -1. */
static double cks_phase(const cks_state* s) {
  if (cks_own_clocks(s) || s->len <= 0 || s->beats <= 0) return -1.0;
  return fmod((double)s->pos * s->beats / s->len, 1.0) * s->len / s->beats;
}

static int32_t cks_do(cks_rig* r, char key, int32_t v) {
  static const int32_t signatures[][2] = {{4, 4}, {3, 4}, {7, 8}, {5, 4},
                                          {2, 4}, {6, 8}, {15, 8}};
  le_engine* e = r->e;
  uint64_t id = 0;
  switch (key) {
    case 'R': return le_engine_record(e, v);
    case 'S': return le_engine_stop_track(e, v);
    case 'P': return le_engine_play(e, v);
    case 'U': return le_engine_undo(e, v);
    case 'Y': return le_engine_redo(e, v);
    case 'C': return le_engine_clear(e, v);
    case 'Z': return le_engine_clear_undoable(e, v);
    case 'D': return le_engine_edit_length(e, v, LE_LENGTH_DOUBLE, &id);
    case 'H': return le_engine_edit_length(e, v, LE_LENGTH_FIRST_HALF, &id);
    case 'L': return le_engine_edit_length(e, v, LE_LENGTH_LAST_HALF, &id);
    case 'M':
      r->muted ^= 1 << v;
      return le_engine_set_track_mute(e, v, r->muted >> v & 1);
    case 'V': return le_engine_toggle_reverse(e, v, &id);
    case 'A': return le_engine_set_one_shot(e, v, (int32_t)(r->frame & 1));
    case 'E': return le_engine_crown_primary(e, v);
    case 'B': return le_engine_toggle_fade(e, v, 0.3f, &id);
    case 'J': return le_engine_finalize_take(e, v);
    case 'I': return le_engine_cancel_arm(e, v);
    case 'T': return le_engine_set_tempo(e, (float)v);
    case 't': return le_engine_tap_tempo(e);
    case 'n': return le_engine_clear_tempo(e);
    case 'G':
      return le_engine_set_time_signature(e, signatures[v % 7][0],
                                          signatures[v % 7][1]);
    case 'K': return le_engine_set_click_mode(e, v);
    case 'X': return le_engine_set_looper_mode(e, v);
    case 'O': return le_engine_set_rec_dub(e, v);
    case 'N':
      return le_engine_set_record_start(e, v, 0, LE_RECORD_START_COUNT_IN);
    case 'F': return le_engine_set_follow_tempo(e, -1, v, &id);
    case 'Q': return le_engine_set_sync_tempo(e, v);
    case 'l': return le_engine_set_track_length_preset(e, 0, v);
    case 'W': {
      le_record_timing_settings timing;
      memset(&timing, 0, sizeof(timing));
      timing.default_timing = v;
      timing.remembered_division = v > 0 ? v - 1 : 0;
      timing.edit_mask = 0x1ffu;
      for (int t = 0; t < LE_MAX_TRACKS; ++t) timing.track_timing[t] = -1;
      const int32_t rc = le_engine_set_record_timing_settings(e, &timing);
      if (rc == LE_OK) r->timing = v;
      return rc;
    }
    default: CHECK(0 && "unknown press"); return LE_ERR_INVALID;
  }
}

/* One press, and what it must not have moved. */
static int32_t cks_press(cks_rig* r, char key, int32_t v) {
  cks_state p;
  cks_read(r, &p, 1);
  if (key == 'X') r->regrid = 1;
  const int32_t rc = cks_do(r, key, v);
  cks_state* a = &r->a;
  cks_read(r, a, 1);
  r->b = *a;
  if (r->tiny) return rc;
  char name[8];
  snprintf(name, sizeof(name), "%c%d", key, (int)v % 1000);
  if (p.source != LE_TEMPO_SOURCE_NONE && p.source != LE_TEMPO_SOURCE_DERIVED &&
      strchr("Ttn", key) == NULL && a->bpm != p.bpm) {
    CKS_FAIL(r, "%s changed the tempo from %.2f to %.2f", name, p.bpm, a->bpm);
  }
  if (key != 'G' && a->num != p.num) {
    CKS_FAIL(r, "%s changed the time signature", name);
  }
  cks_check_made(r, &p, name);
  /* Between a closed take's two lengths, whose beats are as many. */
  const int undone = strchr("UY", key) != NULL && a->len != p.len &&
                     a->beats == p.beats;
  if (undone) r->beat_len = 0.0;
  cks_check_grid(r, name);
  /* Clear ends the loop, and these three make another grid. */
  if (strchr("CZXGnQ", key) == NULL && !undone && cks_runs(r, &p) && cks_runs(r, a)) {
    const double from = cks_phase(&p), to = cks_phase(a);
    if (from >= 0.0 && to >= 0.0) {
      const double beat = (double)a->len / a->beats;
      double off = fabs(from * p.beats / p.len - to * a->beats / a->len);
      if (off > 0.5) off = 1.0 - off;
      if (off * beat > 2.5) {
        CKS_FAIL(r, "%s moved the beat by %.0f frames (%d of %d to %d of %d)",
                 name, off * beat, p.pos, p.len, a->pos, a->len);
      }
    }
  }
  return rc;
}

static void cks_begin(cks_rig* r, int32_t mode, int32_t click, float bpm) {
  memset(r, 0, sizeof(*r));
  r->first_from = r->last_click = -1;
  r->any_click = -100;
  r->e = ckl_rig(mode, click, bpm);
  cks_read(r, &r->a, 1);
  r->b = r->a;
}

/* Runs [script]: a press is a letter of cks_names and a number, "8b" waits 8
 * beats, "8.5b" eight and a half, and "250" 250 frames (1 kHz). */
static void cks_play(cks_rig* r, const char* script) {
  const char* c = script;
  while (*c && !r->fail[0] && !r->tiny) {
    if (*c == ' ') {
      ++c;
      continue;
    }
    if ((*c >= '0' && *c <= '9') || *c == '.') {
      char* end;
      double n = strtod(c, &end);
      if (*end == 'b') {
        n *= 60.0 * CKL_SR / (r->a.bpm > 0.0f ? r->a.bpm : 120.0f);
        ++end;
      }
      cks_wait(r, (int32_t)llround(n));
      c = end;
      continue;
    }
    const char key = *c++;
    int32_t v = 0;
    while (*c >= '0' && *c <= '9') v = v * 10 + (*c++ - '0');
    cks_press(r, key, v);
  }
}

/* Ends the session. Returns whether it held, having said why not. */
static int cks_end(cks_rig* r, const char* name, const char* script) {
  if (r->fail[0]) printf("  %s: %s\n    %s\n", name, r->fail, script);
  le_engine_destroy(r->e);
  return !r->fail[0];
}

/* ---- odd sessions, written by hand ---- */

/* Each runs in every mode. The tempo, the signature and the click (Recording
 * or Always) go round with the sequence and the mode. */
static const char* const cks_scripts[] = {
    /* The reported one, and its neighbours. */
    "R0 7b R0 2.4b R1 7b R1 9b",
    "R0 5b R0 .5b R1 3b R1 .3b R2 2b R2 .7b R3 6b R3 12b",
    "R0 1b R0 .5b R1 6b R1 5b",
    "R0 11b R0 1.01b R1 .99b R1 14b",
    /* Closed half a beat out, where the count could go either way. */
    "R0 7.5b R0 3.3b R1 8b R1 16b",
    "R0 2.49b R0 1b R1 5b R1 7b",
    /* Every track, one press after another. */
    "R0 6b R0 1b R1 137 R2 137 R3 137 R4 5b R1 137 R2 137 R3 137 R4 12b",
    /* Record hammered on one track. */
    "R0 7b R0 1b R1 180 R1 180 R1 180 R1 180 R1 180 R1 180 R1 9b",
    /* Overdubs that begin and end off the beat. */
    "R0 7b R0 .4b R0 1.3b R0 .4b R0 2.1b R0 .2b R0 8b",
    "O1 R0 7b R0 8.3b R0 .6b R0 3b R0 9b",
    /* The loop taken away and brought back while a take records over it. */
    "R0 7b R0 2.3b U0 1.7b Y0 9b",
    "R0 7b R0 2.3b Z0 1.7b U0 9b",
    "R0 7b R0 2.3b R1 1.2b Z0 1.6b U0 9b R1 8b",
    "R0 6b R0 1b R1 2.5b R1 1b U1 .3b U0 1b Y0 .3b Y1 9b",
    "R0 6b R0 1.3b R1 2.5b C0 2.2b R1 9b R0 4b R0 9b",
    /* Its length changed off the beat. */
    "R0 6b R0 1.6b D0 5b H0 5b L0 5b D0 .1b D0 9b",
    "R0 7b R0 2.6b D0 8.3b H0 5b R1 7b R1 9b",
    "R0 6b R0 4.4b L0 2.2b U0 3.3b Y0 1.1b U0 8b R1 6b R1 7b",
    /* The click switched on and off between beats. */
    "R0 7b R0 .5b K0 .7b K3 .7b K0 .7b K3 .6b K1 .5b R1 2b R1 K3 9b",
    "K0 R0 5b R0 .5b K3 1b K2 1b K3 .1b K1 .1b K3 8b",
    /* Everything stopped, and started again off the beat. */
    "R0 7b R0 1.6b S0 .77b P0 8b S0 .1b P0 .1b S0 .1b P0 9b",
    "R0 7b R0 1b R1 7b R1 8b S0 .3b S1 1.3b P1 .3b P0 11b",
    /* The tempo pressed on while it is locked. */
    "R0 7b R0 1.3b T90 .4b t .4b t .4b t 1b G1 1b n0 1b R1 7b R1 9b",
    "R0 2b T200 1.2b t .3b t .3b t G1 n0 4b R0 9b R1 5b R1 9b",
    /* The tempo changed where it follows. */
    "F1 R0 7b R0 1.3b T90 7b T140 2.3b T139 .3b T141 9b",
    "F1 R0 6b R0 2.6b D0 1b T77 5b H0 9b R1 6b R1 9b",
    "F1 R0 7b R0 2.6b t .8b t 9b t 1.3b t 9b",
    /* Cleared and set anew. */
    "R0 7b R0 2b C0 1b T97 R0 5b R0 2.2b R1 5b R1 9b",
    "R0 7b R0 2b C0 n0 T131 G1 R0 10b R0 2.2b R1 5b R1 9b",
    /* Count-ins, over nothing and over a loop. */
    "N1 R0 13b R0 1.3b R1 9b R1 9b",
    "N2 R0 3.3b I0 1b R0 15b R0 5.2b R1 2.1b R2 12b R1 .2b R2 9b",
    /* Takes that wait for the loop, the bar and the beat. */
    "W1 R0 7b R0 1.3b R1 11b R1 12b",
    "W2 R0 9b R0 1.3b R1 11b R1 12b R2 .5b I2 3b R2 9b R2 9b",
    "W4 R0 7b R0 1.3b R1 3.3b R1 5b R2 .4b R2 .4b R2 9b",
    /* Fixed lengths. */
    "l1 R0 11b R1 5b R1 7b",
    "l2 R0 3.3b R0 11b R1 5b R1 7b",
    /* The mode changed under the loops. */
    "R0 7b R0 2.3b S0 X1 1b P0 9b S0 X4 P0 9b S0 X0 P0 9b",
    "R0 6b R0 1b R1 6b R1 7b S0 S1 X3 P0 P1 8b S0 S1 X2 P1 8b",
    /* The rest of the pedals, pressed off the beat. */
    "R0 7b R0 1.3b M0 1.4b M0 .3b V0 5b V0 5b A0 9b A0 P0 9b B0 3b B0 9b",
    "R0 7b R0 1b R1 7b R1 9b E1 1.3b E0 1.3b E1 2b S0 3b C0 9b",
    /* No tempo until the take is under way (SEG-318): the beat is the
     * take's, and stays there when the loop closes. */
    "n0 R0 430 T120 6.3b R0 9b R1 5b R1 9b",
    "n0 R0 1310 T97 7b R0 9b R1 5b R1 9b",
    "n0 R0 700 t 450 t 7b R0 9b",
    /* A tempo set or tapped between Undo and Redo: the loop that comes back
     * is counted at the new one. */
    "R0 7b R0 2.3b U0 1b T151 1b Y0 9b R1 5b R1 9b",
    "R0 7b R0 2.3b U0 1b t 397 t 1b Y0 9b R1 5b R1 9b",
    "n0 R0 2000 R0 900 U0 300 t 397 t 1b Y0 9b R1 5b R1 9b",
};

static void cks_odd_sessions(int32_t mode) {
  static const float tempos[] = {120.0f, 87.0f, 171.0f};
  const int all = getenv("SEGNO_STORM_SESSIONS") != NULL;
  int held = 0, heard = 0, runs = 0;
  for (int s = 0; s < CKL_COUNT(cks_scripts); ++s) {
    for (int k = 0; k < 3; ++k) {
      if (!all && k != (s + mode) % 3) continue;
      cks_rig r;
      const int32_t click = (s / 3 + k) % 2 ? LE_CLICK_REC : LE_CLICK_PLAY_REC;
      cks_begin(&r, mode, click, tempos[k]);
      cks_press(&r, 'G', k);
      cks_play(&r, cks_scripts[s]);
      ++runs;
      heard += r.clicks > 0;
      CHECK(!r.tiny);
      char name[64];
      snprintf(name, sizeof(name), "mode %d click %d tempo %.0f signature %d",
               mode, click, tempos[k], k);
      held += cks_end(&r, name, cks_scripts[s]);
    }
  }
  CHECK(held == runs);
  CHECK(heard == runs); /* a session with no click checks nothing */
}

/* ---- random sessions ---- */

/* The next press. Record comes most, and each session has four favourites of
 * its own, so that rare presses meet. */
static void cks_random_press(cks_rig* r, const char* favourites, char* key,
                             int32_t* v) {
  static const char basic[] = "RRRRRRRSSPPUUYZ";
  const int w = cks_rand(100);
  *key = w < 43   ? basic[cks_rand((int)sizeof(basic) - 1)]
         : w < 60 ? cks_names[cks_rand(CKL_COUNT(cks_names))].key
                  : favourites[cks_rand(4)];
  *v = cks_rand(cks_rand(5) ? 3 : r->e->track_count);
  switch (*key) {
    case 'T': *v = 40 + cks_rand(220); break;
    case 't': case 'n': *v = 0; break;
    case 'G': *v = cks_rand(7); break;
    case 'K': *v = cks_rand(3) ? LE_CLICK_PLAY_REC : cks_rand(4); break;
    case 'X': *v = cks_rand(5); break;
    case 'W': *v = cks_rand(7); break;
    case 'N': *v = cks_rand(3); break;
    case 'O': case 'F': case 'Q': *v = cks_rand(2); break;
    case 'l': *v = cks_rand(3); break;
    default: break;
  }
}

/* How long a player waits before the next press: nothing, a moment, whole
 * beats, up to the loop's top give or take a frame, or any time at all. */
static int32_t cks_random_wait(cks_rig* r) {
  const cks_state* s = &r->a;
  const int32_t fpb = cks_fpb(s->bpm > 0.0f ? s->bpm : 120.0f);
  int32_t top = fpb;
  int32_t wait;
  switch (cks_rand(7)) {
    case 0: wait = cks_rand(4) ? 150 + cks_rand(300) : 0; break;
    case 1: wait = 150 + cks_rand(60); break;
    case 2: wait = fpb * (1 + cks_rand(5)); break;
    case 3:
      if (s->len > 0) top = s->len - s->pos;
      wait = top + cks_rand(3) - 1;
      break;
    case 4: wait = cks_rand(3) ? 100 + cks_rand(800) : cks_rand(14); break;
    default: wait = cks_rand(4 * fpb); break;
  }
  /* Nobody closes a take in under a sixth of a second. */
  for (int t = 0; t < r->e->track_count; ++t) {
    const le_track* tr = &r->e->tracks[t];
    if (s->state[t] == LE_TRACK_RECORDING && tr->record_pos + wait < 150) {
      wait = 150 - tr->record_pos;
    }
  }
  return wait > 8000 ? 8000 : wait;
}

static void cks_random_sessions(int32_t mode, int sessions) {
  const char* more = getenv("SEGNO_STORM_SESSIONS");
  if (more != NULL) sessions = atoi(more);
  int held = 0, tiny = 0;
  long clicks = 0;
  for (int n = 0; n < sessions; ++n) {
    cks_seed = (uint32_t)(n * 5 + mode + 1) * 2654435761u;
    for (int i = 0; i < 8; ++i) cks_rand(2);
    const float bpm = cks_rand(7) ? (float)(40 + cks_rand(200)) : 0.0f;
    const int32_t click = cks_rand(3) ? LE_CLICK_PLAY_REC : LE_CLICK_REC;
    char favourites[4];
    for (int i = 0; i < 4; ++i) {
      favourites[i] = cks_names[1 + cks_rand(CKL_COUNT(cks_names) - 1)].key;
    }
    cks_rig r;
    cks_begin(&r, mode, click, bpm);
    size_t used = 0;
    for (int i = 0; i < 60 && !r.fail[0] && !r.tiny; ++i) {
      char key;
      int32_t v;
      cks_random_press(&r, favourites, &key, &v);
      /* The app holds the length setting while a take records. */
      if (key == 'l' && cks_captures(r.a.state[0])) continue;
      used += (size_t)snprintf(r.script + used, sizeof(r.script) - used,
                               "%c%d ", key, v);
      cks_press(&r, key, v);
      const int32_t wait = cks_random_wait(&r);
      used += (size_t)snprintf(r.script + used, sizeof(r.script) - used, "%d ",
                               wait);
      cks_wait(&r, wait);
    }
    cks_wait(&r, 3000);
    tiny += r.tiny != 0;
    clicks += r.clicks;
    char name[64];
    snprintf(name, sizeof(name), "session %d: mode %d click %d tempo %.0f", n,
             mode, click, bpm);
    held += cks_end(&r, name, r.script);
  }
  CHECK(held == sessions);
  CHECK(tiny * 5 <= sessions); /* one that stops early checks little */
  CHECK(clicks > 20L * sessions);
}

static void test_storm_multi(void) {
  printf("test_storm_multi\n");
  cks_odd_sessions(LE_LOOPER_MODE_MULTI);
  cks_random_sessions(LE_LOOPER_MODE_MULTI, 12);
}

static void test_storm_sync(void) {
  printf("test_storm_sync\n");
  cks_odd_sessions(LE_LOOPER_MODE_SYNC);
  cks_random_sessions(LE_LOOPER_MODE_SYNC, 12);
}

static void test_storm_song(void) {
  printf("test_storm_song\n");
  cks_odd_sessions(LE_LOOPER_MODE_SONG);
  cks_random_sessions(LE_LOOPER_MODE_SONG, 12);
}

static void test_storm_band(void) {
  printf("test_storm_band\n");
  cks_odd_sessions(LE_LOOPER_MODE_BAND);
  cks_random_sessions(LE_LOOPER_MODE_BAND, 12);
}

static void test_storm_free(void) {
  printf("test_storm_free\n");
  cks_odd_sessions(LE_LOOPER_MODE_FREE);
  cks_random_sessions(LE_LOOPER_MODE_FREE, 12);
}

/* Replays SEGNO_STORM_SCRIPT="mode click tempo script". */
static void test_storm_replay(void) {
  const char* line = getenv("SEGNO_STORM_SCRIPT");
  if (line == NULL) return;
  printf("test_storm_replay\n");
  char* at;
  const int32_t mode = (int32_t)strtol(line, &at, 10);
  const int32_t click = (int32_t)strtol(at, &at, 10);
  const float bpm = strtof(at, &at);
  cks_rig r;
  cks_begin(&r, mode, click, bpm);
  cks_play(&r, at);
  CHECK(cks_end(&r, "replay", at));
}
