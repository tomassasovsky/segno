#include "ambient_light.h"

#include <math.h>
#include <string.h>

#include "pedal_link.h"

void ambient_light_init(ambient_light *a) { memset(a, 0, sizeof(*a)); }

float ambient_light_level_of(float lux) {
  const float steps = lux * (float)PEDAL_AMBIENT_UNITS_PER_LUX;
  if (steps <= 1.0f) return 0.0f;
  const float level = (float)PEDAL_AMBIENT_STEPS_PER_DOUBLING * log2f(steps);
  return level < 255.0f ? level : 255.0f;
}

static float median(const float *values, uint8_t n) {
  float sorted[AMBIENT_MEDIAN];
  memcpy(sorted, values, n * sizeof(float));
  for (uint8_t i = 1; i < n; ++i) {
    const float v = sorted[i];
    uint8_t j = i;
    while (j > 0 && sorted[j - 1] > v) {
      sorted[j] = sorted[j - 1];
      --j;
    }
    sorted[j] = v;
  }
  return n % 2 ? sorted[n / 2] : 0.5f * (sorted[n / 2 - 1] + sorted[n / 2]);
}

/* One second is in: fold its mean into the level. */
static void close_second(ambient_light *a) {
  a->history[a->history_pos] = ambient_light_level_of(a->sum / (float)a->samples);
  a->sum = 0;
  a->samples = 0;
  a->history_pos = (uint8_t)((a->history_pos + 1) % AMBIENT_MEDIAN);
  if (a->history_len < AMBIENT_MEDIAN) ++a->history_len;
  const float middle = median(a->history, a->history_len);
  if (!a->have_level) {
    a->smoothed = middle;
  } else {
    a->smoothed += AMBIENT_SMOOTHING * (middle - a->smoothed);
  }
  const uint8_t target = (uint8_t)(a->smoothed + 0.5f);
  const int moved = (int)target - (int)a->level;
  if (!a->have_level || target == 0 || moved >= AMBIENT_HYSTERESIS ||
      moved <= -AMBIENT_HYSTERESIS) {
    a->level = target;
  }
  a->have_level = 1;
}

void ambient_light_reading(ambient_light *a, float lux) {
  a->fitted = 1;
  a->missed = 0;
  a->sum += lux;
  if (++a->samples >= AMBIENT_WINDOW) close_second(a);
}

void ambient_light_missed(ambient_light *a) {
  if (a->missed >= AMBIENT_MISSES || ++a->missed < AMBIENT_MISSES) return;
  /* Gone: one plugged in later starts afresh. */
  memset(a, 0, sizeof(*a));
  a->missed = AMBIENT_MISSES;
}

int ambient_light_ready(const ambient_light *a) {
  return a->fitted ? a->have_level : a->missed >= AMBIENT_MISSES;
}

uint8_t ambient_light_sensor(const ambient_light *a) {
  return a->fitted ? PEDAL_AMBIENT_READING : PEDAL_AMBIENT_NONE;
}

uint8_t ambient_light_level(const ambient_light *a) { return a->level; }
