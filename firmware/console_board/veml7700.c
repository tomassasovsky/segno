#include "veml7700.h"

#define REG_CONFIG 0x00u
#define REG_ALS 0x04u

/* Gain 1, 100 ms, no interrupt, on. It powers up shut down (bit 0). */
#define CONFIG 0x0000u
/* The bits that have a meaning; the rest are reserved. */
#define CONFIG_MASK 0x1BF3u

/* Every step leaves SCL low, except stop, which leaves both lines released. */

static void clock_low(const veml7700_bus *b) {
  b->set_scl(0);
  b->wait();
}

static void clock_high(const veml7700_bus *b) {
  b->set_scl(1);
  b->wait();
}

static void start(const veml7700_bus *b) {
  b->set_sda(1);
  b->wait();
  clock_high(b);
  b->set_sda(0);
  b->wait();
  clock_low(b);
}

static void stop(const veml7700_bus *b) {
  b->set_sda(0);
  b->wait();
  clock_high(b);
  b->set_sda(1);
  b->wait();
}

/* Both lines high, as a free bus is. A sensor cut off in the middle of a byte
 * (the board restarted, the sensor did not) holds SDA until it is clocked
 * through the rest of it. */
static int bus_free(const veml7700_bus *b) {
  b->set_scl(1);
  b->set_sda(1);
  b->wait();
  if (!b->get_scl()) return 0;
  if (b->get_sda()) return 1;
  for (int i = 0; i < 9 && !b->get_sda(); ++i) {
    clock_low(b);
    clock_high(b);
  }
  clock_low(b);
  stop(b);
  return b->get_sda();
}

/* Returns 1 when the byte was acknowledged. */
static int send(const veml7700_bus *b, uint8_t byte) {
  for (int i = 7; i >= 0; --i) {
    b->set_sda((byte >> i) & 1);
    clock_high(b);
    clock_low(b);
  }
  b->set_sda(1);
  clock_high(b);
  const int acknowledged = !b->get_sda();
  clock_low(b);
  return acknowledged;
}

static uint8_t receive(const veml7700_bus *b, int acknowledge) {
  uint8_t byte = 0;
  b->set_sda(1);
  for (int i = 0; i < 8; ++i) {
    clock_high(b);
    byte = (uint8_t)(byte << 1 | (b->get_sda() ? 1 : 0));
    clock_low(b);
  }
  b->set_sda(!acknowledge);
  clock_high(b);
  clock_low(b);
  return byte;
}

/* Registers are 16 bits, low byte first. */
static int read_register(const veml7700_bus *b, uint8_t reg, uint16_t *value) {
  if (!bus_free(b)) return 0;
  start(b);
  int ok = send(b, VEML7700_ADDRESS << 1) && send(b, reg);
  if (ok) {
    start(b);
    ok = send(b, VEML7700_ADDRESS << 1 | 1);
  }
  if (ok) {
    const uint8_t low = receive(b, 1);
    *value = (uint16_t)(receive(b, 0) << 8 | low);
  }
  stop(b);
  return ok;
}

static void write_register(const veml7700_bus *b, uint8_t reg, uint16_t value) {
  start(b);
  if (send(b, VEML7700_ADDRESS << 1) && send(b, reg) && send(b, (uint8_t)value)) {
    send(b, (uint8_t)(value >> 8));
  }
  stop(b);
}

int veml7700_read(const veml7700_bus *bus, uint16_t *counts) {
  uint16_t config;
  if (!read_register(bus, REG_CONFIG, &config)) return 1;
  if ((config & CONFIG_MASK) != CONFIG) {
    write_register(bus, REG_CONFIG, CONFIG);
    return 1;
  }
  return !read_register(bus, REG_ALS, counts);
}
