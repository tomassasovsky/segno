/* The signal the chord detector's reference was made with, and the chords
 * the reference model names in it, generated at 48 kHz (SEG-85). */

#define CHORD_REF_STEPS 26
#define CHORD_REF_EACH 33600 /* frames a step, 0.7 s: 525 blocks of 64 */
#define CHORD_REF_LEN (CHORD_REF_STEPS * CHORD_REF_EACH)

/* What sounds in each step, as MIDI notes: chords of every kind, spread and
 * inverted, one note, two, silence, and a step of noise (-1). */
static const int8_t CHORD_REF_NOTES[CHORD_REF_STEPS][5] = {
    {60, 64, 67},         {57, 60, 64},         {53, 57, 60, 65},
    {55, 59, 62, 67},     {0},                  {50, 53, 57},
    {50},                 {52, 56, 59, 64},     {45, 52, 57, 61, 64},
    {48, 55},             {46, 50, 53, 58},     {51, 54, 58},
    {56, 60, 63},         {-1},                 {49, 52, 56},
    {55, 60, 62},         {43, 50, 55, 59, 62}, {55, 59, 62, 65},
    {57, 60, 64, 67},     {66, 69, 73},         {54, 58, 61},
    {47, 54, 59, 63, 66}, {0},                  {64, 67, 71},
    {40, 47, 52, 55, 59}, {45, 52, 57, 60, 64},
};

/* Fills [x] with CHORD_REF_LEN samples: each note two detuned triangles and
 * a saw that decay together. Plain sums and products, so it is the same on
 * every machine. */
static void chord_ref_input(float* x) {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
  static const float kHz[12] = {16.3515978f, 17.3239144f, 18.3540480f,
                                19.4454365f, 20.6017223f, 21.8267645f,
                                23.1246514f, 24.4997147f, 25.9565436f,
                                27.5f,       29.1352351f, 30.8677063f};
  uint32_t seed = 11u;
  for (int s = 0; s < CHORD_REF_STEPS; ++s) {
    float phase[5][3] = {{0.0f}};
    float level = 0.16f;
    for (int i = 0; i < CHORD_REF_EACH; ++i) {
      seed = seed * 1664525u + 1013904223u;
      const float noise = (float)(seed >> 8) / 8388608.0f - 1.0f;
      float v = 0.0004f * noise;
      for (int k = 0; k < 5 && CHORD_REF_NOTES[s][k] != 0; ++k) {
        const int note = CHORD_REF_NOTES[s][k];
        if (note < 0) {
          v = 0.1f * noise;
          break;
        }
        const float hz = kHz[note % 12] * (float)(1 << (note / 12 - 1));
        const float part[3] = {hz, hz * 1.0015f, hz};
        for (int j = 0; j < 3; ++j) {
          phase[k][j] += part[j] / 48000.0f;
          if (phase[k][j] >= 1.0f) phase[k][j] -= 1.0f;
          const float at = phase[k][j];
          const float tri = at < 0.5f ? 4.0f * at - 1.0f : 3.0f - 4.0f * at;
          v += level * (j < 2 ? tri : 0.25f * (2.0f * at - 1.0f));
        }
      }
      level *= 0.99994f;
      x[s * CHORD_REF_EACH + i] = v;
    }
  }
}

/* {block of 64 samples, chord} at every change, from chord 0. */
static const uint16_t CHORD_REF_CHANGES[][2] = {
    {71, 9}, {579, 1}, {1091, 24}, {1615, 32}, {1839, 30},
    {2687, 16}, {3711, 34}, {3731, 21}, {4223, 13}, {4251, 0},
    {4967, 9}, {5299, 31}, {5807, 4}, {5839, 18}, {5855, 19},
    {6347, 33}, {7459, 13}, {7927, 32}, {8495, 30}, {9467, 17},
    {9499, 9}, {9667, 1}, {9707, 9}, {9879, 1}, {10031, 15},
    {10499, 28}, {10539, 27}, {11043, 13}, {11063, 29}, {11247, 6},
    {11347, 34}, {12119, 22}, {13183, 1},
};
