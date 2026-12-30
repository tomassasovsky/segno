// A VEML7700 on two open-drain lines, for the host tests: it decodes the bus
// edge by edge (start, stop, address, register, data, acknowledges) as the
// chip does, and powers up shut down.
#ifndef SEGNO_VEML7700_SIM_H
#define SEGNO_VEML7700_SIM_H

#include <cstdint>

struct Veml7700Sim {
  bool present = true;
  bool sdaShorted = false, sclShorted = false;
  uint16_t registers[8] = {0x0001};  // register 0: shut down
  uint16_t light = 0;                // counts at gain 1 and 100 ms
  unsigned protocolErrors = 0;       // SDA moved mid-bit in a way no byte does

  // What the board drives: 1 released, 0 low.
  void setScl(bool released) { drive(released, masterSda); }
  void setSda(bool released) { drive(masterScl, released); }
  bool scl() const { return masterScl && !sclShorted; }
  bool sda() const { return masterSda && !(present && holdSda) && !sdaShorted; }

  void powerUp() {
    registers[0] = 0x0001;
    state = Idle;
    holdSda = false;
  }

  // Leaves it as a board that restarted in the middle of reading a byte finds
  // it: sending zeroes, its bit counter at `bit`.
  void cutOffMidByte(int bit) {
    state = Send;
    bits = bit;
    shift = 0;
    second = false;
    holdSda = true;
  }

 private:
  enum State { Idle, Receive, Send, Ignore } state = Idle;
  bool masterScl = true, masterSda = true;
  bool holdSda = false;
  int bits = 0;       // clocks into this byte, the acknowledge the ninth
  uint8_t shift = 0;
  int received = 0;   // bytes since the start
  uint8_t reg = 0;
  bool second = false;  // sending the high byte
  bool masterAcknowledged = false;
  uint8_t low = 0;

  uint16_t value(uint8_t r) const {
    if (r == 0x04) return registers[0] & 1 ? 0 : light;
    return registers[r & 7];
  }
  uint8_t outgoing() const { return (uint8_t)(value(reg) >> (second ? 8 : 0)); }

  void drive(bool nextScl, bool nextSda) {
    const bool wasScl = scl(), wasSda = sda();
    masterScl = nextScl;
    masterSda = nextSda;
    if (!present) return;
    if (wasScl && scl() && wasSda != sda()) return sda() ? onStop() : onStart();
    if (!wasScl && scl()) rising();
    if (wasScl && !scl()) falling();
  }
  void onStart() {
    if (state == Receive && bits > 1) ++protocolErrors;
    state = Receive;
    bits = 0;
    received = 0;
    holdSda = false;
  }
  void onStop() {
    state = Idle;
    holdSda = false;
  }
  void rising() {
    if (state == Receive && bits < 8) shift = (uint8_t)(shift << 1 | (sda() ? 1 : 0));
    if (state == Send && bits == 8) masterAcknowledged = !masterSda;
    ++bits;
  }
  void falling() {
    if (state == Receive) {
      if (bits == 8) {
        const bool ok = take(shift);
        holdSda = ok;
        if (!ok) state = Ignore;
      } else if (bits == 9) {
        bits = 0;
        holdSda = false;
        if (reading) {
          state = Send;
          second = false;
          shift = outgoing();
          holdSda = !(shift & 0x80);
        }
      }
    } else if (state == Send) {
      if (bits < 8) {
        holdSda = !(shift >> (7 - bits) & 1);
      } else if (bits == 8) {
        holdSda = false;
      } else {
        bits = 0;
        if (!masterAcknowledged) {
          state = Ignore;
          return;
        }
        second = !second;
        shift = outgoing();
        holdSda = !(shift & 0x80);
      }
    }
  }
  bool reading = false;
  bool take(uint8_t byte) {
    switch (received++) {
      case 0:
        reading = byte & 1;
        return byte >> 1 == 0x10;
      case 1: reg = byte; return reg < 8;
      case 2: low = byte; return true;
      case 3: registers[reg] = (uint16_t)(byte << 8 | low); return true;
      default: return false;
    }
  }
};

#endif
