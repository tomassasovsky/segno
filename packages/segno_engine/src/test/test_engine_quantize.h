/* Quantize (SEG-306), engine_quantize.h: finding the hits of a stored loop,
 * deciding what moves, and rendering it. */

#define QZ_SR 48000
#define QZ_BEAT 24000 /* 120 BPM */

/* A short burst that starts at `at`: a hit whose samples are easy to
 * recognise. Wraps. */
static void qz_hit(float* x, int32_t frames, int32_t at, float level) {
  for (int32_t i = 0; i < 1500; ++i) {
    x[(at + i) % frames] += level * (float)(exp(-i / 300.0) *
                                            sin(2.0 * M_PI * 900.0 * i / QZ_SR));
  }
}

static le_quantize_grid qz_grid(int32_t frames, double beats, int32_t num,
                                int32_t den, int32_t note, float amount) {
  const le_quantize_grid g = {frames, QZ_SR, beats, num, den, note, amount, 1};
  return g;
}

/* Where a hit at `at` ends up; INT32_MIN when no move carries it. */
static int32_t qz_heard(const le_quantize_move* mv, int32_t n, int32_t at,
                        int32_t frames) {
  if (n == 0) return at;
  for (int32_t i = 0; i < n; ++i) {
    for (int32_t lap = -1; lap <= 1; ++lap) {
      const int32_t k = at + lap * frames;
      if (k < mv[i].src || k >= mv[i].src + mv[i].len) continue;
      return ((k + mv[i].shift) % frames + frames) % frames;
    }
  }
  return INT32_MIN;
}

/* Plans hits given as frames, all of one level. */
static int32_t qz_plan(const le_quantize_grid* g, const int32_t* at, int32_t n,
                       le_quantize_move* mv) {
  le_quantize_hit hits[64];
  for (int32_t i = 0; i < n; ++i) {
    hits[i].at = at[i];
    hits[i].level = 1.0f;
  }
  return le_quantize_plan_moves(g, hits, n, mv, 66);
}

static void test_quantize_finds_hits(void) {
  printf("test_quantize_finds_hits\n");
  const int32_t rates[] = {48000, 96000};
  for (int r = 0; r < 2; ++r) {
    const int32_t sr = rates[r], frames = 2 * sr;
    float* x = (float*)calloc((size_t)frames, sizeof(float));
    const int32_t at[] = {0, sr * 45 / 100, sr * 107 / 100, sr * 162 / 100};
    for (int i = 0; i < 4; ++i) qz_hit(x, frames, at[i], i == 2 ? 0.1f : 0.5f);
    const float* in[1] = {x};
    le_quantize_hit hits[64];
    CHECK(le_quantize_max_hits(frames, sr) >= 4);
    CHECK(le_quantize_find_hits(in, 1, frames, sr, 1, hits, 64) == 4);
    for (int i = 0; i < 4; ++i) CHECK(abs(hits[i].at - at[i]) <= sr / 500);
    free(x);
  }
  /* Held tones, low ones too, and silence have none; bad arguments are
   * refused. */
  float* tone = stretch_sine(96000, 220.0, QZ_SR);
  const float* in[1] = {tone};
  le_quantize_hit hits[64];
  CHECK(le_quantize_find_hits(in, 1, 96000, QZ_SR, 1, hits, 64) == 0);
  const double low[] = {41.0, 58.5, 82.5, 100.0, 116.5};
  for (int k = 0; k < 5; ++k) {
    for (int32_t i = 0; i < 96000; ++i) {
      tone[i] = (float)(0.3 * sin(2.0 * M_PI * low[k] * i / QZ_SR));
    }
    CHECK(le_quantize_find_hits(in, 1, 96000, QZ_SR, 1, hits, 64) == 0);
  }
  memset(tone, 0, 96000 * sizeof(float));
  CHECK(le_quantize_find_hits(in, 1, 96000, QZ_SR, 1, hits, 64) == 0);
  CHECK(le_quantize_find_hits(NULL, 1, 96000, QZ_SR, 1, hits, 64) < 0);
  /* Nor has an input with nothing played on it: mains hum and hiss. */
  uint32_t seed = 1;
  for (int32_t i = 0; i < 96000; ++i) {
    seed = seed * 1664525u + 1013904223u;
    const double t = (double)i / QZ_SR;
    tone[i] = (float)(0.0005 * sin(2.0 * M_PI * 50.0 * t) +
                      0.0015 * sin(2.0 * M_PI * 100.0 * t) +
                      0.0003 * ((double)(seed >> 8) / 8388608.0 - 1.0));
  }
  CHECK(le_quantize_find_hits(in, 1, 96000, QZ_SR, 1, hits, 64) == 0);
  /* Sixteenths at 120 BPM are all found. */
  memset(tone, 0, 96000 * sizeof(float));
  for (int32_t i = 0; i < 16; ++i) qz_hit(tone, 96000, i * 6000, 0.4f);
  CHECK(le_quantize_find_hits(in, 1, 96000, QZ_SR, 1, hits, 64) == 16);
  memset(tone, 0, 96000 * sizeof(float));
  /* So are soft notes between accents, in fast triplets. */
  uint32_t rng = 1;
  for (int32_t i = 0; i < 32; ++i) {
    for (int32_t k = 0; k < 2000; ++k) {
      rng = rng * 1664525u + 1013904223u;
      tone[(i * 3000 + k) % 96000] +=
          (i % 2 ? 0.12f : 0.4f) *
          (float)(exp(-k / 400.0) * ((double)(rng >> 8) / 8388608.0 - 1.0));
    }
  }
  CHECK(le_quantize_find_hits(in, 1, 96000, QZ_SR, 1, hits, 64) == 32);
  memset(tone, 0, 96000 * sizeof(float));
  /* Both strokes of a flam are, so the strong one can go to the line. */
  qz_hit(tone, 96000, 30000, 0.1f);
  qz_hit(tone, 96000, 31440, 0.6f);
  CHECK(le_quantize_find_hits(in, 1, 96000, QZ_SR, 1, hits, 64) == 2);
  CHECK(abs(hits[1].at - 31440) <= QZ_SR / 500);
  CHECK(hits[1].level > hits[0].level);
  memset(tone, 0, 96000 * sizeof(float));
  /* Two inputs are heard as one: a hit in either counts. */
  float* a = (float*)calloc(96000, sizeof(float));
  qz_hit(a, 96000, 20000, 0.5f);
  qz_hit(tone, 96000, 60000, 0.5f);
  const float* both[2] = {a, tone};
  CHECK(le_quantize_find_hits(both, 2, 96000, QZ_SR, 1, hits, 64) == 2);
  free(a);
  free(tone);
}

static void test_quantize_plans_moves(void) {
  printf("test_quantize_plans_moves\n");
  le_quantize_move mv[66];
  const int32_t bar = 4 * QZ_BEAT;
  /* Early and late hits land on their lines; one before the loop's end lands
   * on its first beat. */
  {
    const int32_t at[] = {QZ_BEAT + 900, 2 * QZ_BEAT - 700, 3 * QZ_BEAT + 40,
                          bar - 800};
    const le_quantize_grid g =
        qz_grid(bar, 4, 4, 4, LE_QUANTIZE_QUARTER, 1.0f);
    const int32_t n = qz_plan(&g, at, 4, mv);
    CHECK(n == 4);
    CHECK(qz_heard(mv, n, at[0], bar) == QZ_BEAT);
    CHECK(qz_heard(mv, n, at[1], bar) == 2 * QZ_BEAT);
    CHECK(qz_heard(mv, n, at[2], bar) == 3 * QZ_BEAT);
    CHECK(qz_heard(mv, n, at[3], bar) == 0);
    /* Half the amount goes half the way; none, and Off, move nothing. */
    le_quantize_grid h = g;
    h.amount = 0.5f;
    CHECK(qz_heard(mv, qz_plan(&h, at, 4, mv), at[0], bar) == QZ_BEAT + 450);
    h.amount = 0.0f;
    CHECK(qz_plan(&h, at, 4, mv) == 0);
    h = g;
    h.note = LE_QUANTIZE_OFF;
    CHECK(qz_plan(&h, at, 4, mv) == 0);
    /* Played once, the last one has no first beat to go to. */
    h = g;
    h.cyclic = 0;
    const int32_t once = qz_plan(&h, at, 4, mv);
    CHECK(once == 6);
    CHECK(qz_heard(mv, once, at[3], bar) == at[3]);
    CHECK(qz_heard(mv, once, at[0], bar) == QZ_BEAT);
  }
  /* Every note value. */
  {
    const int32_t notes[] = {LE_QUANTIZE_QUARTER, LE_QUANTIZE_EIGHTH,
                             LE_QUANTIZE_EIGHTH_TRIPLET, LE_QUANTIZE_SIXTEENTH,
                             LE_QUANTIZE_SIXTEENTH_TRIPLET};
    const int32_t step[] = {24000, 12000, 8000, 6000, 4000};
    for (int i = 0; i < 5; ++i) {
      const le_quantize_grid g = qz_grid(bar, 4, 4, 4, notes[i], 1.0f);
      const int32_t at[] = {step[i] + 500};
      CHECK(qz_heard(mv, qz_plan(&g, at, 1, mv), at[0], bar) == step[i]);
    }
  }
  /* 6/8 has an eighth for a beat; in 7/8 the quarters start again at the
   * bar; a loop of no whole bars counts from its start. */
  {
    const le_quantize_grid six =
        qz_grid(6 * 12000, 6, 6, 8, LE_QUANTIZE_EIGHTH, 1.0f);
    const int32_t a[] = {12000 * 5 + 700};
    CHECK(qz_heard(mv, qz_plan(&six, a, 1, mv), a[0], 72000) == 60000);
    const le_quantize_grid seven =
        qz_grid(14 * 12000, 14, 7, 8, LE_QUANTIZE_QUARTER, 1.0f);
    const int32_t b[] = {7 * 12000 + 600, 9 * 12000 + 600};
    const int32_t n = qz_plan(&seven, b, 2, mv);
    CHECK(qz_heard(mv, n, b[0], 168000) == 7 * 12000);
    CHECK(qz_heard(mv, n, b[1], 168000) == 9 * 12000);
    const le_quantize_grid three =
        qz_grid(3 * QZ_BEAT, 3, 4, 4, LE_QUANTIZE_QUARTER, 1.0f);
    const int32_t c[] = {2 * QZ_BEAT + 600};
    CHECK(qz_heard(mv, qz_plan(&three, c, 1, mv), c[0], 72000) == 48000);
  }
  /* A flam keeps its shape, and the strong stroke is the one on the line. */
  {
    const le_quantize_grid g =
        qz_grid(bar, 4, 4, 4, LE_QUANTIZE_QUARTER, 1.0f);
    const le_quantize_hit flam[] = {{QZ_BEAT - 1000, 0.2f},
                                    {QZ_BEAT + 1500, 1.0f}};
    const int32_t n = le_quantize_plan_moves(&g, flam, 2, mv, 66);
    CHECK(n == 1);
    CHECK(qz_heard(mv, n, flam[1].at, bar) == QZ_BEAT);
    CHECK(qz_heard(mv, n, flam[0].at, bar) == QZ_BEAT - 2500);
  }
  /* The same across the loop point. */
  {
    const le_quantize_grid g =
        qz_grid(bar, 4, 4, 4, LE_QUANTIZE_QUARTER, 1.0f);
    const le_quantize_hit flam[] = {{1200, 1.0f},
                                    {2 * QZ_BEAT, 1.0f},
                                    {bar - 1300, 0.2f}};
    const int32_t n = le_quantize_plan_moves(&g, flam, 3, mv, 66);
    CHECK(n == 2);
    CHECK(qz_heard(mv, n, 1200, bar) == 0);
    CHECK(qz_heard(mv, n, bar - 1300, bar) == bar - 2500);
    CHECK(qz_heard(mv, n, 2 * QZ_BEAT, bar) == 2 * QZ_BEAT);
  }
  /* Sixteenths over a 1/8 setting stay sixteenths: an accented off-beat does
   * not take the beat's place. */
  {
    le_quantize_hit run[16];
    for (int i = 0; i < 16; ++i) {
      run[i].at = i * 6000 + 300;
      run[i].level = i % 2 ? 3.0f : 1.0f;
    }
    const le_quantize_grid g =
        qz_grid(bar, 4, 4, 4, LE_QUANTIZE_EIGHTH, 1.0f);
    const int32_t n = le_quantize_plan_moves(&g, run, 16, mv, 66);
    for (int i = 0; i < 16; i += 2) {
      CHECK(qz_heard(mv, n, run[i].at, bar) == i * 6000);
    }
    for (int i = 1; i < 16; i += 2) {
      CHECK(qz_heard(mv, n, run[i].at, bar) == i * 6000);
    }
  }
}

/* The sounds inside one note move together, though they are nearer different
 * lines: a word's consonants, on eighths. */
static void test_quantize_keeps_a_note_whole(void) {
  printf("test_quantize_keeps_a_note_whole\n");
  le_quantize_move mv[66];
  const int32_t bar = 4 * QZ_BEAT;
  const le_quantize_grid g = qz_grid(bar, 4, 4, 4, LE_QUANTIZE_EIGHTH, 1.0f);
  const int32_t at[] = {QZ_BEAT + 1000, QZ_BEAT + 7000, QZ_BEAT + 9500,
                        3 * QZ_BEAT + 700};
  const int32_t n = qz_plan(&g, at, 4, mv);
  CHECK(n == 2);
  const int32_t by = qz_heard(mv, n, at[0], bar) - at[0];
  CHECK(qz_heard(mv, n, at[1], bar) - at[1] == by);
  CHECK(qz_heard(mv, n, at[2], bar) - at[2] == by);
  CHECK(qz_heard(mv, n, at[3], bar) == 3 * QZ_BEAT);
  /* Notes a loose eighth apart are still notes of their own. */
  const int32_t loose[] = {QZ_BEAT + 1500, QZ_BEAT + 10500,
                           2 * QZ_BEAT + 1000};
  const int32_t m = qz_plan(&g, loose, 3, mv);
  CHECK(m == 3);
  CHECK(qz_heard(mv, m, loose[0], bar) == QZ_BEAT);
  CHECK(qz_heard(mv, m, loose[1], bar) == QZ_BEAT + QZ_BEAT / 2);
  CHECK(qz_heard(mv, m, loose[2], bar) == 2 * QZ_BEAT);
  /* A note over the loop point is one too, by the hit just before its end. */
  const int32_t over[] = {1500, QZ_BEAT, bar - 8400, bar - 1500};
  const int32_t k = qz_plan(&g, over, 4, mv);
  CHECK(k == 2);
  CHECK((qz_heard(mv, k, over[0], bar) - qz_heard(mv, k, over[3], bar) + bar) %
            bar ==
        3000);
  /* Also where no hit of it is nearest the loop point's own line. */
  const int32_t apart[] = {6500, 2 * QZ_BEAT, bar - 100};
  const int32_t a = qz_plan(&g, apart, 3, mv);
  CHECK(a == 2);
  CHECK((qz_heard(mv, a, apart[0], bar) - qz_heard(mv, a, apart[2], bar) + bar) %
            bar ==
        6600);
  /* In 7/8 the last quarter of a bar is an eighth long: the next bar's first
   * beat is a note of its own. */
  const le_quantize_grid seven =
      qz_grid(14 * 12000, 14, 7, 8, LE_QUANTIZE_QUARTER, 1.0f);
  const le_quantize_hit turn[] = {{6 * 12000 - 300, 1.0f},
                                  {7 * 12000 + 700, 0.3f}};
  const int32_t t = le_quantize_plan_moves(&seven, turn, 2, mv, 66);
  CHECK(t == 2);
  CHECK(qz_heard(mv, t, turn[0].at, 168000) == 6 * 12000);
  CHECK(qz_heard(mv, t, turn[1].at, 168000) == 7 * 12000);
}

/* A note nearer the middle between two lines than either of them was not meant
 * for a line: it moves as the notes around it do, and keeps its place. */
static void test_quantize_leaves_notes_between_lines(void) {
  printf("test_quantize_leaves_notes_between_lines\n");
  le_quantize_move mv[66];
  const int32_t bar = 4 * QZ_BEAT;
  const le_quantize_grid g = qz_grid(bar, 4, 4, 4, LE_QUANTIZE_EIGHTH, 1.0f);
  const int32_t at[] = {400, 16200, 37200};
  const int32_t n = qz_plan(&g, at, 3, mv);
  CHECK(n == 3);
  CHECK(qz_heard(mv, n, at[0], bar) == 0);
  CHECK(qz_heard(mv, n, at[2], bar) == 36000);
  const double by = -400.0 - 800.0 * (16200 - 400) / (37200 - 400);
  CHECK(abs(qz_heard(mv, n, at[1], bar) - at[1] - (int32_t)lround(by)) <= 1);
  /* Over the loop point, and beside the ends of a loop played once. */
  const int32_t late[] = {2 * QZ_BEAT + 600, 3 * QZ_BEAT + 4200};
  const int32_t k = qz_plan(&g, late, 2, mv);
  CHECK(k == 2);
  CHECK(qz_heard(mv, k, late[1], bar) == late[1] - 600);
  le_quantize_grid once = g;
  once.cyclic = 0;
  const int32_t m = qz_plan(&once, late, 2, mv);
  CHECK(qz_heard(mv, m, late[0], bar) == 2 * QZ_BEAT);
  const int32_t moved = qz_heard(mv, m, late[1], bar) - late[1];
  CHECK(moved < 0 && moved > -600);
  /* With nothing near a line, the loop stays as played. */
  CHECK(qz_plan(&g, late + 1, 1, mv) == 0);
}

/* A strum starts on its line, whichever of its strokes was nearest to it. */
static void test_quantize_starts_a_strum_on_its_line(void) {
  printf("test_quantize_starts_a_strum_on_its_line\n");
  le_quantize_move mv[66];
  const int32_t bar = 4 * QZ_BEAT;
  const le_quantize_grid g = qz_grid(bar, 4, 4, 4, LE_QUANTIZE_EIGHTH, 1.0f);
  /* A loud stroke and a softer one 70 ms on, right before the beat. */
  const le_quantize_hit strum[] = {{QZ_BEAT - 3920, 0.65f},
                                   {QZ_BEAT - 560, 0.5f}};
  int32_t n = le_quantize_plan_moves(&g, strum, 2, mv, 66);
  CHECK(n == 1 && qz_heard(mv, n, strum[0].at, bar) == QZ_BEAT);
  /* A sixteenth before the beat at 170 BPM is a note of its own, not the start
   * of a strum: the beat stays where it is. */
  const int32_t fast = 4 * 16940;
  const le_quantize_grid quick = qz_grid(fast, 4, 4, 4, LE_QUANTIZE_EIGHTH, 1.0f);
  const le_quantize_hit pickup[] = {{16940 - 4235, 0.8f}, {16940, 0.8f}};
  CHECK(le_quantize_plan_moves(&quick, pickup, 2, mv, 66) == 0);
  /* A soft note on the beat is moved whatever a loud off-beat after it does. */
  const le_quantize_hit accent[] = {{QZ_BEAT + 300, 0.4f},
                                    {QZ_BEAT + 4800, 1.0f}};
  n = le_quantize_plan_moves(&g, accent, 2, mv, 66);
  CHECK(n == 1 && qz_heard(mv, n, accent[0].at, bar) == QZ_BEAT);
  /* A soft run-up stays ahead of the line. */
  const le_quantize_hit flam[] = {{QZ_BEAT - 1500, 0.2f},
                                  {QZ_BEAT + 300, 0.8f}};
  n = le_quantize_plan_moves(&g, flam, 2, mv, 66);
  CHECK(n == 1 && qz_heard(mv, n, flam[1].at, bar) == QZ_BEAT);
  /* The faint end of a late word does not take the word to the next line. */
  const le_quantize_hit word[] = {{1500, 1.0f},
                                  {QZ_BEAT + 3800, 0.42f},
                                  {QZ_BEAT + 10700, 0.2f},
                                  {2 * QZ_BEAT + 1500, 1.0f},
                                  {3 * QZ_BEAT + 1500, 1.0f}};
  n = le_quantize_plan_moves(&g, word, 5, mv, 66);
  CHECK(n == 4 && qz_heard(mv, n, word[1].at, bar) == QZ_BEAT);
}

/* In a loop played early throughout, a note that much further from its line was
 * still meant for it. */
static void test_quantize_allows_for_drift(void) {
  printf("test_quantize_allows_for_drift\n");
  le_quantize_move mv[66];
  const int32_t bar = 4 * QZ_BEAT;
  const le_quantize_grid g = qz_grid(bar, 4, 4, 4, LE_QUANTIZE_EIGHTH, 1.0f);
  int32_t at[] = {12000 - 1500, QZ_BEAT - 1400, 2 * QZ_BEAT - 3600,
                  3 * QZ_BEAT - 1600};
  int32_t n = qz_plan(&g, at, 4, mv);
  CHECK(n == 4);
  CHECK(qz_heard(mv, n, at[2], bar) == 2 * QZ_BEAT);
  /* Also when every note is that far off: 40 ms early, on sixteenths. */
  const le_quantize_grid fine =
      qz_grid(bar, 4, 4, 4, LE_QUANTIZE_SIXTEENTH, 1.0f);
  int32_t early[8];
  for (int32_t i = 0; i < 8; ++i) early[i] = (i + 1) * 12000 - 1920 + i % 3 * 90;
  n = qz_plan(&fine, early, 8, mv);
  for (int32_t i = 0; i < 8; ++i) {
    CHECK(qz_heard(mv, n, early[i], bar) == (i + 1) * 12000 % bar);
  }
  /* Early and late by turns, it is a note between lines. */
  at[0] += 3000;
  n = qz_plan(&g, at, 4, mv);
  CHECK(n == 4);
  CHECK(qz_heard(mv, n, at[2], bar) < 2 * QZ_BEAT - 1500);
}

/* Whatever is played, the moves stay in order and no gap ends up under half
 * or over twice its length. */
static void test_quantize_moves_stay_apart(void) {
  printf("test_quantize_moves_stay_apart\n");
  uint32_t rng = 12345;
  for (int round = 0; round < 400; ++round) {
    const int32_t frames = 4 * QZ_BEAT;
    le_quantize_hit hits[64];
    int32_t n = 0, at = 0;
    while (n < 60) {
      rng = rng * 1664525u + 1013904223u;
      at += 2400 + (int32_t)((rng >> 8) % 14000);
      if (at >= frames - 2400) break;
      hits[n].at = at;
      hits[n].level = 0.1f + (float)((rng >> 4) % 100) / 100.0f;
      ++n;
    }
    le_quantize_grid g =
        qz_grid(frames, 4, 4, 4, 1 + round % 5, 1.0f);
    g.cyclic = round % 3 != 0;
    le_quantize_move mv[66];
    const int32_t m = le_quantize_plan_moves(&g, hits, n, mv, 66);
    CHECK(m >= 0);
    int bad = 0;
    for (int32_t i = 0; i < (g.cyclic ? m : m - 1); ++i) {
      const int32_t j = (i + 1) % m;
      const int32_t next = i + 1 < m ? mv[j].src : mv[0].src + frames;
      const int32_t len = next - mv[i].src - mv[i].len;
      const int32_t span = len + mv[j].shift - mv[i].shift;
      if (len < 0 || span < len / 2 - 2 || span > 2 * len + 2) bad = 1;
    }
    CHECK(!bad);
  }
}

/* The render: attacks arrive sample for sample on their lines, a held tone
 * under them keeps its pitch and level, and nothing steps at the loop point. */
static void test_quantize_render_moves_attacks(void) {
  printf("test_quantize_render_moves_attacks\n");
  const int32_t frames = 4 * QZ_BEAT;
  const int32_t at[] = {900, QZ_BEAT + 1400, 2 * QZ_BEAT - 1100,
                        3 * QZ_BEAT + 700};
  const le_quantize_grid g =
      qz_grid(frames, 4, 4, 4, LE_QUANTIZE_QUARTER, 1.0f);
  le_quantize_move mv[66];
  const int32_t n = qz_plan(&g, at, 4, mv);
  CHECK(n == 4);
  float* tone = stretch_sine(frames, 220.0, QZ_SR);
  float* hit = (float*)calloc((size_t)frames, sizeof(float));
  for (int i = 0; i < 4; ++i) qz_hit(hit, frames, at[i], 0.5f);
  float* mix = (float*)malloc((size_t)frames * sizeof(float));
  for (int32_t i = 0; i < frames; ++i) mix[i] = 0.4f * tone[i] + hit[i];
  float* o0 = (float*)malloc((size_t)frames * sizeof(float));
  float* o1 = (float*)malloc((size_t)frames * sizeof(float));
  const float* in[1] = {mix};
  float* out[1] = {o0};
  CHECK(le_quantize_render(in, 1, frames, QZ_SR, 1, mv, n,
                           out) == LE_QUANTIZE_OK);
  CHECK(stretch_all_finite(o0, frames));
  /* 30 ms of every attack is the take's own samples. */
  int same = 1;
  for (int i = 0; i < 4; ++i) {
    for (int32_t k = 0; k < 1440; ++k) {
      if (o0[(i * QZ_BEAT + k) % frames] != mix[at[i] + k]) same = 0;
    }
  }
  CHECK(same);
  /* The tone alone, moved the same way: its peak stays at 220 Hz and its
   * level within 1 dB, over each gap. */
  const float* tin[1] = {tone};
  CHECK(le_quantize_render(tin, 1, frames, QZ_SR, 1, mv, n,
                           out) == LE_QUANTIZE_OK);
  for (int i = 0; i < 4; ++i) {
    const int32_t a = i * QZ_BEAT + 3000, b = (i + 1) * QZ_BEAT - 2000;
    const double p = stretch_power_at(o0, a, b, 220.0, QZ_SR);
    CHECK(p > stretch_power_at(o0, a, b, 208.0, QZ_SR));
    CHECK(p > stretch_power_at(o0, a, b, 233.0, QZ_SR));
    double e = 0.0;
    for (int32_t k = a; k < b; ++k) e += (double)o0[k] * o0[k];
    const double rms = sqrt(e / (b - a)), want = 0.5 / sqrt(2.0);
    CHECK(rms > want * 0.89 && rms < want * 1.12);
  }
  /* No step anywhere larger than the tone's own (with the crossfades). */
  float worst = 0.0f;
  for (int32_t k = 0; k < frames; ++k) {
    const float d = fabsf(o0[(k + 1) % frames] - o0[k]);
    if (d > worst) worst = d;
  }
  CHECK(worst < 0.05f);
  /* Two inputs stay in phase: the same sound in both is the same after. */
  const float* two[2] = {mix, mix};
  float* outs[2] = {o0, o1};
  CHECK(le_quantize_render(two, 2, frames, QZ_SR, 1, mv, n,
                           outs) == LE_QUANTIZE_OK);
  float apart = 0.0f;
  for (int32_t k = 0; k < frames; ++k) {
    if (fabsf(o0[k] - o1[k]) > apart) apart = fabsf(o0[k] - o1[k]);
  }
  CHECK(apart == 0.0f);
  /* No moves: the take, bit for bit. */
  CHECK(le_quantize_render(in, 1, frames, QZ_SR, 1, NULL, 0,
                           out) == LE_QUANTIZE_OK);
  CHECK(memcmp(o0, mix, (size_t)frames * sizeof(float)) == 0);
  free(o1);
  free(o0);
  free(mix);
  free(hit);
  free(tone);
}

static int qz_float_order(const void* a, const void* b) {
  const float x = *(const float*)a, y = *(const float*)b;
  return (x > y) - (x < y);
}

/* The splice leaves nearly all of a stretched gap as recorded: many small cuts
 * at an even spacing sound like a buzz. On noise, a frame that is not one of
 * the input's was mixed at a cut. */
static void test_quantize_splice_cuts_seldom(void) {
  printf("test_quantize_splice_cuts_seldom\n");
  const int32_t frames = 96000;
  float* x = (float*)malloc((size_t)frames * sizeof(float));
  float* y = (float*)malloc((size_t)frames * sizeof(float));
  float* sorted = (float*)malloc((size_t)frames * sizeof(float));
  uint32_t seed = 1;
  for (int32_t i = 0; i < frames; ++i) {
    seed = seed * 1664525u + 1013904223u;
    x[i] = (float)((double)(seed >> 8) / 16777216.0 - 0.5);
  }
  memcpy(sorted, x, (size_t)frames * sizeof(float));
  qsort(sorted, (size_t)frames, sizeof(float), qz_float_order);
  /* One gap grows by 80 ms and the other shrinks by it. */
  const le_quantize_move mv[] = {{10000, 2000, 0}, {50000, 2000, 3840}};
  const float* in[1] = {x};
  float* out[1] = {y};
  CHECK(le_quantize_render(in, 1, frames, QZ_SR, 1, mv, 2,
                           out) == LE_QUANTIZE_OK);
  int32_t mixed = 0;
  for (int32_t i = 0; i < frames; ++i) {
    mixed += bsearch(&y[i], sorted, (size_t)frames, sizeof(float),
                     qz_float_order) == NULL;
  }
  /* Two cuts of 15 ms in each, and 4 ms into each move. */
  CHECK(mixed > 0 && mixed <= 4 * 720 + 2 * 192);
  free(sorted);
  free(y);
  free(x);
}

/* A soft sound inside a gap, too soft to be a hit, is heard once: no cut plays
 * its start twice or drops it. */
static void test_quantize_splice_keeps_soft_starts(void) {
  printf("test_quantize_splice_keeps_soft_starts\n");
  const int32_t frames = 48000;
  float* x = (float*)malloc((size_t)frames * sizeof(float));
  float* y = (float*)malloc((size_t)frames * sizeof(float));
  const float* in[1] = {x};
  float* out[1] = {y};
  for (int32_t at = 14000; at <= 30000; at += 1000) {
    for (int32_t by = -2400; by <= 2400; by += 4800) {
      uint32_t seed = 1;
      for (int32_t i = 0; i < frames; ++i) {
        seed = seed * 1664525u + 1013904223u;
        x[i] = 0.02f * (float)((double)(seed >> 8) / 16777216.0 - 0.5);
      }
      qz_hit(x, frames, at, 0.1f);
      const le_quantize_move mv[] = {{10000, 2000, 0}, {34000, 2000, by}};
      CHECK(le_quantize_render(in, 1, frames, QZ_SR, 1, mv, 2,
                               out) == LE_QUANTIZE_OK);
      int32_t heard = 0;
      for (int32_t i = 0; i + 240 < frames; ++i) {
        heard += memcmp(y + i, x + at, 240 * sizeof(float)) == 0;
      }
      CHECK(heard == 1);
    }
  }
  free(y);
  free(x);
}

/* From sound to sound: the hits are found, moved and found again on their
 * lines, whether the loop repeats or plays once. */
static void test_quantize_end_to_end(void) {
  printf("test_quantize_end_to_end\n");
  const int32_t frames = 4 * QZ_BEAT;
  float* x = (float*)calloc((size_t)frames, sizeof(float));
  float* y = (float*)malloc((size_t)frames * sizeof(float));
  const int32_t off[] = {700, -900, 500, 1100, -600, 800, -400, 300};
  for (int i = 0; i < 8; ++i) qz_hit(x, frames, i * 12000 + 1200 + off[i], 0.5f);
  for (int cyclic = 0; cyclic < 2; ++cyclic) {
    const float* in[1] = {x};
    float* out[1] = {y};
    le_quantize_hit hits[64];
    le_quantize_move mv[66];
    int32_t n = le_quantize_find_hits(in, 1, frames, QZ_SR, cyclic, hits, 64);
    CHECK(n == 8);
    le_quantize_grid g =
        qz_grid(frames, 4, 4, 4, LE_QUANTIZE_EIGHTH, 1.0f);
    g.cyclic = cyclic;
    n = le_quantize_plan_moves(&g, hits, n, mv, 66);
    CHECK(n == (cyclic ? 8 : 10));
    CHECK(le_quantize_render(in, 1, frames, QZ_SR, cyclic, mv, n,
                         out) == LE_QUANTIZE_OK);
    const float* again[1] = {y};
    n = le_quantize_find_hits(again, 1, frames, QZ_SR, cyclic, hits, 64);
    CHECK(n == 8);
    /* Played once, the first hit is too near the start to get there: the
     * sound before it may not go under half its length. */
    if (!cyclic) CHECK(hits[0].at > 900 && hits[0].at < 1300);
    for (int32_t i = cyclic ? 0 : 1; i < n; ++i) {
      int32_t d = (hits[i].at + 6000) % 12000 - 6000;
      CHECK(abs(d) <= QZ_SR / 500); /* 2 ms */
    }
  }
  free(y);
  free(x);
}
