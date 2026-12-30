// The light sensor's software I2C (veml7700.c, SEG-134) against a simulated
// VEML7700.
#include <cassert>
#include <cstdio>

#include "veml7700.h"
#include "veml7700_sim.h"

static Veml7700Sim chip;
static const veml7700_bus BUS = {
    [](int released) { chip.setScl(released); },
    [](int released) { chip.setSda(released); },
    []() -> int { return chip.scl(); },
    []() -> int { return chip.sda(); },
    []() {},
};

static void aFreshSensorIsSetUpThenRead() {
  chip = {};
  chip.registers[0] = 0x1801;  // shut down, another gain
  chip.light = 0xA53C;
  uint16_t counts = 0;
  assert(veml7700_read(&BUS, &counts) != 0);
  assert(chip.registers[0] == 0x0000);
  assert(veml7700_read(&BUS, &counts) == 0);
  assert(counts == 0xA53C);
  chip.light = 0;
  assert(veml7700_read(&BUS, &counts) == 0 && counts == 0);
  chip.light = 0xFFFF;
  assert(veml7700_read(&BUS, &counts) == 0 && counts == 0xFFFF);
  assert(chip.protocolErrors == 0);
  assert(chip.scl() && chip.sda());  // the bus is left free
}

static void aSensorThatLostPowerIsSetUpAgain() {
  uint16_t counts;
  chip = {};
  chip.light = 500;
  veml7700_read(&BUS, &counts);
  assert(veml7700_read(&BUS, &counts) == 0);
  chip.powerUp();
  assert(veml7700_read(&BUS, &counts) != 0);  // not the 0 it reads shut down
  assert(veml7700_read(&BUS, &counts) == 0 && counts == 500);
}

static void nothingThereIsNoReading() {
  uint16_t counts = 7;
  chip = {};
  chip.present = false;
  for (int i = 0; i < 3; ++i) assert(veml7700_read(&BUS, &counts) != 0);
  // A lead shorted to ground must not read as darkness.
  chip = {};
  chip.registers[0] = 0;
  chip.sdaShorted = true;
  assert(veml7700_read(&BUS, &counts) != 0);
  chip.sdaShorted = false;
  chip.sclShorted = true;
  assert(veml7700_read(&BUS, &counts) != 0);
  assert(counts == 7);
  chip.sclShorted = false;
  assert(veml7700_read(&BUS, &counts) == 0);
}

// The board restarts while the sensor is sending a 0: it holds SDA.
static void aSensorCutOffMidByteLetsGo() {
  for (int bit = 0; bit < 8; ++bit) {
    uint16_t counts = 0;
    chip = {};
    chip.registers[0] = 0;
    chip.light = 1234;
    chip.setScl(false);
    chip.cutOffMidByte(bit);
    chip.setScl(true);
    assert(!chip.sda());
    assert(veml7700_read(&BUS, &counts) == 0);
    assert(counts == 1234);
  }
}

int main() {
  aFreshSensorIsSetUpThenRead();
  aSensorThatLostPowerIsSetUpAgain();
  nothingThereIsNoReading();
  aSensorCutOffMidByteLetsGo();
  std::puts("veml7700: ALL PASSED");
}
