// The PD trigger driver against a simulated STUSB4500: provisioning a board
// on the shipped NVM, leaving a provisioned one alone, failures, decoding
// the live contract the bench unit reported (#1352), and renegotiating a
// contract that takes less than the source offers (SEG-136).
#include <cassert>
#include <cstdio>
#include <cstring>

#include "pd_trigger.h"
#include "stusb4500_sim.h"

namespace {

using stusb_sim::busRead;
using stusb_sim::busWrite;
using stusb_sim::chip;
using stusb_sim::Chip;

uint32_t slept = 0;
void busSleep(void *, uint32_t ms) { slept += ms; }

const pd_trigger_bus bus = {busWrite, busRead, busSleep, nullptr};

// The SparkFun board's shipped NVM: three PDOs, 20 V at 1 A on PDO3.
const pd_trigger_nvm shipped = {
    {0x00, 0x00, 0xB0, 0xAA, 0x00, 0x45, 0x00, 0x00},
    {0x10, 0x40, 0x9C, 0x1C, 0xFF, 0x01, 0x3C, 0xDF},
    {0x02, 0x40, 0x0F, 0x00, 0x32, 0x00, 0xFC, 0xF1},
    {0x00, 0x19, 0x56, 0xAF, 0xF5, 0x35, 0x5F, 0x00},
    {0x00, 0x4B, 0x90, 0x21, 0x43, 0x00, 0x40, 0xFB},
};

void reset(const pd_trigger_nvm nvm) {
  chip = Chip();
  memcpy(chip.nvm, nvm, sizeof(pd_trigger_nvm));
}

// SparkFun's decoding of the profile fields.
double amps(uint8_t code) { return code == 0 ? 0 : code < 11 ? code * 0.25 + 0.25 : code * 0.5 - 2.5; }

void provisionsTheShippedBoard() {
  reset(shipped);
  assert(pd_trigger_provision(&bus) == PEDAL_PD_PROFILE_WRITTEN);
  const auto &n = chip.nvm;
  assert(((n[3][2] >> 1) & 3) == 3);                          // three PDOs
  assert(amps(n[3][2] >> 4) == 0.5);                          // PDO1
  assert(amps(n[3][4] & 0x0F) == 3.0);                        // PDO2
  assert(amps(n[3][5] >> 4) == 5.0);                          // PDO3
  assert(((n[4][1] << 2) | (n[4][0] >> 6)) == 400);           // PDO2 20 V
  assert((((n[4][3] & 3) << 8) | n[4][2]) == 400);            // PDO3 20 V
  assert((n[3][2] & 0x09) == 0);                              // no ext power, no USB comms
  assert(n[4][6] & 0x10 && n[4][6] & 0x08);                   // REQ_SRC_CURRENT, above 5 V only
  // Everything else is the board's own: UVLO/OVLO, flex current, GPIO.
  assert(memcmp(n[0], shipped[0], 8) == 0 && memcmp(n[1], shipped[1], 8) == 0 &&
         memcmp(n[2], shipped[2], 8) == 0);
  assert((n[3][4] & 0xF0) == (shipped[3][4] & 0xF0) && (n[3][5] & 0x0F) == (shipped[3][5] & 0x0F));
  assert(n[3][3] == shipped[3][3] && n[3][6] == shipped[3][6] && n[4][4] == shipped[4][4]);
  assert((n[4][3] & 0xFC) == (shipped[4][3] & 0xFC) && (n[4][6] & 0xE7) == (shipped[4][6] & 0xE7));
  // The proven full-erase sequence: every sector erased and programmed back,
  // and the NVM left locked.
  assert(chip.erased == 0x1F && chip.programmed == 0x1F && chip.bufferCleared);
  assert(chip.regs[0x95] == 0);
}

void leavesAProvisionedBoardAlone() {
  pd_trigger_nvm provisioned;
  pd_trigger_apply_profile(shipped, provisioned);
  reset(provisioned);
  assert(pd_trigger_provision(&bus) == PEDAL_PD_PROFILE_MATCHES);
  assert(chip.erased == 0 && chip.programmed == 0 && chip.regs[0x95] == 0);
  // A board missing only REQ_SRC_CURRENT (the bench unit before #1351) gets
  // that bit and nothing else changes.
  provisioned[4][6] &= (uint8_t)~0x10u;
  reset(provisioned);
  assert(pd_trigger_provision(&bus) == PEDAL_PD_PROFILE_WRITTEN);
  provisioned[4][6] |= 0x10u;
  assert(memcmp(chip.nvm, provisioned, sizeof(pd_trigger_nvm)) == 0);
}

void failures() {
  reset(shipped);
  chip.present = false;
  assert(pd_trigger_provision(&bus) == PEDAL_PD_PROFILE_NOT_READ);

  reset(shipped);
  chip.corruptProgram = true;
  assert(pd_trigger_provision(&bus) == PEDAL_PD_PROFILE_WRITE_FAILED);

  // A controller that never finishes is abandoned in bounded time.
  reset(shipped);
  chip.stuck = true;
  slept = 0;
  assert(pd_trigger_provision(&bus) == PEDAL_PD_PROFILE_NOT_READ);
  assert(slept > 0 && slept <= 5000 && chip.regs[0x95] == 0);
}

void setRdo(uint32_t rdo, uint8_t volts) {
  for (uint8_t i = 0; i < 4; ++i) chip.regs[0x91 + i] = (uint8_t)(rdo >> (8 * i));
  chip.regs[0x21] = volts;
}

void decodesTheContract() {
  reset(shipped);
  pd_trigger_contract c;
  // The bench unit before its power cycle: PDO2 matched, 3 A of 4.7 A.
  setRdo(0x4004B1D6u, 200);
  assert(pd_trigger_read_contract(&bus, &c) == 0);
  assert(c.millivolts == 20000 && c.milliamps == 3000 && c.max_milliamps == 4700 && !c.mismatch);
  // After it: all 4.7 A.
  setRdo(0x400759D6u, 200);
  assert(pd_trigger_read_contract(&bus, &c) == 0);
  assert(c.milliamps == 4700 && c.max_milliamps == 4700);
  setRdo(0x4004B1D6u | (1u << 26), 200);
  assert(pd_trigger_read_contract(&bus, &c) == 0 && c.mismatch);
  setRdo(0, 50);  // no explicit contract
  assert(pd_trigger_read_contract(&bus, &c) == 0 && c.millivolts == 0 && c.milliamps == 0);
  chip.present = false;
  c.milliamps = 1;
  assert(pd_trigger_read_contract(&bus, &c) != 0 && c.milliamps == 0);
}

// The live PDO registers a shipped board powers up with (UM2650's reset
// values): PDO1 5 V / 1 A with USB comms, PDO2 15 V / 1.5 A, PDO3 20 V / 1 A.
const uint8_t shippedLive[12] = {0x64, 0x90, 0x01, 0x04, 0x96, 0xB0, 0x04, 0x00,
                                 0x64, 0x40, 0x06, 0x00};

// A trigger on a 20 V source offering `offer` mA, holding the contract `rdo`.
void onSource(uint16_t offer, uint32_t rdo, const uint8_t live[12]) {
  pd_trigger_nvm provisioned;
  pd_trigger_apply_profile(shipped, provisioned);
  reset(provisioned);
  chip.offerMilliamps = offer;
  chip.regs[0x70] = 3;
  memcpy(&chip.regs[0x85], live, 12);
  setRdo(rdo, 200);
  slept = 0;
}

// Fixed-supply PDO fields: volts in 50 mV, amps in 10 mA.
uint32_t pdoVolts(uint32_t p) { return ((p >> 10) & 0x3FF) * 50; }
uint32_t pdoAmps(uint32_t p) { return (p & 0x3FF) * 10; }

void takesTheOfferWithoutAPowerCycle() {
  // The shipped board's contract, PDO3 at 1 A of 4.7 A, after the NVM write.
  onSource(4700, 3u << 28 | 100u << 10 | 470u, shippedLive);
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_DONE);
  assert(chip.softResets == 1 && chip.regs[0x51] == 0x0D);
  assert(chip.regs[0x70] == 3);
  assert(pdoVolts(chip.livePdo(0)) == 5000 && pdoAmps(chip.livePdo(0)) == 500);
  assert((chip.livePdo(0) & 0x0C000000u) == 0);  // no USB comms, no external power
  assert(pdoVolts(chip.livePdo(1)) == 20000 && pdoAmps(chip.livePdo(1)) == 3000);
  assert(pdoVolts(chip.livePdo(2)) == 20000 && pdoAmps(chip.livePdo(2)) == 4700);
  pd_trigger_contract c;
  assert(pd_trigger_read_contract(&bus, &c) == 0);
  assert(c.millivolts == 20000 && c.milliamps == 4700 && c.max_milliamps == 4700);
  // It touched no NVM, and a full contract is left alone.
  assert(chip.erased == 0 && chip.programmed == 0);
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_NOT_NEEDED);
  assert(chip.softResets == 1);

  // The bench unit before its power cycle: PDO2 at 3 A of 4.7 A, the live
  // registers already the profile's except PDO3's 5 A.
  uint8_t profileLive[12];
  memcpy(profileLive, &chip.regs[0x85], 12);
  profileLive[8] = (uint8_t)(500 & 0xFF);
  profileLive[9] = (uint8_t)((profileLive[9] & 0xFC) | (500 >> 8));
  onSource(4700, 0x4004B1D6u, profileLive);
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_DONE);
  assert(pd_trigger_read_contract(&bus, &c) == 0 && c.milliamps == 4700);
  assert(chip.regs[0x94] >> 4 == 3);  // PDO3 matched

  // An offer over 5 A is asked for up to the profile's 5 A.
  onSource(6000, 2u << 28 | 300u << 10 | 600u, shippedLive);
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_DONE);
  assert(pdoAmps(chip.livePdo(2)) == 5000);
  assert(pd_trigger_read_contract(&bus, &c) == 0 && c.milliamps == 5000);
}

void aSourceThatNeverAnswers() {
  // The wait ends within a second.
  onSource(4700, 3u << 28 | 100u << 10 | 470u, shippedLive);
  chip.ignoresSoftReset = true;
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_NO_CONTRACT);
  assert(slept >= 1000 && slept <= 1100 && chip.softResets == 1);
}

void leavesOtherContractsAlone() {
  onSource(4700, 0, shippedLive);  // no explicit contract
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_NOT_NEEDED);
  assert(chip.writes == 0);
  onSource(3000, 1u << 28 | 50u << 10 | 300u, shippedLive);
  chip.regs[0x21] = 50;  // a 5 V contract: the source has no 20 V to give
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_NOT_NEEDED);
  assert(chip.writes == 0);
  onSource(4700, 0x400759D6u, shippedLive);  // already the whole offer
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_NOT_NEEDED);
  assert(chip.writes == 0);
  // A mismatch: the RDO's maximum is the sink's 5 A, not an offer.
  onSource(2000, 1u << 26 | 2u << 28 | 200u << 10 | 500u, shippedLive);
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_NOT_NEEDED);
  assert(chip.writes == 0);
  chip.present = false;
  assert(pd_trigger_renegotiate(&bus) == PD_TRIGGER_RENEGOTIATE_NOT_READ);
}

}  // namespace

int main() {
  provisionsTheShippedBoard();
  leavesAProvisionedBoardAlone();
  failures();
  decodesTheContract();
  takesTheOfferWithoutAPowerCycle();
  aSourceThatNeverAnswers();
  leavesOtherContractsAlone();
  std::puts("PD trigger: provisioning, failures, contract decoding and renegotiation: ALL PASSED");
}
