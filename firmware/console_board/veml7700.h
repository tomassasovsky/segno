/*
 * veml7700.h - the light sensor on J22: a Vishay VEML7700 on an Adafruit 4162
 * breakout, read over I2C on GP28 (SDA) and GP15 (SCL) (SEG-134). The wiring
 * is in segno-hardware, hardware/segno_wiring.md.
 *
 * The two pins belong to different I2C controllers of the RP2350, and Wire
 * has no software mode, so the bus runs in software: each line is driven low
 * or released, never driven high, and the breakout's pull-ups set the high
 * level.
 *
 * The sensor stays at gain 1 and 100 ms, which reads 0.07 to 4400 lux in one
 * range: under the plate's white diffuser the room never reaches the top.
 * 100 ms is a whole number of cycles of lamp flicker on 50 Hz mains (100 Hz)
 * and on 60 Hz mains (120 Hz), so each reading is already the lamp's mean.
 *
 * Plain C99 behind the two lines, so the host tests run it against a
 * simulated sensor (firmware/test/veml7700_sim.h).
 */
#ifndef SEGNO_VEML7700_H
#define SEGNO_VEML7700_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define VEML7700_ADDRESS 0x10u

/* Lux per count at gain 1 and 100 ms (Vishay's application note 84323). */
#define VEML7700_LUX_PER_COUNT 0.0672f

/* How often to read: longer than the 100 ms a measurement takes, with room
 * for the sensor's own clock, so every read finds a new one. */
#define VEML7700_INTERVAL_MS 125u

/* The two open-drain lines. set_* releases the line (1) or drives it low (0),
 * get_* reads it, and wait is half a clock period. */
typedef struct veml7700_bus {
  void (*set_scl)(int released);
  void (*set_sda)(int released);
  int (*get_scl)(void);
  int (*get_sda)(void);
  void (*wait)(void);
} veml7700_bus;

/* Reads the last measurement into *counts. Returns 0 on success, and nonzero
 * without a reading: nothing answered, a line is held low, or the sensor was
 * not set up. A sensor that just got its power is set up on the way, and has
 * its first reading VEML7700_INTERVAL_MS later. */
int veml7700_read(const veml7700_bus *bus, uint16_t *counts);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_VEML7700_H */
