/* Chain edits while the signal carries a DC offset (SEG-206).
 *
 * The Vinyl's output carries its rectifier's DC, as the Looper X's does, so
 * any edit that moves the DC quickly is heard as a thump. One table covers
 * every edit at every place a chain can stand, with the Vinyl in the edited
 * chain or in one before it, played live and with the print cache on. Each
 * reading is the 20-150 Hz peak after the edit over a held 1 kHz tone. */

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

static void dce_play(le_engine* e, float* y, int n) {
  static float scratch[64];
  static int64_t at = 0;
  float in[64] = {0};
  for (int f = 0; f < n; f += 64) {
    const int k = n - f < 64 ? n - f : 64;
    for (int i = 0; i < k && dce_live_input; ++i, ++at) {
      in[i] = (float)(0.25 * sin(2.0 * M_PI * (double)(at % 48) / 48.0));
    }
    le_engine_process(e, y != NULL ? y + f : scratch, in, (uint32_t)k);
  }
}

/* A loop of a 1 kHz tone at 0.25, with [cap] bytes of print cache. */
static le_engine* dce_engine(int64_t cap) {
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
  dce_play(e, NULL, 24000);
  if (cap > 0) {
    /* Time for whatever can print to print, and to engage at a loop top. */
    le_lane_cache_info info;
    for (int k = 0; k < 40; ++k) {
      le_engine_get_lane_cache(e, 0, 0, &info);
      le_engine_get_track_cache(e, 0, &info);
      dce_play(e, NULL, DCE_LOOP / 4);
      test_sleep_ms(2);
    }
  }
  dce_play(e, NULL, 4800 + phase);
  dce_play(e, dce_y, DCE_PRE);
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

static double dce_heard_run(const dce_heard* c, int edit) {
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
  for (int k = 0; k < 2; ++k) dce_heard_play(e, NULL, 14400);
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
  CHECK(!e->heard[0][0].low.on);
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
 * event log: the rendered stem's 20-150 Hz peak. */
static double dce_render_run(int output, int at, int edit) {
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
  test_write_wav_mono(path, tone, DCE_LOOP, 48000);
  snprintf(path, sizeof(path), "%s/heard.wav", dir);
  heard_write_wav_stereo(path, pairs, DCE_LOOP, 48000);
  le_fx_recipe r;
  const int32_t t[2] = {LE_FX_VINYL, LE_FX_EQ};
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
    case DCE_R_OFF: dce_log_fx(f, DCE_PRE, output, enable, at, 0); break;
    case DCE_R_ON: dce_log_fx(f, DCE_PRE, output, enable, at, 1); break;
    case DCE_R_RETYPE: case DCE_R_RETYPE2:
      dce_log_fx(f, DCE_PRE, output, set, at, LE_FX_OVERDRIVE);
      if (edit == DCE_R_RETYPE2) {
        dce_log_fx(f, DCE_PRE + 960, output, set, at, LE_FX_DISTORTION);
      }
      break;
    case DCE_R_EMPTY:
      test_write_log_entry(
          f, DCE_PRE,
          (le_command){.code = output ? LE_CMD_SET_OUTPUT_FX_COUNT
                                      : LE_CMD_SET_LANE_FX_COUNT,
                       .fxcount = {.channel = 0, .lane = 0, .count = at}});
      break;
    case DCE_R_CHAIN_OFF:
      if (output) {
        test_write_log_entry(
            f, DCE_PRE,
            (le_command){.code = LE_PLOG_SET_OUTPUT_FX_CHAIN_ENABLED,
                         .arg_i = 0, .arg_f = 0.0f});
      } else {
        test_write_log_entry(
            f, DCE_PRE,
            (le_command){.code = LE_PLOG_SET_LANE_FX_CHAIN_ENABLED,
                         .lanef = {.channel = 0, .lane = 0, .value = 0.0f}});
      }
      break;
    default:
      test_write_log_entry(f, DCE_PRE,
                           (le_command){.code = LE_PLOG_HEARD_SOURCE,
                                        .lanei = {0, 0, 0}});
      test_write_log_entry(f, DCE_PRE + 2880,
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
  return dce_band_peak(dce_y, CAP, DCE_PRE);
}

/* ---- the tests ---- */

/* What each edit may reach. A switch is a fade: DCE_SWITCH. An edit that
 * drops an entry stops its sound at once, offset or not: DCE_DROP. */
#define DCE_SWITCH 4.98e-3
#define DCE_DROP 1.25e-2

/* The cells where the sound after the edited entry changes with it, offset
 * or not (a Drive or a Vinyl bends what it is fed), or where the running
 * sound is near the bar itself (the Doubler's moving delays, the Pumper's
 * duck). */
static const struct {
  const char* name;
  uint32_t edits; /* bit k: edit k */
  double bar;
} dce_over[] = {
    {"lane [V,Drive] V",
     1u << DCE_OFF | 1u << DCE_ON | 1u << DCE_OFF_ON | 1u << DCE_SAME |
         1u << DCE_RETYPE2 | 1u << DCE_RETYPE3 | 1u << DCE_RETYPE_BACK |
         1u << DCE_INSERT | 1u << DCE_CHAIN_OFF,
     1.1e-1},
    {"lane [V,Drive] Dr", 1u << DCE_CHAIN_OFF, 2.1e-2},
    {"lane [V,Slicer] Sl", 1u << DCE_REORDER, 5.0e-2},
    {"lane [EQ,V] EQ",
     1u << DCE_RETYPE | 1u << DCE_RETYPE2 | 1u << DCE_RETYPE3 | 1u << DCE_SET,
     4.0e-2},
    {"lane [V,V] 2nd", 1u << DCE_CHAIN_OFF, 1.6e-2},
    {"lane [V,Pump] Pu", 1u << DCE_OFF_ON, 5.5e-3},
    {"lane [V,Doubl] Do",
     1u << DCE_OFF | 1u << DCE_OFF_ON | 1u << DCE_CHAIN_OFF |
         1u << DCE_CHAIN_ON,
     7.5e-3},
};

static double dce_bar(const char* name, int edit) {
  for (size_t i = 0; i < sizeof(dce_over) / sizeof(dce_over[0]); ++i) {
    if (strcmp(dce_over[i].name, name) == 0 && (dce_over[i].edits >> edit & 1u)) {
      return dce_over[i].bar;
    }
  }
  switch (edit) {
    case DCE_OFF: case DCE_ON: case DCE_OFF_ON: case DCE_ON_OFF:
    case DCE_CHAIN_OFF: case DCE_CHAIN_ON: return DCE_SWITCH;
    default: return DCE_DROP;
  }
}

static void dce_check(const char* name, const char* edit, double got,
                      double bar) {
  if (got > bar) printf("  %s, %s: %.2e over %.2e\n", name, edit, got, bar);
  CHECK(got <= bar);
}

static void dce_live_cases(int part, int parts) {
  for (int i = part; i < DCE_CASES; i += parts) {
    const dce_case* c = &dce_cases[i];
    for (int k = 0; k < DCE_EDITS; ++k) {
      if (!dce_applies(c, k)) continue;
      dce_check(c->name, dce_edit_names[k], dce_run(c, k, 0, 0),
                dce_bar(c->name, k));
    }
  }
}

static void test_dc_edits_live_a(void) {
  printf("test_dc_edits_live_a\n");
  dce_live_cases(0, 3);
}
static void test_dc_edits_live_b(void) {
  printf("test_dc_edits_live_b\n");
  dce_live_cases(1, 3);
}
static void test_dc_edits_live_c(void) {
  printf("test_dc_edits_live_c\n");
  dce_live_cases(2, 3);
}

/* With the print cache on, a chain the offset reaches plays live, so its
 * edits read the same; and the edits that start and stop a print do too. */
static void test_dc_edits_printed(void) {
  printf("test_dc_edits_printed\n");
  static const int edits[] = {DCE_OFF, DCE_OFF_ON, DCE_DELETE, DCE_RETYPE,
                              DCE_CHAIN_OFF, DCE_CHAIN_ON};
  static const char* const names[] = {"lane [V]", "lane [V,EQ] EQ", "track [V]",
                                      "track [V,EQ] EQ", "lane V > track EQ",
                                      "lane V > track HP"};
  for (int i = 0; i < DCE_CASES; ++i) {
    const dce_case* c = &dce_cases[i];
    for (int n = 0; n < 6; ++n) {
      if (strcmp(names[n], c->name) != 0) continue;
      for (int k = 0; k < 6; ++k) {
        dce_check(c->name, dce_edit_names[edits[k]],
                  dce_run(c, edits[k], LE_CACHE_DEFAULT_CAP_BYTES, 0),
                  dce_bar(c->name, edits[k]));
      }
    }
  }
}

static void test_dc_edits_monitor(void) {
  printf("test_dc_edits_monitor\n");
  for (int i = 0; i < 3; ++i) {
    const dce_case* c = &dce_monitor_cases[i];
    for (int k = 0; k < DCE_EDITS; ++k) {
      if (!dce_applies(c, k)) continue;
      dce_check(c->name, dce_edit_names[k], dce_run(c, k, 0, 0),
                dce_bar(c->name, k));
    }
  }
}

/* A lane's source switches between its image and its clean take. Through a
 * Post Drive the two sound different, offset or not. */
static void test_dc_edits_heard_source(void) {
  printf("test_dc_edits_heard_source\n");
  for (int i = 0; i < DCE_HEARD_CASES; ++i) {
    const dce_heard* c = &dce_heard_cases[i];
    for (int k = 0; k < DCE_HEARD_EDITS; ++k) {
      dce_check(c->name, dce_heard_names[k], dce_heard_run(c, k),
                c->t[0] == LE_FX_DRIVE ? 1.15e-1 : DCE_SWITCH);
    }
  }
}

static void test_dc_edits_rendered(void) {
  printf("test_dc_edits_rendered\n");
  for (int i = 0; i < 4; ++i) {
    const int output = i / 2;
    for (int k = 0; k < DCE_R_EDITS - output; ++k) {
      const int drops = k == DCE_R_RETYPE || k == DCE_R_RETYPE2 ||
                        k == DCE_R_EMPTY;
      dce_check(output ? "rendered output" : "rendered lane",
                dce_render_names[k], dce_render_run(output, i % 2, k),
                drops ? DCE_DROP : DCE_SWITCH);
    }
  }
}
