/* Edits around a Vinyl (SEG-206).
 *
 * The Looper X's vinyl puts out a DC offset that follows its input, and an
 * edit that moved it was heard as a thump. The engine's Vinyl ends in a 5 Hz
 * high-pass, so its output carries none, and neither does a take recorded or
 * bounced through it. One table covers every edit at every place a chain can
 * stand, with the Vinyl in the edited chain or in one before it, played live
 * and from a print; then the edits that start from an empty chain, a third
 * quick switch, a bounced take played and exported, and the lane's level,
 * mute and Cut. Each reading is the 20-150 Hz peak after the edit over a
 * held 1 kHz tone at 0.25. */

enum { DCE_PRE = 14400, DCE_POST = 24000, DCE_LOOP = 14400 };

/* [y] through a 20-150 Hz band, the range a switched DC thumps in: two
 * Butterworth low-passes at 150 Hz, then two high-passes at 20 Hz. Returns
 * the peak over [from, n). */
static double dce_band_peak(const float* y, int n, int from) {
  double z[4][4] = {{0}};
  double peak = 0.0;
  double c[2][4];
  for (int hp = 0; hp < 2; ++hp) {
    const double w0 = 2.0 * M_PI * (hp ? 20.0 : 150.0) / 48000.0;
    const double al = sin(w0) / (2.0 * M_SQRT1_2);
    const double a0 = 1.0 + al;
    c[hp][0] = (hp ? 1.0 + cos(w0) : 1.0 - cos(w0)) / 2.0 / a0;
    c[hp][1] = hp ? -2.0 : 2.0;
    c[hp][2] = -2.0 * cos(w0) / a0;
    c[hp][3] = (1.0 - al) / a0;
  }
  for (int i = 0; i < n; ++i) {
    double x = y[i];
    for (int k = 0; k < 4; ++k) {
      const double* q = c[k >= 2];
      const double v = q[0] * (x + q[1] * z[k][0] + z[k][1]) - q[2] * z[k][2] -
                       q[3] * z[k][3];
      z[k][1] = z[k][0];
      z[k][0] = x;
      z[k][3] = z[k][2];
      z[k][2] = v;
      x = v;
    }
    if (i >= from) peak = fmax(peak, fabs(x));
  }
  return peak;
}

static int dce_live_input = 0; /* the tone plays at input 0 */
static int64_t dce_live_at = 0; /* its frame, from 0 with each engine */

static void dce_play(le_engine* e, float* y, int n) {
  static float scratch[64];
  float in[64] = {0};
  for (int f = 0; f < n; f += 64) {
    const int k = n - f < 64 ? n - f : 64;
    for (int i = 0; i < k && dce_live_input; ++i, ++dce_live_at) {
      in[i] = (float)(0.25 * sin(2.0 * M_PI * (double)(dce_live_at % 48) / 48.0));
    }
    le_engine_process(e, y != NULL ? y + f : scratch, in, (uint32_t)k);
  }
}

/* A loop of a 1 kHz tone at 0.25, with [cap] bytes of print cache. */
static le_engine* dce_engine(int64_t cap) {
  dce_live_at = 0;
  le_engine* e = cache_engine(cap);
  float in[64];
  float out[64];
  int64_t k = 0;
  le_engine_record(e, 0);
  for (int f = 0; f < DCE_LOOP + 640; f += 64) {
    if (f == DCE_LOOP) {
      le_engine_record(e, 0);
      drain(e);
    }
    for (int i = 0; i < 64; ++i, ++k) {
      in[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * (double)k / 48000.0));
    }
    le_engine_process(e, out, in, 64);
  }
  return e;
}

/* Entry [s] of [r]: [type] as instance [id]; the Vinyl at Drive 100 % with
 * no noise (the most DC), the HP/Gate's high-pass on. */
static void dce_slot(le_fx_recipe* r, int s, int32_t type, uint64_t id) {
  r->type[s] = type;
  r->slot_enabled[s] = 1;
  r->level[s] = 1.0f;
  r->instance[s] = id;
  le_fx_defaults(type, r->params[s]);
  if (type == LE_FX_VINYL) {
    r->params[s][0] = 1.0f;
    r->params[s][2] = 0.0f;
  }
  if (type == LE_FX_HP_GATE) r->params[s][0] = 0.35f;
}

static void dce_recipe(le_fx_recipe* r, int owner, int n, const int32_t* t,
                       uint64_t id) {
  memset(r, 0, sizeof(*r));
  r->enabled = 1;
  r->count = n;
  r->pre_count = owner == LE_FX_OWNER_LANE || owner == LE_FX_OWNER_TRACK ? n : 0;
  for (int s = 0; s < n; ++s) dce_slot(r, s, t[s], id + (uint64_t)s);
}

static void dce_take_out(le_fx_recipe* r, int at) {
  for (int s = at; s + 1 < r->count; ++s) {
    r->type[s] = r->type[s + 1];
    r->slot_enabled[s] = r->slot_enabled[s + 1];
    r->instance[s] = r->instance[s + 1];
    memcpy(r->params[s], r->params[s + 1], sizeof(r->params[s]));
  }
  r->count--;
  if (r->pre_count > r->count) r->pre_count = r->count;
}

typedef enum {
  DCE_OFF,
  DCE_ON,
  DCE_OFF_ON,   /* off, and on again 20 ms later */
  DCE_ON_OFF,
  DCE_DELETE,
  DCE_SAME,     /* replaced by a new instance of its kind */
  DCE_RETYPE,
  DCE_RETYPE2,  /* retyped, and again 20 ms later */
  DCE_RETYPE3,  /* retyped, and again 60 ms later */
  DCE_RETYPE_BACK,
  DCE_REORDER,  /* the chain's first two entries change places */
  DCE_INSERT,   /* an EQ enters before it */
  DCE_EMPTY,
  DCE_CHAIN_OFF,
  DCE_CHAIN_ON,
  DCE_SET,      /* the one-slot calls: a retype and a count drop */
  DCE_COUNT,
  DCE_EDITS
} dce_edit;

static const char* const dce_edit_names[DCE_EDITS] = {
    "off", "on", "off-on", "on-off", "delete", "same", "retype", "retype2",
    "retype3", "back", "reorder", "insert", "empty", "ch off", "ch on", "set",
    "count"};

typedef struct dce_case {
  const char* name;
  int32_t src[2]; /* the lane's chain, when another owner's is edited */
  int owner;
  int n;
  int32_t t[3]; /* the edited chain */
  int at;       /* the entry edited */
} dce_case;

static int dce_set_fx(le_engine* e, int owner, int s, int32_t type) {
  switch (owner) {
    case LE_FX_OWNER_LANE: return le_engine_set_lane_fx(e, 0, 0, s, type);
    case LE_FX_OWNER_TRACK: return le_engine_set_track_fx(e, 0, s, type);
    case LE_FX_OWNER_MONITOR: return le_engine_set_monitor_input_fx(e, 0, s, type);
    case LE_FX_OWNER_OUTPUT: return le_engine_set_output_fx(e, 0, s, type);
    default: return le_engine_set_all_tracks_fx(e, s, type);
  }
}

static int dce_set_count(le_engine* e, int owner, int n) {
  switch (owner) {
    case LE_FX_OWNER_LANE: return le_engine_set_lane_fx_count(e, 0, 0, n, n);
    case LE_FX_OWNER_TRACK: return le_engine_set_track_fx_count(e, 0, n, n);
    case LE_FX_OWNER_MONITOR: return le_engine_set_monitor_input_fx_count(e, 0, n);
    case LE_FX_OWNER_OUTPUT: return le_engine_set_output_fx_count(e, 0, n);
    default: return le_engine_set_all_tracks_fx_count(e, n);
  }
}

static float dce_y[DCE_PRE + DCE_POST];

/* Prints the chain of track [ch] ([lanes] 0), or of each of its first [lanes]
 * lanes, and plays until the print engages: at a loop top of the first two
 * laps after the chain went in, which is why the audio waits for the print. */
static void dce_print(le_engine* e, int ch, int lanes) {
  int cached = 0;
  for (int k = 0; k < 3000 && !cached; ++k) {
    le_lane_cache_info info;
    cached = 1;
    for (int l = 0; l < (lanes > 0 ? lanes : 1); ++l) {
      if (lanes == 0) {
        le_engine_get_track_cache(e, ch, &info);
      } else {
        le_engine_get_lane_cache(e, ch, l, &info);
      }
      cached = cached && info.state == LE_CACHE_CACHED;
    }
    if (k == 0) dce_play(e, NULL, CACHE_SETTLE); /* the key settles */
    test_sleep_ms(1);
  }
  dce_play(e, NULL, 2 * DCE_LOOP);
}

/* Whether lane 0 or its track plays from its print. */
static int dce_prints(const le_engine* e) {
  return atomic_load(&e->tracks[0].lanes[0].a_cache_active) != 0 ||
         atomic_load(&e->tracks[0].a_track_cache_active) != 0;
}

static int dce_printed; /* the last dce_run's edit landed on a print */

/* One edit of one case, started [phase] frames into the tone's cycle:
 * dce_y holds what played, and its 20-150 Hz peak from the edit on is
 * returned. */
static double dce_run(const dce_case* c, int edit, int64_t cap, int phase) {
  le_engine* e = dce_engine(cap);
  le_fx_recipe src, r;
  const int nsrc = c->src[0] == 0 ? 0 : c->src[1] == 0 ? 1 : 2;
  dce_recipe(&src, LE_FX_OWNER_LANE, nsrc, c->src, 100);
  dce_recipe(&r, c->owner, c->n, c->t, 1);
  dce_live_input = c->owner == LE_FX_OWNER_MONITOR;
  if (dce_live_input) {
    CHECK(le_engine_clear(e, 0) == LE_OK);
    CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
    CHECK(le_engine_set_monitor_input_output(e, 0, 0x1) == LE_OK);
  }
  if (edit == DCE_ON || edit == DCE_ON_OFF) r.slot_enabled[c->at] = 0;
  if (edit == DCE_CHAIN_ON) r.enabled = 0;
  uint32_t rev = 1;
  if (nsrc > 0) {
    CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_LANE, 0, 0, rev, &src) == LE_OK);
  }
  CHECK(le_engine_set_fx_recipe(e, c->owner, 0, 0, rev, &r) == LE_OK);
  drain(e);
  if (cap > 0 && r.enabled) {
    dce_print(e, 0, c->owner == LE_FX_OWNER_TRACK ? 0 : 1);
  } else {
    dce_play(e, NULL, 24000);
  }
  dce_play(e, NULL, 4800 + phase);
  dce_play(e, dce_y, DCE_PRE);
  dce_printed = dce_prints(e);
  int second = 0; /* frames until a second edit */
  int32_t to = LE_FX_OVERDRIVE;
  switch (edit) {
    case DCE_OFF: case DCE_OFF_ON: r.slot_enabled[c->at] = 0; break;
    case DCE_ON: case DCE_ON_OFF: r.slot_enabled[c->at] = 1; break;
    case DCE_DELETE: dce_take_out(&r, c->at); break;
    case DCE_SAME: r.instance[c->at] = 50; break;
    case DCE_RETYPE: case DCE_RETYPE2: case DCE_RETYPE3: case DCE_RETYPE_BACK:
      dce_slot(&r, c->at, to, 50);
      break;
    case DCE_REORDER: {
      dce_slot(&r, 0, c->t[1], 2);
      dce_slot(&r, 1, c->t[0], 1);
      break;
    }
    case DCE_INSERT: {
      int32_t t[4];
      int n = 0;
      for (int s = 0; s < c->n; ++s) {
        if (s == c->at) t[n++] = LE_FX_EQ;
        t[n++] = c->t[s];
      }
      dce_recipe(&r, c->owner, n, t, 1);
      for (int s = 0; s < n; ++s) {
        r.instance[s] = s == c->at ? 50u : (uint64_t)(s < c->at ? s + 1 : s);
      }
      break;
    }
    case DCE_EMPTY: r.count = r.pre_count = 0; break;
    case DCE_CHAIN_OFF: r.enabled = 0; break;
    case DCE_CHAIN_ON: r.enabled = 1; break;
    default: break;
  }
  if (edit == DCE_SET) {
    CHECK(dce_set_fx(e, c->owner, c->at, to) == LE_OK);
  } else if (edit == DCE_COUNT) {
    CHECK(dce_set_count(e, c->owner, c->at) == LE_OK);
  } else {
    CHECK(le_engine_set_fx_recipe(e, c->owner, 0, 0, ++rev, &r) == LE_OK);
  }
  drain(e);
  switch (edit) {
    case DCE_OFF_ON: second = 960; r.slot_enabled[c->at] = 1; break;
    case DCE_ON_OFF: second = 960; r.slot_enabled[c->at] = 0; break;
    case DCE_RETYPE2: second = 960; dce_slot(&r, c->at, LE_FX_DISTORTION, 51); break;
    case DCE_RETYPE3: second = 2880; dce_slot(&r, c->at, LE_FX_DISTORTION, 51); break;
    case DCE_RETYPE_BACK: second = 960; dce_slot(&r, c->at, c->t[c->at], 51); break;
    default: break;
  }
  dce_play(e, dce_y + DCE_PRE, second);
  if (second > 0) {
    CHECK(le_engine_set_fx_recipe(e, c->owner, 0, 0, ++rev, &r) == LE_OK);
    drain(e);
  }
  dce_play(e, dce_y + DCE_PRE + second, DCE_POST - second);
  le_engine_destroy(e);
  return dce_band_peak(dce_y, DCE_PRE + DCE_POST, DCE_PRE);
}

static const dce_case dce_cases[] = {
    {"lane [V]", {0}, LE_FX_OWNER_LANE, 1, {LE_FX_VINYL}, 0},
    {"lane [V,HP] V", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_HP_GATE}, 0},
    {"lane [V,Drive] V", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_DRIVE}, 0},
    {"lane [V,EQ] EQ", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_EQ}, 1},
    {"lane [V,HP] HP", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_HP_GATE}, 1},
    {"lane [V,Drive] Dr", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_DRIVE}, 1},
    {"lane [V,Pump] Pu", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_PUMPER}, 1},
    {"lane [V,Slicer] Sl", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_SLICER}, 1},
    {"lane [V,Delay] De", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_DELAY}, 1},
    {"lane [V,Reverb] Re", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_REVERB}, 1},
    {"lane [V,Doubl] Do", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_DOUBLER}, 1},
    {"lane [V,Octav] Oc", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_OCTAVER}, 1},
    {"lane [EQ,V] EQ", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_EQ, LE_FX_VINYL}, 0},
    {"lane [V,EQ,HP] EQ", {0}, LE_FX_OWNER_LANE, 3, {LE_FX_VINYL, LE_FX_EQ, LE_FX_HP_GATE}, 1},
    {"lane [V,V] 2nd", {0}, LE_FX_OWNER_LANE, 2, {LE_FX_VINYL, LE_FX_VINYL}, 1},
    {"track [V]", {0}, LE_FX_OWNER_TRACK, 1, {LE_FX_VINYL}, 0},
    {"track [V,EQ] EQ", {0}, LE_FX_OWNER_TRACK, 2, {LE_FX_VINYL, LE_FX_EQ}, 1},
    {"all [V]", {0}, LE_FX_OWNER_ALL_TRACKS, 1, {LE_FX_VINYL}, 0},
    {"all [V,EQ] EQ", {0}, LE_FX_OWNER_ALL_TRACKS, 2, {LE_FX_VINYL, LE_FX_EQ}, 1},
    {"output [V]", {0}, LE_FX_OWNER_OUTPUT, 1, {LE_FX_VINYL}, 0},
    {"output [V,EQ] EQ", {0}, LE_FX_OWNER_OUTPUT, 2, {LE_FX_VINYL, LE_FX_EQ}, 1},
    {"lane V > track EQ", {LE_FX_VINYL}, LE_FX_OWNER_TRACK, 1, {LE_FX_EQ}, 0},
    {"lane V > track HP", {LE_FX_VINYL}, LE_FX_OWNER_TRACK, 1, {LE_FX_HP_GATE}, 0},
    {"lane V > track Dr", {LE_FX_VINYL}, LE_FX_OWNER_TRACK, 1, {LE_FX_DRIVE}, 0},
    {"lane V > track V", {LE_FX_VINYL}, LE_FX_OWNER_TRACK, 1, {LE_FX_VINYL}, 0},
    {"lane V > all EQ", {LE_FX_VINYL}, LE_FX_OWNER_ALL_TRACKS, 1, {LE_FX_EQ}, 0},
    {"lane V > all HP", {LE_FX_VINYL}, LE_FX_OWNER_ALL_TRACKS, 1, {LE_FX_HP_GATE}, 0},
    {"lane V > all Dr", {LE_FX_VINYL}, LE_FX_OWNER_ALL_TRACKS, 1, {LE_FX_DRIVE}, 0},
    {"lane V > output EQ", {LE_FX_VINYL}, LE_FX_OWNER_OUTPUT, 1, {LE_FX_EQ}, 0},
    {"lane V > output Dr", {LE_FX_VINYL}, LE_FX_OWNER_OUTPUT, 1, {LE_FX_DRIVE}, 0},
};
#define DCE_CASES ((int)(sizeof(dce_cases) / sizeof(dce_cases[0])))

/* Whether [edit] means anything for [c]. */
static int dce_applies(const dce_case* c, int edit) {
  return edit != DCE_REORDER || c->n > 1;
}

/* ---- a monitored input's chain ---- */

static const dce_case dce_monitor_cases[] = {
    {"monitor [V]", {0}, LE_FX_OWNER_MONITOR, 1, {LE_FX_VINYL}, 0},
    {"monitor [V,EQ] EQ", {0}, LE_FX_OWNER_MONITOR, 2, {LE_FX_VINYL, LE_FX_EQ}, 1},
    {"monitor [V,HP] V", {0}, LE_FX_OWNER_MONITOR, 2, {LE_FX_VINYL, LE_FX_HP_GATE}, 0},
};

/* ---- a lane with a heard image ---- */

/* A lane whose image was recorded through a Vinyl, over a chain of [t] (the
 * first [pre] entries Pre), changing its source: to the clean take, back to
 * the image, or away and back [gap] frames later. */
typedef struct dce_heard {
  const char* name;
  int n;
  int pre;
  int32_t t[2];
} dce_heard;

static const dce_heard dce_heard_cases[] = {
    {"image, no chain", 0, 0, {0}},
    {"image, [V]", 1, 1, {LE_FX_VINYL}},
    {"image, [EQ]", 1, 1, {LE_FX_EQ}},
    {"image, Post [EQ]", 1, 0, {LE_FX_EQ}},
    {"image, Post [Dr]", 1, 0, {LE_FX_DRIVE}},
    {"image, [V] Post EQ", 2, 1, {LE_FX_VINYL, LE_FX_EQ}},
};
enum { DCE_HEARD_CASES = 6, DCE_HEARD_EDITS = 4 };
static const char* const dce_heard_names[DCE_HEARD_EDITS] = {
    "to clean", "to image", "away 20", "away 60"};

static void dce_heard_play(le_engine* e, float* y, int n) {
  static float out[2 * DCE_POST];
  heard_silence(e, n, 64, out);
  if (y != NULL) {
    for (int i = 0; i < n; ++i) y[i] = out[2 * i];
  }
}

static double dce_heard_run(const dce_heard* c, int edit, int phase) {
  le_engine* e = heard_engine(48000);
  le_fx_recipe r;
  const int32_t vinyl[1] = {LE_FX_VINYL};
  dce_recipe(&r, LE_FX_OWNER_MONITOR, 1, vinyl, 200);
  r.pre_count = 1; /* the image holds it, over a Post chain too */
  CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_MONITOR, 0, 0, 1, &r) == LE_OK);
  if (c->n > 0) {
    dce_recipe(&r, LE_FX_OWNER_LANE, c->n, c->t, 1);
    r.pre_count = c->pre;
    CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_LANE, 0, 0, 1, &r) == LE_OK);
  }
  drain(e);
  enum { DCE_WARM = 24000 }; /* the Vinyl is in */
  le_record_image image = heard_image(3, 1);
  float in[64];
  float o[128];
  for (int f = 0; f < DCE_WARM + DCE_LOOP + 960; f += 64) {
    if (f == DCE_WARM) CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    if (f == DCE_WARM + DCE_LOOP) CHECK(le_engine_record(e, 0) == LE_OK);
    for (int i = 0; i < 64; ++i) {
      in[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * (f + i) / 48000.0));
    }
    le_engine_process(e, o, in, 64);
  }
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  if (edit == 1) {
    CHECK(le_engine_set_lane_source(e, 0, 0, LE_LANE_SOURCE_CLEAN) == LE_OK);
  }
  for (int k = 0; k < 2; ++k) dce_heard_play(e, NULL, 14400 + phase / 2);
  dce_heard_play(e, dce_y, DCE_PRE);
  CHECK(le_engine_set_lane_source(e, 0, 0, edit == 1 ? LE_LANE_SOURCE_HEARD
                                                     : LE_LANE_SOURCE_CLEAN) ==
        LE_OK);
  const int gap = edit == 2 ? 960 : edit == 3 ? 2880 : 0;
  dce_heard_play(e, dce_y + DCE_PRE, gap);
  if (gap > 0) {
    CHECK(le_engine_set_lane_source(e, 0, 0, LE_LANE_SOURCE_HEARD) == LE_OK);
  }
  dce_heard_play(e, dce_y + DCE_PRE + gap, DCE_POST - gap);
  CHECK(e->heard[0][0].mix == (edit == 0 ? 0.0f : 1.0f));
  le_engine_destroy(e);
  return dce_band_peak(dce_y, DCE_PRE + DCE_POST, DCE_PRE);
}

/* ---- a performance rendered for export ---- */

typedef enum {
  DCE_R_OFF,
  DCE_R_ON,
  DCE_R_RETYPE,
  DCE_R_RETYPE2,
  DCE_R_EMPTY,
  DCE_R_CHAIN_OFF,
  DCE_R_SOURCE, /* the lane leaves its image, and goes back at 60 ms */
  DCE_R_EDITS
} dce_render_edit;
static const char* const dce_render_names[DCE_R_EDITS] = {
    "off", "on", "set", "set2", "count", "ch off", "source"};

static void dce_log_fx(FILE* f, uint64_t at, int output, int code, int slot,
                       int32_t value) {
  test_write_log_entry(
      f, at,
      (le_command){.code = code,
                   .fx = {.channel = 0, .lane = 0,
                          .index = slot, .type = value}});
}

/* A [V, EQ] chain of a lane or of the output, its entry [at] edited in the
 * event log [phase] frames past DCE_PRE: the rendered stem's 20-150 Hz peak.
 * With [take], the lane plays that loop through [HP/Gate, EQ] instead. */
static double dce_render_run(int output, int at, int edit,
                             const float* take, int phase) {
  const uint64_t when = (uint64_t)(DCE_PRE + phase);
  enum { CAP = DCE_PRE + DCE_POST };
  const char* dir = heard_perf_dir("dc-edits");
  static float tone[DCE_LOOP];
  static float pairs[2 * DCE_LOOP];
  for (int i = 0; i < DCE_LOOP; ++i) {
    tone[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * i / 48000.0));
    pairs[2 * i] = pairs[2 * i + 1] = 0.5f * tone[i] + 0.25f;
  }
  char path[760];
  snprintf(path, sizeof(path), "%s/tone.wav", dir);
  test_write_wav_mono(path, take != NULL ? take : tone, DCE_LOOP, 48000);
  snprintf(path, sizeof(path), "%s/heard.wav", dir);
  heard_write_wav_stereo(path, pairs, DCE_LOOP, 48000);
  le_fx_recipe r;
  const int32_t t[2] = {take != NULL ? LE_FX_HP_GATE : LE_FX_VINYL, LE_FX_EQ};
  dce_recipe(&r, LE_FX_OWNER_LANE, 2, t, 1);
  if (edit == DCE_R_ON) r.slot_enabled[at] = 0;
  char fx[1200];
  int k = snprintf(fx, sizeof(fx), "\"%s\":[", output ? "outputEffects" : "effects");
  for (int s = 0; s < 2; ++s) {
    k += snprintf(fx + k, sizeof(fx) - (size_t)k,
                  "%s{\"type\":%d,\"enabled\":%s,\"placement\":\"pre\",\"params\":[",
                  s ? "," : "", t[s], r.slot_enabled[s] ? "true" : "false");
    for (int p = 0; p < LE_FX_PARAMS; ++p) {
      k += snprintf(fx + k, sizeof(fx) - (size_t)k, "%s%g", p ? "," : "",
                    (double)r.params[s][p]);
    }
    k += snprintf(fx + k, sizeof(fx) - (size_t)k, "]}");
  }
  snprintf(fx + k, sizeof(fx) - (size_t)k, "],");
  char manifest[2400];
  snprintf(manifest, sizeof(manifest),
           "{\"sample_rate\":48000,\"capture_frames\":%d,\"armSnapshot\":{"
           "\"followOutput\":false,\"captureBus\":0,\"captureMask\":3,"
           "\"outputEnabledMask\":3,%s\"tracks\":[{\"channel\":0,\"volume\":1,"
           "\"muted\":false,\"lanes\":[{\"lane\":0,%s\"pcmRef\":\"tone.wav\",%s"
           "\"outputMask\":3}]}]}}",
           CAP, output ? fx : "", output ? "" : fx,
           edit == DCE_R_SOURCE ? "\"heardPcmRef\":\"heard.wav\"," : "");
  test_write_manifest(dir, manifest);
  snprintf(path, sizeof(path), "%s/events.log", dir);
  FILE* f = fopen(path, "wb");
  CHECK(f != NULL);
  if (f == NULL) return 1.0;
  test_write_log_header(f, 48000, LE_TEST_EVENTS_VERSION);
  const int set = output ? LE_CMD_SET_OUTPUT_FX : LE_CMD_SET_LANE_FX;
  const int enable = output ? LE_PLOG_SET_OUTPUT_FX_ENABLED
                            : LE_PLOG_SET_LANE_FX_ENABLED;
  switch (edit) {
    case DCE_R_OFF: dce_log_fx(f, when, output, enable, at, 0); break;
    case DCE_R_ON: dce_log_fx(f, when, output, enable, at, 1); break;
    case DCE_R_RETYPE: case DCE_R_RETYPE2:
      dce_log_fx(f, when, output, set, at, LE_FX_OVERDRIVE);
      if (edit == DCE_R_RETYPE2) {
        dce_log_fx(f, when + 960, output, set, at, LE_FX_DISTORTION);
      }
      break;
    case DCE_R_EMPTY:
      test_write_log_entry(
          f, when,
          (le_command){.code = output ? LE_CMD_SET_OUTPUT_FX_COUNT
                                      : LE_CMD_SET_LANE_FX_COUNT,
                       .fxcount = {.channel = 0, .lane = 0, .count = at}});
      break;
    case DCE_R_CHAIN_OFF:
      if (output) {
        test_write_log_entry(
            f, when,
            (le_command){.code = LE_PLOG_SET_OUTPUT_FX_CHAIN_ENABLED,
                         .arg_i = 0, .arg_f = 0.0f});
      } else {
        test_write_log_entry(
            f, when,
            (le_command){.code = LE_PLOG_SET_LANE_FX_CHAIN_ENABLED,
                         .lanef = {.channel = 0, .lane = 0, .value = 0.0f}});
      }
      break;
    default:
      test_write_log_entry(f, when,
                           (le_command){.code = LE_PLOG_HEARD_SOURCE,
                                        .lanei = {0, 0, 0}});
      test_write_log_entry(f, when + 2880,
                           (le_command){.code = LE_PLOG_HEARD_SOURCE,
                                        .lanei = {0, 0, 1}});
      break;
  }
  fclose(f);
  le_engine* e = le_engine_create();
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 10000);
  if (output) {
    static float lr[2 * CAP];
    snprintf(path, sizeof(path), "%s/stems/wet/master.wav", dir);
    FILE* m = fopen(path, "rb");
    CHECK(m != NULL);
    if (m != NULL) {
      fseek(m, 44, SEEK_SET);
      CHECK(fread(lr, sizeof(float), 2 * CAP, m) == 2 * CAP);
      fclose(m);
    }
    for (int i = 0; i < CAP; ++i) dce_y[i] = lr[2 * i];
  } else {
    CHECK(test_read_wet_stem(dir, 0, dce_y, CAP) == CAP);
  }
  le_engine_destroy(e);
  return dce_band_peak(dce_y, CAP, (int)when);
}

/* ---- what the table above does not hold ---- */

static const int32_t dce_vinyl[1] = {LE_FX_VINYL};

static void dce_put(le_engine* e, int owner, int track, uint32_t rev,
                    const le_fx_recipe* r) {
  CHECK(le_engine_set_fx_recipe(e, owner, track, 0, rev, r) == LE_OK);
  drain(e);
}

static double dce_finish(le_engine* e, int used) {
  dce_play(e, dce_y + DCE_PRE + used, DCE_POST - used);
  le_engine_destroy(e);
  return dce_band_peak(dce_y, DCE_PRE + DCE_POST, DCE_PRE);
}

/* The lane holds a Vinyl and the chain after it nothing: [type] goes in, the
 * first effect of [owner]'s chain. */
static double dce_first_run(int owner, int32_t type, int phase) {
  le_engine* e = dce_engine(0);
  le_fx_recipe r;
  dce_live_input = 0;
  dce_recipe(&r, LE_FX_OWNER_LANE, 1, dce_vinyl, 100);
  dce_put(e, LE_FX_OWNER_LANE, 0, 1, &r);
  dce_play(e, NULL, 28800 + phase);
  dce_play(e, dce_y, DCE_PRE);
  dce_recipe(&r, owner, 1, &type, 1);
  dce_put(e, owner, 0, 1, &r);
  return dce_finish(e, 0);
}

/* An entry after the Vinyl (or the Vinyl itself, [type] 0) that starts off is
 * switched on, off [gap] frames later, and on again after [gap] more. */
static double dce_third_run(int32_t type, int gap, int phase) {
  le_engine* e = dce_engine(0);
  le_fx_recipe r;
  const int32_t t[2] = {LE_FX_VINYL, type};
  const int at = type == 0 ? 0 : 1;
  dce_live_input = 0;
  dce_recipe(&r, LE_FX_OWNER_LANE, at + 1, t, 1);
  r.slot_enabled[at] = 0;
  uint32_t rev = 1;
  dce_put(e, LE_FX_OWNER_LANE, 0, rev, &r);
  dce_play(e, NULL, 28800 + phase);
  dce_play(e, dce_y, DCE_PRE);
  int used = 0;
  for (int k = 0; k < 3; ++k) {
    r.slot_enabled[at] = !r.slot_enabled[at];
    dce_put(e, LE_FX_OWNER_LANE, 0, ++rev, &r);
    if (k == 2) break;
    dce_play(e, dce_y + DCE_PRE + used, gap);
    used += gap;
  }
  return dce_finish(e, used);
}

/* A loop through a lane Vinyl, bounced to track 1 and playing there alone.
 * [left], when it is given, takes the bounced take's left side. */
static le_engine* dce_bounced(int64_t cap, float* left) {
  dce_live_at = 0;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 40000) == LE_OK);
  CHECK(le_engine_set_fx_cache_cap(e, cap) == LE_OK);
  dce_live_input = 1;
  CHECK(le_engine_record(e, 0) == LE_OK);
  dce_play(e, NULL, DCE_LOOP);
  CHECK(le_engine_record(e, 0) == LE_OK);
  drain(e);
  dce_play(e, NULL, 640);
  dce_live_input = 0;
  le_fx_recipe r;
  dce_recipe(&r, LE_FX_OWNER_LANE, 1, dce_vinyl, 1);
  dce_put(e, LE_FX_OWNER_LANE, 0, 1, &r);
  dce_play(e, NULL, 28800);
  const uint32_t job = bb_render(e, 0x1);
  const le_mix_settings two = bb_lanes(1, 2);
  CHECK(bb_bounce(e, job, 1, &two) == LE_OK);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_play(e, 1) == LE_OK);
  drain(e);
  const int n = atomic_load(&e->tracks[1].lanes[0].a_len);
  CHECK(n == DCE_LOOP);
  const float* take = bb_live(e, 1, 0);
  double mean = 0.0;
  double peak = 0.0;
  for (int i = 0; i < DCE_LOOP; ++i) {
    mean += take[i] / DCE_LOOP;
    peak = fmax(peak, fabs((double)take[i]));
  }
  if (left != NULL) memcpy(left, take, DCE_LOOP * sizeof(float));
  /* The Looper X's offset would stand at 0.27 here. */
  CHECK(peak > 0.1);
  CHECK(fabs(mean) < 1e-3);
  return e;
}

/* The bounced take's own chain holds [type]: it goes in, the first of its
 * chain ([out] 0), or is switched off. With [cap] it edits a print. */
static double dce_bounced_run(int32_t type, int out, int64_t cap, int phase) {
  le_engine* e = dce_bounced(cap, NULL);
  le_fx_recipe r;
  dce_recipe(&r, LE_FX_OWNER_LANE, 1, &type, 20);
  uint32_t rev = 1;
  if (out) {
    for (int l = 0; l < 2; ++l) {
      CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_LANE, 1, l, rev, &r) == LE_OK);
    }
    drain(e);
    r.slot_enabled[0] = 0;
  }
  if (cap > 0) {
    dce_print(e, 1, 2);
    CHECK(atomic_load(&e->tracks[1].lanes[0].a_cache_active));
    CHECK(atomic_load(&e->tracks[1].lanes[1].a_cache_active));
  } else {
    dce_play(e, NULL, 28800);
  }
  dce_play(e, NULL, phase);
  dce_play(e, dce_y, DCE_PRE);
  ++rev;
  for (int l = 0; l < 2; ++l) {
    CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_LANE, 1, l, rev, &r) == LE_OK);
  }
  drain(e);
  return dce_finish(e, 0);
}

/* The lane's level, mute and Cut, and the Vinyl's own settings. */
typedef enum {
  DCE_ENTRY_LEVEL,
  DCE_LANE_MUTE,
  DCE_CUT,
  DCE_DRIVE_ZERO,
  DCE_DRIVE_STEP,
  DCE_DRIVE_UP,
  DCE_FREQ_MAX,
  DCE_MOVES
} dce_move;
static const char* const dce_move_names[DCE_MOVES] = {
    "entry level 100 to 30 %", "lane mute", "Cut", "Drive 100 to 0 %",
    "Drive 100 to 90 %", "Drive 40 to 100 %", "Freq 251 to 5000 Hz"};

/* [cap] over 0: the chain plays from its print when the move comes. */
static double dce_move_run(int move, int64_t cap, int phase) {
  le_engine* e = dce_engine(cap);
  le_fx_recipe r;
  dce_live_input = 0;
  dce_recipe(&r, LE_FX_OWNER_LANE, 1, dce_vinyl, 1);
  if (move == DCE_DRIVE_UP) r.params[0][0] = 0.4f;
  dce_put(e, LE_FX_OWNER_LANE, 0, 1, &r);
  if (cap > 0) {
    dce_print(e, 0, 1);
    CHECK(dce_prints(e));
    dce_play(e, NULL, phase);
  } else {
    dce_play(e, NULL, 28800 + phase);
  }
  dce_play(e, dce_y, DCE_PRE);
  switch (move) {
    case DCE_ENTRY_LEVEL: r.level[0] = 0.3f; break;
    case DCE_LANE_MUTE: CHECK(le_engine_set_lane_mute(e, 0, 0, 1) == LE_OK); break;
    case DCE_CUT: CHECK(le_engine_cut_sound(e) == LE_OK); break;
    case DCE_DRIVE_ZERO: r.params[0][0] = 0.0f; break;
    case DCE_DRIVE_STEP: r.params[0][0] = 0.9f; break;
    case DCE_DRIVE_UP: r.params[0][0] = 1.0f; break;
    default: r.params[0][1] = 1.0f; break;
  }
  if (move == DCE_LANE_MUTE || move == DCE_CUT) {
    drain(e);
  } else {
    dce_put(e, LE_FX_OWNER_LANE, 0, 2, &r);
  }
  return dce_finish(e, 0);
}

/* [n] frames of [e], which has two outputs, each into its own [y]. */
static void dce_play_sides(le_engine* e, float y[2][DCE_PRE + DCE_POST], int at,
                           int n) {
  static float lr[2 * 64];
  const float in[64] = {0};
  for (int f = 0; f < n; f += 64) {
    const int k = n - f < 64 ? n - f : 64;
    le_engine_process(e, lr, in, (uint32_t)k);
    for (int i = 0; i < k && y != NULL; ++i) {
      y[0][at + f + i] = lr[2 * i];
      y[1][at + f + i] = lr[2 * i + 1];
    }
  }
}

/* A lane [EQ placed hard left, Vinyl], the Vinyl at Drive [drive] hearing
 * [mode] (le_fx_chan_in) of that pair: it is switched on, or with [again] off
 * and on again 60 ms later. The louder of the two outputs' peaks. */
static double dce_input_run(int mode, float drive, int again, int phase) {
  static const int32_t t[2] = {LE_FX_EQ, LE_FX_VINYL};
  static float y[2][DCE_PRE + DCE_POST];
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 2, 40000) == LE_OK);
  CHECK(le_engine_set_fx_cache_cap(e, 0) == LE_OK);
  le_engine_record(e, 0);
  for (int f = 0; f < DCE_LOOP + 640; f += 64) { /* past the end: the seam */
    float in[64];
    float out[2 * 64];
    if (f == DCE_LOOP) {
      le_engine_record(e, 0);
      drain(e);
    }
    for (int i = 0; i < 64; ++i) {
      in[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * (f + i) / 48000.0));
    }
    le_engine_process(e, out, in, 64);
  }
  le_fx_recipe r;
  dce_recipe(&r, LE_FX_OWNER_LANE, 2, t, 1);
  r.placement[0] = -1.0f;
  r.input_mode[1] = mode;
  r.params[1][0] = drive;
  r.slot_enabled[1] = again;
  uint32_t rev = 1;
  int used = 0;
  dce_put(e, LE_FX_OWNER_LANE, 0, rev, &r);
  dce_play_sides(e, NULL, 0, 28800 + phase);
  dce_play_sides(e, y, 0, DCE_PRE);
  if (again) {
    r.slot_enabled[1] = 0;
    dce_put(e, LE_FX_OWNER_LANE, 0, ++rev, &r);
    used = 2880;
    dce_play_sides(e, y, DCE_PRE, used);
  }
  r.slot_enabled[1] = 1;
  dce_put(e, LE_FX_OWNER_LANE, 0, ++rev, &r);
  dce_play_sides(e, y, DCE_PRE + used, DCE_POST - used);
  le_engine_destroy(e);
  return fmax(dce_band_peak(y[0], DCE_PRE + DCE_POST, DCE_PRE),
              dce_band_peak(y[1], DCE_PRE + DCE_POST, DCE_PRE));
}

/* ---- a take whose lane gains or loses its Post entries (SEG-198) ---- */

static float dce_take_tone(int f) {
  return (float)(0.25 * sin(2.0 * M_PI * 1000.0 * f / 48000.0));
}

/* Records the tone through input 0's chain, one [type] at Post, with [jobs]
 * effects workers and the track chains as jobs when it is over 0. The lane
 * holds the same chain, so the take records what comes ahead of the entry
 * (#1741), or nothing, so it records the chain's output. DCE_PRE frames in,
 * the lane loses the chain, or gains it with [gain]. dce_y takes the image's
 * left side, and its 20-150 Hz peak from the switch on is returned. */
static double dce_take_run(int32_t type, int gain, int jobs, int phase) {
  le_test_trk_jobs_force = jobs > 0;
  le_engine* e = heard_engine(48000);
  CHECK(le_engine_set_fx_workers(e, jobs, NULL) == LE_OK);
  le_fx_recipe post, none;
  dce_recipe(&post, LE_FX_OWNER_MONITOR, 1, &type, 1);
  dce_recipe(&none, LE_FX_OWNER_LANE, 0, NULL, 1);
  dce_put(e, LE_FX_OWNER_MONITOR, 0, 1, &post);
  dce_put(e, LE_FX_OWNER_LANE, 0, 1, gain ? &none : &post);
  enum { WARM = 24000, N = DCE_PRE + DCE_POST };
  const int from = WARM + phase;
  le_record_image image = heard_image(3, 1);
  float in[64];
  float out[2 * 64];
  for (int f = 0; f < from + N + 960;) {
    if (f == from) {
      CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    }
    if (f == from + DCE_PRE) {
      /* A take starts on its own source, with nothing to fade from: here
       * the input ahead of the entry, bit for bit. */
      const float* take =
          le_heard_plane(&e->heard[0][0], 0,
                         load_i32(&e->tracks[0].lanes[0].a_live));
      CHECK(take != NULL);
      int same = take != NULL;
      for (int i = 0; i < DCE_PRE && same && !gain; ++i) {
        same = take[i] == dce_take_tone(from + i);
      }
      CHECK(same);
      dce_put(e, LE_FX_OWNER_LANE, 0, 2, gain ? &post : &none);
    }
    if (f == from + N) CHECK(le_engine_record(e, 0) == LE_OK);
    const int to = f < from ? from : f < from + DCE_PRE ? from + DCE_PRE
                   : f < from + N ? from + N : from + N + 960;
    const int k = to - f < 64 ? to - f : 64;
    for (int i = 0; i < k; ++i) {
      in[i] = dce_take_tone(f + i);
    }
    le_engine_process(e, out, in, (uint32_t)k);
    f += k;
  }
  float* pl = NULL;
  float* pr = NULL;
  CHECK(le_heard_planes(e, 0, 0, load_i32(&e->tracks[0].lanes[0].a_live), &pl,
                        &pr));
  CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == N);
  memset(dce_y, 0, sizeof(dce_y));
  if (pl != NULL) memcpy(dce_y, pl, sizeof(dce_y));
  le_engine_destroy(e);
  le_test_trk_jobs_force = 0;
  return dce_band_peak(dce_y, N - 960, DCE_PRE);
}

/* ---- the tests ---- */

/* When in the tone an edit lands, in frames: the readings move with it. Of
 * 64 timings 37 frames apart these four are the worst: on every case of the
 * live table that reads over 2.0e-3 they give at least 75 % of the worst of
 * the 64 (96 % on average). Elsewhere they can read far less: 18 % on
 * one heard image, 21 % on a monitor, 22 % on an export. The readings in `dce_over` are the worst of the 64, which take
 * too long for CI. */
static const int dce_timings[] = {1739, 370, 777, 962};
enum { DCE_TIMINGS = (int)(sizeof(dce_timings) / sizeof(dce_timings[0])) };

/* What each edit may reach. A switch is a fade: DCE_SWITCH. An edit that puts
 * an entry in or drops one changes the sound at once: DCE_DROP. */
#define DCE_SWITCH 4.98e-3
#define DCE_DROP 1.25e-2

/* The edits that are over those bars, each with the worst of the 64 timings
 * here and, for comparison, before the Vinyl matched the Looper X (SEG-206).
 * They can be heard; an edit may not grow more than a tenth past what is
 * listed. Most change a Drive, whose sound comes or goes by more than a fade
 * hides, or move the Vinyl or what feeds it. The Vinyl's own Drive and Freq
 * glide over up to 250 ms, and their largest moves still read over the
 * switch's bar, well under before. */
static const struct {
  const char* name;
  const char* edit;
  double here;
  double before;
} dce_over[] = {
    {"lane [V,Drive] V", "off", 6.68e-02, 6.92e-02},
    {"lane [V,Drive] V", "on", 7.54e-02, 2.68e-01},
    {"lane [V,Drive] V", "off-on", 7.51e-02, 2.55e-01},
    {"lane [V,Drive] V", "delete", 3.02e-02, 3.02e-02},
    {"lane [V,Drive] V", "same", 7.63e-02, 2.87e-01},
    {"lane [V,Drive] V", "retype", 5.00e-02, 4.52e-02},
    {"lane [V,Drive] V", "retype2", 7.00e-02, 7.00e-02},
    {"lane [V,Drive] V", "retype3", 6.94e-02, 6.94e-02},
    {"lane [V,Drive] V", "back", 7.56e-02, 2.76e-01},
    {"lane [V,Drive] V", "reorder", 3.02e-02, 1.15e-01},
    {"lane [V,Drive] V", "insert", 7.65e-02, 2.50e-01},
    {"lane [V,Drive] V", "empty", 3.05e-02, 2.92e-02},
    {"lane [V,Drive] V", "ch off", 3.77e-02, 3.86e-02},
    {"lane [V,Drive] V", "ch on", 7.54e-02, 2.39e-01},
    {"lane [V,Drive] V", "set", 4.61e-02, 4.51e-02},
    {"lane [V,Drive] V", "count", 3.05e-02, 2.92e-02},
    {"lane [V,Drive] Dr", "off", 1.13e-02, 1.11e-02},
    {"lane [V,Drive] Dr", "on", 1.13e-02, 1.12e-02},
    {"lane [V,Drive] Dr", "off-on", 1.46e-02, 1.45e-02},
    {"lane [V,Drive] Dr", "on-off", 1.46e-02, 1.45e-02},
    {"lane [V,Drive] Dr", "delete", 2.37e-02, 2.35e-02},
    {"lane [V,Drive] Dr", "same", 2.26e-02, 2.23e-02},
    {"lane [V,Drive] Dr", "retype", 2.34e-02, 2.32e-02},
    {"lane [V,Drive] Dr", "retype2", 2.34e-02, 2.32e-02},
    {"lane [V,Drive] Dr", "retype3", 2.34e-02, 2.32e-02},
    {"lane [V,Drive] Dr", "back", 2.34e-02, 2.32e-02},
    {"lane [V,Drive] Dr", "reorder", 3.02e-02, 1.15e-01},
    {"lane [V,Drive] Dr", "insert", 2.44e-02, 2.41e-02},
    {"lane [V,Drive] Dr", "empty", 3.05e-02, 2.92e-02},
    {"lane [V,Drive] Dr", "ch off", 3.77e-02, 3.86e-02},
    {"lane [V,Drive] Dr", "ch on", 7.54e-02, 2.39e-01},
    {"lane [V,Drive] Dr", "set", 2.34e-02, 2.35e-02},
    {"lane [V,Drive] Dr", "count", 2.37e-02, 2.35e-02},
    {"lane [V,Pump] Pu", "reorder", 8.39e-02, 1.00e-01},
    {"lane [V,Pump] Pu", "ch on", 5.33e-03, 8.08e-02},
    {"lane [V,Slicer] Sl", "reorder", 6.36e-02, 1.92e-01},
    {"lane [V,Slicer] Sl", "ch on", 8.21e-03, 1.44e-01},
    {"lane [V,Doubl] Do", "reorder", 1.80e-02, 8.79e-02},
    {"lane [V,Doubl] Do", "ch on", 5.03e-03, 1.02e-01},
    {"lane [V,Octav] Oc", "reorder", 1.87e-02, 9.11e-02},
    {"lane [EQ,V] EQ", "retype", 3.59e-02, 3.60e-02},
    {"lane [EQ,V] EQ", "retype2", 6.59e-02, 5.84e-02},
    {"lane [EQ,V] EQ", "retype3", 5.11e-02, 4.98e-02},
    {"lane [EQ,V] EQ", "back", 4.62e-02, 5.35e-02},
    {"lane [EQ,V] EQ", "set", 4.74e-02, 4.81e-02},
    {"lane [V,V] 2nd", "reorder", 2.64e-02, 7.39e-02},
    {"lane [V,V] 2nd", "ch off", 1.82e-02, 1.87e-02},
    {"lane [V,V] 2nd", "ch on", 2.64e-02, 7.41e-02},
    {"lane V > track Dr", "off", 1.13e-02, 1.11e-02},
    {"lane V > track Dr", "on", 1.13e-02, 1.12e-02},
    {"lane V > track Dr", "off-on", 1.46e-02, 1.45e-02},
    {"lane V > track Dr", "on-off", 1.46e-02, 1.45e-02},
    {"lane V > track Dr", "delete", 2.37e-02, 2.35e-02},
    {"lane V > track Dr", "same", 2.26e-02, 2.23e-02},
    {"lane V > track Dr", "retype", 2.34e-02, 2.32e-02},
    {"lane V > track Dr", "retype2", 2.34e-02, 2.32e-02},
    {"lane V > track Dr", "retype3", 2.34e-02, 2.32e-02},
    {"lane V > track Dr", "back", 2.34e-02, 2.32e-02},
    {"lane V > track Dr", "insert", 2.44e-02, 2.41e-02},
    {"lane V > track Dr", "empty", 2.37e-02, 2.35e-02},
    {"lane V > track Dr", "ch off", 1.13e-02, 1.11e-02},
    {"lane V > track Dr", "ch on", 1.13e-02, 1.12e-02},
    {"lane V > track Dr", "set", 2.34e-02, 2.35e-02},
    {"lane V > track Dr", "count", 2.37e-02, 2.35e-02},
    {"lane V > all Dr", "off", 1.13e-02, 1.11e-02},
    {"lane V > all Dr", "on", 1.13e-02, 1.12e-02},
    {"lane V > all Dr", "off-on", 1.46e-02, 1.45e-02},
    {"lane V > all Dr", "on-off", 1.46e-02, 1.45e-02},
    {"lane V > all Dr", "delete", 2.37e-02, 2.35e-02},
    {"lane V > all Dr", "same", 2.26e-02, 2.23e-02},
    {"lane V > all Dr", "retype", 2.34e-02, 2.32e-02},
    {"lane V > all Dr", "retype2", 2.34e-02, 2.32e-02},
    {"lane V > all Dr", "retype3", 2.34e-02, 2.32e-02},
    {"lane V > all Dr", "back", 2.34e-02, 2.32e-02},
    {"lane V > all Dr", "insert", 2.44e-02, 2.41e-02},
    {"lane V > all Dr", "empty", 2.37e-02, 2.35e-02},
    {"lane V > all Dr", "ch off", 1.13e-02, 1.11e-02},
    {"lane V > all Dr", "ch on", 1.13e-02, 1.12e-02},
    {"lane V > all Dr", "set", 2.34e-02, 2.35e-02},
    {"lane V > all Dr", "count", 2.37e-02, 2.35e-02},
    {"lane V > output Dr", "off", 1.13e-02, 1.11e-02},
    {"lane V > output Dr", "on", 1.13e-02, 1.12e-02},
    {"lane V > output Dr", "off-on", 1.46e-02, 1.45e-02},
    {"lane V > output Dr", "on-off", 1.46e-02, 1.45e-02},
    {"lane V > output Dr", "delete", 2.37e-02, 2.35e-02},
    {"lane V > output Dr", "same", 2.26e-02, 2.23e-02},
    {"lane V > output Dr", "retype", 2.34e-02, 2.32e-02},
    {"lane V > output Dr", "retype2", 2.34e-02, 2.32e-02},
    {"lane V > output Dr", "retype3", 2.34e-02, 2.32e-02},
    {"lane V > output Dr", "back", 2.34e-02, 2.32e-02},
    {"lane V > output Dr", "insert", 2.44e-02, 2.41e-02},
    {"lane V > output Dr", "empty", 2.37e-02, 2.35e-02},
    {"lane V > output Dr", "ch off", 1.13e-02, 1.11e-02},
    {"lane V > output Dr", "ch on", 1.13e-02, 1.12e-02},
    {"lane V > output Dr", "set", 2.34e-02, 2.32e-02},
    {"lane V > output Dr", "count", 2.37e-02, 2.35e-02},
    {"printed, lane [V]", "off", 9.87e-03, 9.97e-03},
    {"printed, lane [V]", "off-on", 9.87e-03, 8.07e-02},
    {"printed, lane [V]", "ch off", 9.87e-03, 9.97e-03},
    {"printed, lane [V,EQ] EQ", "off", 9.90e-03, 8.10e-02},
    {"printed, lane [V,EQ] EQ", "off-on", 9.90e-03, 9.35e-02},
    {"printed, lane [V,EQ] EQ", "ch off", 9.90e-03, 9.92e-03},
    {"printed, track [V]", "off", 9.87e-03, 9.97e-03},
    {"printed, track [V]", "off-on", 9.87e-03, 8.07e-02},
    {"printed, track [V]", "ch off", 9.87e-03, 9.97e-03},
    {"printed, track [V,EQ] EQ", "off", 9.90e-03, 8.10e-02},
    {"printed, track [V,EQ] EQ", "off-on", 9.90e-03, 9.35e-02},
    {"printed, track [V,EQ] EQ", "ch off", 9.90e-03, 9.92e-03},
    {"image, Post [Dr]", "to clean", 1.01e-01, 1.05e-01},
    {"image, Post [Dr]", "to image", 1.02e-01, 1.06e-01},
    {"image, Post [Dr]", "away 20", 1.01e-01, 1.05e-01},
    {"image, Post [Dr]", "away 60", 1.02e-01, 1.05e-01},
    {"rendered lane [V,EQ] V", "set2", 1.44e-02, 1.44e-02},
    {"rendered lane [V,EQ] V", "source", 6.96e-02, 9.00e-02},
    {"rendered lane [V,EQ] EQ", "set2", 1.42e-02, 1.42e-02},
    {"rendered lane [V,EQ] EQ", "source", 6.96e-02, 9.00e-02},
    {"lane V > empty track, Drive", "first", 2.38e-02, 2.35e-02},
    {"lane V > empty track, Distortion", "first", 1.75e-02, 1.75e-02},
    {"lane V > empty track, Vinyl", "first", 2.37e-02, 1.07e-01},
    {"lane V > empty all tracks, Drive", "first", 2.38e-02, 2.35e-02},
    {"lane V > empty all tracks, Distortion", "first", 1.75e-02, 1.75e-02},
    {"lane V > empty all tracks, Vinyl", "first", 2.37e-02, 1.07e-01},
    {"lane V > empty output, Drive", "first", 2.38e-02, 2.35e-02},
    {"lane V > empty output, Distortion", "first", 1.75e-02, 1.75e-02},
    {"lane V > empty output, Vinyl", "first", 2.37e-02, 1.07e-01},
    {"Drive after a Vinyl, 20 ms apart", "on-off-on", 1.52e-02, 1.50e-02},
    {"Drive after a Vinyl, 60 ms apart", "on-off-on", 1.21e-02, 1.20e-02},
    {"the Vinyl, 60 ms apart", "on-off-on", 5.82e-03, 8.08e-02},
    {"bounced, rendered [EQ]", "set2", 1.42e-02, 1.42e-02},
    {"lane [V]", "Drive 40 to 100 %", 7.69e-03, 6.11e-02},
    {"lane [V]", "Freq 251 to 5000 Hz", 1.16e-02, 7.83e-02},
    {"bounced, Drive", "off, printed", 2.37e-02, 2.35e-02},
    {"printed, lane [V]", "entry level 100 to 30 %", 9.87e-03, 2.75e-02},
    {"printed, lane [V]", "Drive 100 to 0 %", 9.87e-03, 1.01e-02},
    {"printed, lane [V]", "Drive 100 to 90 %", 9.87e-03, 8.00e-02},
    {"printed, lane [V]", "Drive 40 to 100 %", 5.98e-03, 8.08e-02},
    {"printed, lane [V]", "Freq 251 to 5000 Hz", 9.87e-03, 1.51e-02},
    {"lane [EQ left, V] Mono, Drive 100 %", "on", 5.02e-03, 7.82e-02},
    {"lane [EQ left, V] Mono, Drive 100 %", "off-on", 5.02e-03, 7.82e-02},
};

static double dce_bar(int edit) {
  switch (edit) {
    case DCE_OFF: case DCE_ON: case DCE_OFF_ON: case DCE_ON_OFF:
    case DCE_CHAIN_OFF: case DCE_CHAIN_ON: return DCE_SWITCH;
    default: return DCE_DROP;
  }
}

static void dce_check(const char* name, const char* edit, double got,
                      double bar) {
  for (size_t i = 0; i < sizeof(dce_over) / sizeof(dce_over[0]); ++i) {
    if (strcmp(dce_over[i].name, name) == 0 &&
        strcmp(dce_over[i].edit, edit) == 0) {
      bar = 1.1 * dce_over[i].here;
    }
  }
  if (got > bar) printf("  %s, %s: %.2e over %.2e\n", name, edit, got, bar);
  CHECK(got <= bar);
}

static const char* dce_kind(int32_t type) {
  switch (type) {
    case LE_FX_DRIVE: return "Drive";
    case LE_FX_TREMOLO: return "Tremolo";
    case LE_FX_OCTAVER: return "Octaver";
    case LE_FX_REVERB: return "Reverb";
    case LE_FX_EQ: return "EQ";
    case LE_FX_COMPRESSOR: return "Compressor";
    case LE_FX_HP_GATE: return "HP/Gate";
    case LE_FX_DOUBLER: return "Doubler";
    case LE_FX_OVERDRIVE: return "Overdrive";
    case LE_FX_DISTORTION: return "Distortion";
    case LE_FX_VINYL: return "Vinyl";
    case LE_FX_PUMPER: return "Pumper";
    case LE_FX_AMP_CAB: return "Amp";
    default: return "?";
  }
}

/* [got] = the worst of [call] over dce_timings, [phase] each in turn. */
#define DCE_WORST(got, call)                  \
  double got = 0.0;                           \
  for (int k_ = 0; k_ < DCE_TIMINGS; ++k_) {  \
    const int phase = dce_timings[k_];        \
    got = fmax(got, (call));                  \
  }

static void dce_table(const dce_case* cases, int n, int from, int step) {
  for (int i = from; i < n; i += step) {
    const dce_case* c = &cases[i];
    for (int k = 0; k < DCE_EDITS; ++k) {
      if (!dce_applies(c, k)) continue;
      DCE_WORST(got, dce_run(c, k, 0, phase));
      dce_check(c->name, dce_edit_names[k], got, dce_bar(k));
    }
  }
}

/* The live table in parts, one a test, so the suite's shards share it. */
#define DCE_LIVE(k)                          \
  static void test_dc_edits_live_##k(void) { \
    printf("test_dc_edits_live_" #k "\n");   \
    dce_table(dce_cases, DCE_CASES, k, 10);  \
  }
DCE_LIVE(0)
DCE_LIVE(1)
DCE_LIVE(2)
DCE_LIVE(3)
DCE_LIVE(4)
DCE_LIVE(5)
DCE_LIVE(6)
DCE_LIVE(7)
DCE_LIVE(8)
DCE_LIVE(9)

/* A Vinyl with its noise at 0 % prints, and so does a track over one: the
 * edits that leave a print, and the two that land on none (the entry or the
 * chain was off) and start one. */
static void test_dc_edits_printed(void) {
  printf("test_dc_edits_printed\n");
  static const int edits[] = {DCE_OFF,    DCE_OFF_ON,    DCE_DELETE,
                              DCE_RETYPE, DCE_CHAIN_OFF, DCE_CHAIN_ON};
  static const char* const names[] = {"lane [V]", "lane [V,EQ] EQ", "track [V]",
                                      "track [V,EQ] EQ", "lane V > track EQ",
                                      "lane V > track HP"};
  int ran = 0;
  for (int i = 0; i < DCE_CASES; ++i) {
    const dce_case* c = &dce_cases[i];
    for (int n = 0; n < 6; ++n) {
      if (strcmp(names[n], c->name) != 0) continue;
      for (int k = 0; k < 6; ++k) {
        double got = 0.0;
        for (int p = 0; p < DCE_TIMINGS; ++p) {
          got = fmax(got, dce_run(c, edits[k], LE_CACHE_DEFAULT_CAP_BYTES,
                                  dce_timings[p]));
          if (edits[k] != DCE_CHAIN_ON) CHECK(dce_printed);
        }
        char name[64];
        snprintf(name, sizeof(name), "printed, %s", c->name);
        dce_check(name, dce_edit_names[edits[k]], got, dce_bar(edits[k]));
        ++ran;
      }
    }
  }
  CHECK(ran == 36);
}

static void test_dc_edits_monitor(void) {
  printf("test_dc_edits_monitor\n");
  dce_table(dce_monitor_cases, 3, 0, 1);
}

/* A lane's source switches between its image and its clean take. Through a
 * Post Drive the two sound different, offset or not. */
static void test_dc_edits_heard_source(void) {
  printf("test_dc_edits_heard_source\n");
  for (int i = 0; i < DCE_HEARD_CASES; ++i) {
    const dce_heard* c = &dce_heard_cases[i];
    for (int k = 0; k < DCE_HEARD_EDITS; ++k) {
      DCE_WORST(got, dce_heard_run(c, k, phase));
      dce_check(c->name, dce_heard_names[k], got, DCE_SWITCH);
    }
  }
}

/* A take whose lane loses its last Post entry, or gains its first, fades from
 * the one source to the other (SEG-198). At these timings, the worst of the
 * tone's 48 for each kind in turn, a step reads 2.7e-2 with a Drive, 9.9e-3
 * with a Vinyl and 1.4e-2 with a Wah. */
static void test_dc_edits_take_source(void) {
  printf("test_dc_edits_take_source\n");
  static const char* const names[] = {"loses its Post entry",
                                      "gains a Post entry"};
  static const int32_t kinds[] = {LE_FX_DRIVE, LE_FX_VINYL, LE_FX_WAH};
  static const int timings[] = {1752, 1755, 1768};
  for (int gain = 0; gain < 2; ++gain) {
    for (int k = 0; k < 3; ++k) {
      const double got = dce_take_run(kinds[k], gain, 0, timings[k]);
      dce_check("a take", names[gain], got, DCE_SWITCH);
    }
  }
}

/* The same over every built-in kind, at one timing. */
static void test_dc_edits_take_source_kinds(void) {
  printf("test_dc_edits_take_source_kinds\n");
  for (int32_t type = LE_FX_NONE + 1; type < LE_FX_WIDTHS; ++type) {
    if (type == LE_FX_PLUGIN) continue;
    for (int gain = 0; gain < 2; ++gain) {
      const double got = dce_take_run(type, gain, 0, dce_timings[0]);
      if (got > DCE_SWITCH) printf("  kind %d, gain %d: %.2e\n", type, gain, got);
      CHECK(got <= DCE_SWITCH);
    }
  }
}

/* The chains run as jobs on workers, or all on the callback: one take. */
static void test_dc_edits_take_source_jobs(void) {
  printf("test_dc_edits_take_source_jobs\n");
  static float y[DCE_PRE + DCE_POST];
  static const int32_t kinds[] = {LE_FX_DRIVE, LE_FX_VINYL};
  for (int k = 0; k < 2; ++k) {
    for (int gain = 0; gain < 2; ++gain) {
      dce_take_run(kinds[k], gain, 0, dce_timings[0]);
      memcpy(y, dce_y, sizeof(y));
      dce_take_run(kinds[k], gain, 2, dce_timings[0]);
      CHECK(memcmp(y, dce_y, sizeof(y)) == 0);
    }
  }
}

static void test_dc_edits_rendered(void) {
  printf("test_dc_edits_rendered\n");
  static const char* const at[] = {
      "rendered lane [V,EQ] V", "rendered lane [V,EQ] EQ",
      "rendered output [V,EQ] V", "rendered output [V,EQ] EQ"};
  for (int i = 0; i < 4; ++i) {
    const int output = i / 2;
    for (int k = 0; k < DCE_R_EDITS - output; ++k) {
      const int drops = k == DCE_R_RETYPE || k == DCE_R_RETYPE2 ||
                        k == DCE_R_EMPTY;
      DCE_WORST(got, dce_render_run(output, i % 2, k, NULL, phase));
      dce_check(at[i], dce_render_names[k], got, drops ? DCE_DROP : DCE_SWITCH);
    }
  }
}

/* The first effect of an empty chain after a Vinyl's. An entry that goes in
 * changes the sound at once where it drives it (the Drive, the Distortion):
 * the bar of an edit that inserts. */
static void test_dc_edits_first_effect(void) {
  printf("test_dc_edits_first_effect\n");
  static const char* const at[] = {"track", "all tracks", "output"};
  static const int owners[] = {LE_FX_OWNER_TRACK, LE_FX_OWNER_ALL_TRACKS,
                               LE_FX_OWNER_OUTPUT};
  static const int32_t kinds[] = {
      LE_FX_EQ,      LE_FX_HP_GATE,    LE_FX_DRIVE,   LE_FX_OVERDRIVE,
      LE_FX_AMP_CAB, LE_FX_DISTORTION, LE_FX_PUMPER,  LE_FX_OCTAVER,
      LE_FX_REVERB,  LE_FX_COMPRESSOR, LE_FX_VINYL};
  for (size_t o = 0; o < 3; ++o) {
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
      char name[64];
      snprintf(name, sizeof(name), "lane V > empty %s, %s", at[o],
               dce_kind(kinds[k]));
      DCE_WORST(got, dce_first_run(owners[o], kinds[k], phase));
      dce_check(name, "first", got, DCE_DROP);
    }
  }
}

/* On, off and on again, each [gap] frames after the last. */
static void test_dc_edits_third_switch(void) {
  printf("test_dc_edits_third_switch\n");
  static const int32_t kinds[] = {LE_FX_EQ,      LE_FX_HP_GATE, LE_FX_TREMOLO,
                                  LE_FX_DOUBLER, LE_FX_PUMPER,  LE_FX_DRIVE,
                                  LE_FX_NONE};
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    for (int gap = 960; gap <= 2880; gap += 1920) {
      char name[64];
      if (kinds[k] == LE_FX_NONE) {
        snprintf(name, sizeof(name), "the Vinyl, %d ms apart", gap / 48);
      } else {
        snprintf(name, sizeof(name), "%s after a Vinyl, %d ms apart",
                 dce_kind(kinds[k]), gap / 48);
      }
      DCE_WORST(got, dce_third_run(kinds[k], gap, phase));
      dce_check(name, "on-off-on", got,
                DCE_SWITCH);
    }
  }
}

/* A bounced Vinyl track: its take holds no offset, so effects go in and out
 * of its chain as over any take, live, from a print and in the stem rendered
 * for export. */
static void test_dc_edits_bounced(void) {
  printf("test_dc_edits_bounced\n");
  static const int32_t kinds[] = {LE_FX_HP_GATE, LE_FX_EQ, LE_FX_OVERDRIVE,
                                  LE_FX_DRIVE};
  for (int k = 0; k < 4; ++k) {
    char name[64];
    snprintf(name, sizeof(name), "bounced, %s", dce_kind(kinds[k]));
    DCE_WORST(in, dce_bounced_run(kinds[k], 0, 0, phase));
    dce_check(name, "first", in, DCE_DROP);
    DCE_WORST(off, dce_bounced_run(kinds[k], 1, 0, phase));
    /* A Drive off changes the sound itself. */
    dce_check(name, "off", off,
              kinds[k] == LE_FX_DRIVE ? DCE_DROP : DCE_SWITCH);
    DCE_WORST(printed, dce_bounced_run(kinds[k], 1, LE_CACHE_DEFAULT_CAP_BYTES,
                                       phase));
    dce_check(name, "off, printed", printed,
              kinds[k] == LE_FX_DRIVE ? DCE_DROP : DCE_SWITCH);
  }
  static float take[DCE_LOOP];
  le_engine_destroy(dce_bounced(0, take));
  for (int k = 0; k < DCE_R_SOURCE; ++k) {
    DCE_WORST(got, dce_render_run(0, 1, k, take, phase));
    dce_check("bounced, rendered [EQ]", dce_render_names[k], got,
              k == DCE_R_OFF || k == DCE_R_ON || k == DCE_R_CHAIN_OFF
                  ? DCE_SWITCH
                  : DCE_DROP);
  }
}

/* A lane Vinyl at Drive [drive] and Freq [freq], as instance [id]. */
static void dce_vinyl_at(le_engine* e, uint32_t rev, uint64_t id, float drive,
                         float freq) {
  le_fx_recipe r;
  dce_recipe(&r, LE_FX_OWNER_LANE, 1, dce_vinyl, id);
  r.params[0][0] = drive;
  r.params[0][1] = freq;
  dce_put(e, LE_FX_OWNER_LANE, 0, rev, &r);
}

/* A preset loaded over a Vinyl, a print and a bounce start at the Vinyl's
 * settings: bit for bit what they are when no other setting was ever there.
 * The bounce starts while the live Vinyl still glides. */
static void test_dc_edits_vinyl_starts(void) {
  printf("test_dc_edits_vinyl_starts\n");
  static float y[2][DCE_LOOP];
  for (int how = 0; how < 3; ++how) {
    for (int k = 0; k < 2; ++k) {
      le_engine* e = dce_engine(how == 1 ? LE_CACHE_DEFAULT_CAP_BYTES : 0);
      dce_live_input = 0;
      dce_vinyl_at(e, 1, 1, k ? 0.3f : 1.0f, k ? 0.8f : 0.35f);
      dce_play(e, NULL, how == 2 ? 2 * DCE_LOOP : 640);
      dce_vinyl_at(e, 2, how == 0 ? 2 : 1, 0.3f, 0.8f);
      if (how == 0) {
        dce_play(e, y[k], DCE_LOOP);
      } else if (how == 1) {
        dce_print(e, 0, 1);
        CHECK(dce_prints(e));
        dce_play(e, NULL, DCE_LOOP - cache_master_pos(e));
        dce_play(e, y[k], DCE_LOOP);
        CHECK(dce_prints(e));
      } else {
        const uint32_t job = bb_render(e, 0x1);
        const le_mix_settings two = bb_lanes(1, 2);
        CHECK(bb_bounce(e, job, 1, &two) == LE_OK);
        CHECK(atomic_load(&e->tracks[1].lanes[0].a_len) == DCE_LOOP);
        memcpy(y[k], bb_live(e, 1, 0), sizeof(y[k]));
      }
      le_engine_destroy(e);
    }
    double peak = 0.0;
    for (int i = 0; i < DCE_LOOP; ++i) peak = fmax(peak, fabs((double)y[0][i]));
    CHECK(peak > 0.01);
    CHECK(memcmp(y[0], y[1], sizeof(y[0])) == 0);
  }
}

/* An exported stem starts at the settings its take was armed with, and a
 * knob moved during the take glides in it as it did live. */
static void test_dc_edits_vinyl_export(void) {
  printf("test_dc_edits_vinyl_export\n");
  enum { CAP = 2 * DCE_LOOP };
  static float tone[CAP], live[CAP], stem[CAP];
  for (int i = 0; i < CAP; ++i) {
    tone[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * i / 48000.0));
  }
  const char* dir = heard_perf_dir("dc-edits-export");
  char path[760];
  snprintf(path, sizeof(path), "%s/tone.wav", dir);
  test_write_wav_mono(path, tone, DCE_LOOP, 48000);
  char manifest[1200];
  snprintf(manifest, sizeof(manifest),
           "{\"sample_rate\":48000,\"capture_frames\":%d,\"armSnapshot\":{"
           "\"followOutput\":false,\"captureBus\":0,\"captureMask\":3,"
           "\"outputEnabledMask\":3,\"tracks\":[{\"channel\":0,\"volume\":1,"
           "\"muted\":false,\"lanes\":[{\"lane\":0,\"pcmRef\":\"tone.wav\","
           "\"effects\":[{\"type\":%d,\"enabled\":true,\"placement\":\"pre\","
           "\"params\":[1,0.8,0,0.9]}],\"outputMask\":3}]}]}}",
           CAP, LE_FX_VINYL);
  test_write_manifest(dir, manifest);
  snprintf(path, sizeof(path), "%s/events.log", dir);
  FILE* f = fopen(path, "wb");
  CHECK(f != NULL);
  if (f == NULL) return;
  test_write_log_header(f, 48000, LE_TEST_EVENTS_VERSION);
  const float low = 0.2f;
  int32_t bits;
  memcpy(&bits, &low, sizeof(bits));
  test_write_log_entry(
      f, DCE_LOOP,
      (le_command){.code = LE_PLOG_SET_LANE_FX_PARAM,
                   .fx = {.channel = 0, .lane = 0,
                          .index = LE_PLOG_FX_PARAM_PACK(0, 0), .type = bits}});
  fclose(f);
  le_engine* e = le_engine_create();
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 10000);
  CHECK(test_read_wet_stem(dir, 0, stem, CAP) == CAP);
  le_engine_destroy(e);
  /* The same Vinyl played by itself, its knob moved at the same frame. */
  float p[LE_FX_PARAMS] = {1.0f, 0.8f, 0.0f, 0.9f};
  le_fx_state* fx = dyn_state(LE_FX_VINYL, 48000);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_VINYL, p, 48000, tone, live, NULL, DCE_LOOP, &clock);
  p[0] = low;
  dyn_run(fx, LE_FX_VINYL, p, 48000, tone + DCE_LOOP, live + DCE_LOOP, NULL,
          DCE_LOOP, &clock);
  dyn_free(fx);
  const float before = cache_max_diff(live, stem, DCE_LOOP, 0);
  const float after = cache_max_diff(live, stem, CAP, DCE_LOOP);
  printf("  stem minus live: %g from the start, %g after the move\n", before,
         after);
  CHECK(before < CACHE_TOL);
  CHECK(after < CACHE_TOL);
}

/* An entry's level, a mute and Cut, and the Vinyl's own Drive and Freq, which
 * glide (a full sweep in 250 ms). */
static void test_dc_edits_moves(void) {
  printf("test_dc_edits_moves\n");
  for (int k = 0; k < DCE_MOVES; ++k) {
    DCE_WORST(got, dce_move_run(k, 0, phase));
    dce_check("lane [V]", dce_move_names[k], got, DCE_SWITCH);
    DCE_WORST(printed, dce_move_run(k, LE_CACHE_DEFAULT_CAP_BYTES, phase));
    dce_check("printed, lane [V]", dce_move_names[k], printed, DCE_SWITCH);
  }
}

/* A Vinyl that hears one side, or the two mixed, learns the offset of what it
 * hears while it runs unheard, and fades in without a step. */
static void test_dc_edits_input_choice(void) {
  printf("test_dc_edits_input_choice\n");
  static const char* const modes[] = {"Stereo", "Left", "Right", "Mono"};
  for (int mode = 0; mode < 4; ++mode) {
    for (int full = 0; full < 2; ++full) {
      char name[64];
      snprintf(name, sizeof(name), "lane [EQ left, V] %s, Drive %d %%",
               modes[mode], full ? 100 : 40);
      DCE_WORST(on, dce_input_run(mode, full ? 1.0f : 0.4f, 0, phase));
      dce_check(name, "on", on, DCE_SWITCH);
      DCE_WORST(again, dce_input_run(mode, full ? 1.0f : 0.4f, 1, phase));
      dce_check(name, "off-on", again, DCE_SWITCH);
    }
  }
}
