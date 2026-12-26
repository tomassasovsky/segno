/* The devices' parameter ranges against src/test/device_ranges.txt, the list
 * the app's preset tables are checked against: a range that changes here must
 * change there, or a preset would be read over the wrong one. Run from
 * packages/segno_engine, as run_native_tests.sh does. */

typedef struct {
  const char* name;
  int32_t params;
  float (*clamp)(int32_t, float);
} device_ranges;

static void test_device_ranges(void) {
  printf("test_device_ranges\n");
  static const device_ranges devices[] = {
      {"operator", LE_OPERATOR_PARAMS, le_operator_clamp},
      {"meld", LE_MELD_PARAMS, le_meld_clamp},
      {"analog", LE_ANALOG_PARAMS, le_analog_clamp},
      {"electric", LE_ELECTRIC_PARAMS, le_electric_clamp},
      {"tension", LE_TENSION_PARAMS, le_tension_clamp},
      {"collision", LE_COLLISION_PARAMS, le_collision_clamp},
      {"wavetable", LE_WT_PARAMS, le_wavetable_clamp},
      {"sampler", LE_SAMPLER_PARAMS, le_sampler_clamp},
      {"impulse", LE_IMPULSE_PARAMS, le_impulse_clamp},
      {"drumSampler", LE_DRUM_SAMPLER_PARAMS, le_drum_sampler_clamp},
  };
  enum { DEVICES = sizeof(devices) / sizeof(devices[0]) };
  int32_t next[DEVICES] = {0};
  FILE* f = fopen("src/test/device_ranges.txt", "r");
  CHECK(f != NULL);
  if (f == NULL) return;
  char line[256];
  while (fgets(line, sizeof line, f) != NULL) {
    if (line[0] == '#') continue;
    char name[32];
    int first, last, whole;
    float lo, hi;
    const int fields = sscanf(line, "%31s %d %d %f %f %d", name, &first, &last, &lo, &hi, &whole);
    CHECK(fields == 6);
    if (fields != 6) break;
    size_t d = 0;
    while (d < DEVICES && strcmp(devices[d].name, name) != 0) d++;
    CHECK(d < DEVICES);
    if (d == DEVICES) break;
    CHECK(first == next[d] && last >= first && last < devices[d].params);
    for (int32_t p = first; p <= last; p++) {
      CHECK(devices[d].clamp(p, -1e30f) == lo);
      CHECK(devices[d].clamp(p, 1e30f) == hi);
      const float between = lo + 0.3f * (hi - lo) + 0.013f;
      const float kept = devices[d].clamp(p, between);
      CHECK(whole ? kept == floorf(kept) : kept == between);
    }
    next[d] = last + 1;
  }
  fclose(f);
  for (size_t d = 0; d < DEVICES; d++) CHECK(next[d] == devices[d].params);
}
