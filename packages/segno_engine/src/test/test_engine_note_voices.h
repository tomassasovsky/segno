/* SEG-341: what each device says a note will add to its voices, and the timer
 * that tells the voices' time from the effects'. Included from
 * test_engine_core.c after test_engine_rack.h. */

typedef struct nvo_case {
  int32_t device;
  int32_t param[2]; /* -1: none */
  float value[2];
  int32_t each; /* the voices of its first note */
  int32_t second; /* those a second key adds */
  int32_t key;    /* that key; 0: 64 */
  int32_t bare;   /* no samples */
} nvo_case;

/* The bus's device, its slot 0 set up with the case's parameters. */
static void* nvo_device(le_engine* e, const nvo_case* c) {
  const le_inst_device* dv = le_inst_device_find(c->device);
  float v[LE_INST_DEVICE_MAX_PARAMS];
  for (int32_t p = 0; p < dv->params; ++p) v[p] = dv->def(p);
  for (int32_t i = 0; i < 2; ++i) {
    if (c->param[i] >= 0) v[c->param[i]] = c->value[i];
  }
  if (!c->bare) ins_device_samples(e, 0, c->device);
  CHECK(le_engine_set_instrument_device(e, 0, c->device, v) == LE_OK);
  ins_pump(e, 480, 32, NULL);
  return le_instruments_device(e, c->device, 0);
}

/* A note adds the voices the device says, at once and once its block has run,
 * and none where it takes over the ones that play. */
static void test_devices_say_what_a_note_adds(void) {
  printf("test_devices_say_what_a_note_adds\n");
  static const nvo_case cases[] = {
      {LE_INST_DEVICE_DRIFT, {LE_DRIFT_VOICE_MODE, -1}, {0.0f}, 1, 1},
      {LE_INST_DEVICE_DRIFT, {LE_DRIFT_VOICE_MODE, -1}, {1.0f}, 4, 0},
      {LE_INST_DEVICE_DRIFT, {LE_DRIFT_VOICE_MODE, -1}, {2.0f}, 2, 2},
      {LE_INST_DEVICE_DRIFT, {LE_DRIFT_VOICE_MODE, -1}, {3.0f}, 4, 4},
      {LE_INST_DEVICE_OPERATOR, {-1, -1}, {0.0f}, 1, 1},
      {LE_INST_DEVICE_OPERATOR, {LE_OPERATOR_SPREAD, -1}, {50.0f}, 2, 2},
      {LE_INST_DEVICE_OPERATOR, {LE_OPERATOR_VOICES, LE_OPERATOR_GLIDE_ON}, {0.0f, 1.0f}, 1, 0},
      {LE_INST_DEVICE_MELD, {LE_MELD_MONO_POLY, LE_MELD_UNISON}, {1.0f, 2.0f}, 3, 3},
      {LE_INST_DEVICE_MELD, {LE_MELD_MONO_POLY, LE_MELD_MONO_LEGATO}, {0.0f, 1.0f}, 1, 0},
      {LE_INST_DEVICE_ANALOG, {LE_ANALOG_POLYPHONY, -1}, {3.0f}, 1, 1},
      {LE_INST_DEVICE_ANALOG, {LE_ANALOG_POLYPHONY, LE_ANALOG_UNISON_ON}, {3.0f, 1.0f}, 2, 2},
      {LE_INST_DEVICE_ANALOG, {LE_ANALOG_POLYPHONY, -1}, {0.0f}, 1, 0},
      {LE_INST_DEVICE_ELECTRIC, {-1, -1}, {0.0f}, 1, 1},
      {LE_INST_DEVICE_TENSION, {LE_TENSION_POLYPHONY, -1}, {3.0f}, 1, 1},
      {LE_INST_DEVICE_TENSION, {LE_TENSION_POLYPHONY, -1}, {0.0f}, 1, 0},
      {LE_INST_DEVICE_COLLISION, {LE_COLLISION_POLYPHONY, -1}, {3.0f}, 1, 1},
      {LE_INST_DEVICE_COLLISION, {LE_COLLISION_POLYPHONY, -1}, {0.0f}, 1, 0},
      {LE_INST_DEVICE_WAVETABLE, {LE_WT_MONO_POLY, -1}, {1.0f}, 1, 1},
      {LE_INST_DEVICE_WAVETABLE, {LE_WT_MONO_POLY, -1}, {0.0f}, 1, 0},
      {LE_INST_DEVICE_SAMPLER, {LE_SMP_VOICES, -1}, {7.0f}, 1, 1},
      {LE_INST_DEVICE_SAMPLER, {LE_SMP_VOICES, LE_SMP_SPREAD}, {7.0f, 50.0f}, 2, 2},
      {LE_INST_DEVICE_IMPULSE, {-1, -1}, {0.0f}, 1, 0}, /* no sample on the second key */
      /* a hit that starts nothing: the pad muted, another soloed, its key held */
      {LE_INST_DEVICE_IMPULSE, {LE_IMP_PAD_INDEX(0, LE_IMP_MUTE), -1}, {1.0f}, 0, 0},
      {LE_INST_DEVICE_IMPULSE, {LE_IMP_PAD_INDEX(1, LE_IMP_SOLO), -1}, {1.0f}, 0, 0},
      {LE_INST_DEVICE_IMPULSE, {-1, -1}, {0.0f}, 1, 0, 60},
      {LE_INST_DEVICE_IMPULSE, {-1, -1}, {0.0f}, 0, 0, 0, 1},
      {LE_INST_DEVICE_DRUM_SAMPLER, {-1, -1}, {0.0f}, 0, 0, 0, 1},
      {LE_INST_DEVICE_SAMPLER, {-1, -1}, {0.0f}, 0, 0, 0, 1},
      /* Portamento: the voice that is held goes to the new key */
      {LE_INST_DEVICE_SAMPLER, {LE_SMP_VOICES, LE_SMP_GLIDE_MODE}, {7.0f, 2.0f}, 1, 0},
      {LE_INST_DEVICE_RACK, {-1, -1}, {0.0f}, 1, 1},
      {LE_INST_DEVICE_DRUM_SAMPLER, {-1, -1}, {0.0f}, 1, 0},
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
    const nvo_case* c = &cases[i];
    const le_inst_device* dv = le_inst_device_find(c->device);
    le_engine* e = ins_engine(INS_SR);
    void* d = nvo_device(e, c);
    const int32_t key = c->key > 0 ? c->key : 64;
    const int before = g_failures;
    CHECK(dv->oldest(d, 0) == UINT64_MAX);
    CHECK(dv->voices_added(d, 0, 60, 100.0f) == c->each);
    if (key != 60) CHECK(dv->voices_added(d, c->each, key, 100.0f) == c->second);
    dv->note_on(d, ins_origin(1), 60, 100.0f, 0);
    CHECK(dv->voices_kept(d) == c->each);
    ins_pump(e, 256, 32, NULL);
    CHECK(dv->voices_kept(d) == c->each);
    CHECK(dv->voices_added(d, 0, key, 100.0f) == c->second);
    dv->note_on(d, ins_origin(2), key, 100.0f, 0);
    ins_pump(e, 256, 32, NULL);
    CHECK(dv->voices_kept(d) == c->each + c->second);
    /* what fades is no longer kept */
    dv->cut(d);
    CHECK(dv->voices_kept(d) == 0);
    if (g_failures > before) printf("  case %d, device %d\n", (int)i, (int)c->device);
    le_engine_destroy(e);
  }
}

/* Segno's own patches: a kit has no sound on some keys. */
static void test_patches_say_what_a_note_adds(void) {
  printf("test_patches_say_what_a_note_adds\n");
  le_engine* e = ins_engine(INS_SR);
  le_synth* s = e->synth;
  for (int32_t patch = 0; patch < le_synth_patch_count(); ++patch) {
    CHECK(le_synth_set_instrument(s, 0, patch) == 0);
    for (int32_t note = 0; note < 128; ++note) {
      const int32_t says = le_synth_voices_added(s, 0, note);
      const int32_t before = le_synth_active(s, 0);
      le_synth_note_on(s, 0, ins_origin((uint32_t)note), note, 100);
      CHECK(le_synth_active(s, 0) - before == says);
      le_synth_cut(s, 0);
      ins_pump(e, 1024, 256, NULL);
    }
  }
  le_engine_destroy(e);
}

/* A clock whose readings each take 5 ns, and a render what `frames` says. */
static uint64_t g_nvo_ns;
static int32_t g_nvo_reads;
static uint64_t nvo_now(void* ctx) {
  const le_voice_timer* t = (const le_voice_timer*)ctx;
  g_nvo_ns += 5 + (t->timed != NULL ? (uint64_t)t->frames * 100u : 0u);
  g_nvo_reads++;
  return g_nvo_ns;
}

/* A rack times the instruments that play, not those that do not, and sounds
 * the same as one that is not timed. */
static void test_rack_times_its_voices(void) {
  printf("test_rack_times_its_voices\n");
  static float plain[RCK_N];
  for (int32_t timed = 0; timed < 2; ++timed) {
    rck_begin();
    le_inst_chain low = rck_chain(-1), high = rck_chain(-1);
    low.key = (le_inst_range){0, 59, 0, 59};
    high.key = (le_inst_range){60, 127, 60, 127};
    rck_add(&low);
    rck_add(&high);
    rck_play();
    CHECK(le_rack_voices_added(&g_rck, 0, 40, 100.0f) == 1);
    le_voice_timer t = {.now = nvo_now, .ctx = &t};
    g_nvo_reads = 0;
    le_rack_set_timer(&g_rck, timed ? &t : NULL);
    le_rack_render(&g_rck, g_rck_l, g_rck_r, 64);
    CHECK(g_nvo_reads == 0 && t.ns == 0);
    CHECK(le_rack_note_on(&g_rck, 1, 40, 100, 0) == 0);
    le_rack_render(&g_rck, g_rck_l, g_rck_r, 64);
    CHECK(g_nvo_reads == 2 * timed && t.ns == 6405u * (uint64_t)timed);
    le_rack_render(&g_rck, g_rck_l, g_rck_r, RCK_N);
    if (!timed) memcpy(plain, g_rck_l, sizeof(plain));
    CHECK(drift_peak(plain, RCK_N) > 1e-3f);
    CHECK(memcmp(plain, g_rck_l, sizeof(plain)) == 0);
    le_rack_set_timer(&g_rck, NULL);
    rck_end();
  }
}

static void run_note_voices_tests(void) {
  test_devices_say_what_a_note_adds();
  test_patches_say_what_a_note_adds();
  test_rack_times_its_voices();
}
