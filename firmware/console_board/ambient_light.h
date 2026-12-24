/*
 * ambient_light.h - the light at the console's plate, from the sensor's
 * readings (veml7700.h): whether a sensor is fitted, and its lux smoothed
 * over seconds, in the pedal link's AMBIENT units (#1564, SEG-134).
 *
 * Plain C99 with no Arduino dependencies: console_board.ino reads the sensor
 * and feeds this unit. The host test (firmware/test/test_ambient_light.c)
 * runs it as-is.
 */
#ifndef SEGNO_AMBIENT_LIGHT_H
#define SEGNO_AMBIENT_LIGHT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* AMBIENT_WINDOW readings, one every VEML7700_INTERVAL_MS, make one second's
 * mean. */
#define AMBIENT_WINDOW 8u

/* The median of the last AMBIENT_MEDIAN seconds, so anything shorter than
 * about half of that (a hand passing, a shadow, a strobe hit) never reaches
 * the level at all; then an exponential average that moves
 * AMBIENT_SMOOTHING of the way each second, about a 3 s time constant. */
#define AMBIENT_MEDIAN 5u
#define AMBIENT_SMOOTHING 0.3f

/* The reported level moves only when the smoothed light has moved this many
 * level steps from it: 4 of the 16 per doubling, about 19 %. Darkness is
 * reported as 0 exactly. */
#define AMBIENT_HYSTERESIS 4

/* This many reads in a row without an answer, about a second of them, and
 * there is no sensor. One reading is enough for there to be one. */
#define AMBIENT_MISSES 8u

typedef struct ambient_light {
  uint8_t fitted;     /* the last read that counted found a sensor */
  uint8_t missed;     /* reads in a row without an answer, up to AMBIENT_MISSES */
  float sum;          /* this second's lux */
  uint8_t samples;
  float history[AMBIENT_MEDIAN]; /* the last seconds' levels, fractional */
  uint8_t history_len;
  uint8_t history_pos;
  float smoothed;
  uint8_t have_level;
  uint8_t level;      /* the reported level */
} ambient_light;

void ambient_light_init(ambient_light *a);

/* The fractional level for lux: 0 at or below 1/16 lux, then
 * PEDAL_AMBIENT_STEPS_PER_DOUBLING per doubling, capped at 255 (3900 lux). */
float ambient_light_level_of(float lux);

/* The sensor answered with lux. */
void ambient_light_reading(ambient_light *a, float lux);

/* The sensor did not answer. */
void ambient_light_missed(ambient_light *a);

/* Whether there is anything to report yet: that there is no sensor, or a
 * sensor's first second. */
int ambient_light_ready(const ambient_light *a);

/* What AMBIENT carries: a PEDAL_AMBIENT_* value and the level (0 without a
 * sensor). Meaningful once ambient_light_ready(). */
uint8_t ambient_light_sensor(const ambient_light *a);
uint8_t ambient_light_level(const ambient_light *a);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_AMBIENT_LIGHT_H */
