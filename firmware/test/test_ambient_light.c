/* The light's smoothing and scale (ambient_light.c, #1564, SEG-134), run on
 * the host as the board runs them. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#include "ambient_light.h"
#include "pedal_link.h"

#define CHECK(condition, message)                                       \
  do {                                                                  \
    if (!(condition)) {                                                 \
      fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, message); \
      exit(1);                                                          \
    }                                                                   \
  } while (0)

/* One second of steady light. */
static void second(ambient_light *a, float lux) {
  for (unsigned i = 0; i < AMBIENT_WINDOW; ++i) ambient_light_reading(a, lux);
}

static void missed(ambient_light *a, unsigned reads) {
  for (unsigned i = 0; i < reads; ++i) ambient_light_missed(a);
}

static ambient_light fitted_at(float lux) {
  ambient_light a;
  ambient_light_init(&a);
  second(&a, lux);
  return a;
}

static float lux_of(uint8_t level) {
  return powf(2.0f, (float)level / (float)PEDAL_AMBIENT_STEPS_PER_DOUBLING) /
         (float)PEDAL_AMBIENT_UNITS_PER_LUX;
}

static void test_scale(void) {
  CHECK(fabsf(ambient_light_level_of(1.0f) - 64.0f) < 0.01f, "1 lux is not level 64");
  CHECK(fabsf(ambient_light_level_of(16.0f) - 128.0f) < 0.01f, "16 lux is not level 128");
  CHECK(ambient_light_level_of(0.0f) == 0.0f, "darkness is not level 0");
  CHECK(ambient_light_level_of(0.0625f) == 0.0f, "1/16 lux is not level 0");
  CHECK(ambient_light_level_of(4404.0f) == 255.0f, "the sensor's top does not fit the byte");
  CHECK(fabsf(lux_of(255) - 3922.0f) < 10.0f, "level 255 is not about 3900 lux");
}

static void test_no_sensor(void) {
  ambient_light a;
  ambient_light_init(&a);
  CHECK(!ambient_light_ready(&a), "ready before any read");
  missed(&a, AMBIENT_MISSES - 1);
  CHECK(!ambient_light_ready(&a), "a sensor still starting is reported missing");
  missed(&a, 1);
  CHECK(ambient_light_ready(&a), "an empty J22 is not reported");
  missed(&a, 1000);
  CHECK(ambient_light_ready(&a) && ambient_light_sensor(&a) == PEDAL_AMBIENT_NONE &&
            ambient_light_level(&a) == 0,
        "an empty J22 stopped being reported");
  uint8_t frame[PEDAL_LINK_MAX_FRAME];
  CHECK(pedal_link_encode_ambient(ambient_light_sensor(&a), ambient_light_level(&a), frame) == 6,
        "the no-sensor report does not encode");
}

static void test_first_second(void) {
  ambient_light a;
  ambient_light_init(&a);
  missed(&a, 1);  /* the read that set it up */
  for (unsigned i = 1; i < AMBIENT_WINDOW; ++i) ambient_light_reading(&a, 200.0f);
  CHECK(!ambient_light_ready(&a), "reported before its first second");
  ambient_light_reading(&a, 200.0f);
  CHECK(ambient_light_ready(&a) && ambient_light_sensor(&a) == PEDAL_AMBIENT_READING,
        "the first second is not reported");
  CHECK(fabsf(lux_of(ambient_light_level(&a)) - 200.0f) < 10.0f, "the first second is not 200 lux");
  ambient_light dark = fitted_at(0.0f);
  CHECK(ambient_light_ready(&dark) && ambient_light_sensor(&dark) == PEDAL_AMBIENT_READING &&
            ambient_light_level(&dark) == 0,
        "darkness is not level 0 with a sensor");
}

/* A shadow or a strobe hit shorter than half the median window never moves
 * the level. */
static void test_short_events_are_ignored(void) {
  ambient_light a = fitted_at(20.0f);
  const uint8_t before = ambient_light_level(&a);
  for (int i = 0; i < 6; ++i) second(&a, 20.0f);
  CHECK(ambient_light_level(&a) == before, "steady light moved the level");
  for (int event = 0; event < 2; ++event) {
    second(&a, event ? 3000.0f : 0.1f);  /* one second: a hand, a strobe */
    second(&a, event ? 3000.0f : 0.1f);  /* two */
    for (int i = 0; i < 8; ++i) {
      second(&a, 20.0f);
      CHECK(ambient_light_level(&a) == before, "a two-second event moved the level");
    }
  }
}

/* Light that hovers around a level does not toggle it. */
static void test_hysteresis(void) {
  ambient_light a = fitted_at(10.0f);
  const uint8_t before = ambient_light_level(&a);
  for (int i = 0; i < 60; ++i) second(&a, i % 2 ? 11.2f : 9.0f);
  CHECK(ambient_light_level(&a) == before, "light within the hysteresis moved the level");
}

/* A real change lands within seconds, in few steps, and full darkness ends
 * at 0 exactly. */
static void test_a_real_change_follows(void) {
  ambient_light a = fitted_at(60.0f);
  int changes = 0, seconds_to_settle = -1;
  uint8_t last = ambient_light_level(&a);
  for (int i = 0; i < 30; ++i) {
    second(&a, 1.0f);  /* the house lights go down */
    if (ambient_light_level(&a) != last) {
      ++changes;
      last = ambient_light_level(&a);
    }
    if (seconds_to_settle < 0 && fabsf(lux_of(last) - 1.0f) < 0.3f) seconds_to_settle = i + 1;
  }
  CHECK(seconds_to_settle >= 3 && seconds_to_settle <= 15, "a dark stage takes too long or too short");
  CHECK(changes <= 10, "the level steps too often on the way down");
  for (int i = 0; i < 30; ++i) second(&a, 0.0f);
  CHECK(ambient_light_level(&a) == 0, "darkness does not end at 0");
}

/* A read that fails now and then changes nothing; a second of them drops the
 * sensor, and one plugged in again starts afresh. */
static void test_a_pulled_lead(void) {
  ambient_light a = fitted_at(100.0f);
  const uint8_t before = ambient_light_level(&a);
  for (int i = 0; i < 50; ++i) {
    missed(&a, AMBIENT_MISSES - 1);
    ambient_light_reading(&a, 100.0f);
  }
  CHECK(ambient_light_sensor(&a) == PEDAL_AMBIENT_READING && ambient_light_level(&a) == before,
        "reads that fail now and then dropped the sensor");
  missed(&a, AMBIENT_MISSES);
  CHECK(ambient_light_ready(&a) && ambient_light_sensor(&a) == PEDAL_AMBIENT_NONE &&
            ambient_light_level(&a) == 0,
        "a pulled lead is still a sensor");
  ambient_light_reading(&a, 2.0f);
  CHECK(!ambient_light_ready(&a), "a sensor plugged back in reported before a fresh second");
  for (unsigned i = 1; i < AMBIENT_WINDOW; ++i) ambient_light_reading(&a, 2.0f);
  CHECK(fabsf(lux_of(ambient_light_level(&a)) - 2.0f) < 0.1f, "the old light leaked into a fresh start");
}

int main(void) {
  test_scale();
  test_no_sensor();
  test_first_second();
  test_short_events_are_ignored();
  test_hysteresis();
  test_a_real_change_follows();
  test_a_pulled_lead();
  printf("ambient light: ALL PASSED\n");
  return 0;
}
