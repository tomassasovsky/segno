#include "pd_trigger.h"

#include <string.h>

/* Registers and NVM (FTP) controller bits, from ST's register map. */
#define REG_PD_COMMAND_CTRL 0x1Au
#define CMD_SEND 0x26u           /* send the message in TX_HEADER */
#define REG_VBUS_SELECT 0x21u    /* negotiated voltage, 100 mV steps */
#define REG_TX_HEADER_LOW 0x51u
#define MSG_SOFT_RESET 0x0Du
#define REG_DPM_PDO_NUMB 0x70u   /* live PDO count, from NVM at power-up */
#define REG_DPM_SNK_PDO1 0x85u   /* three live sink PDOs, LE32 each */
#define REG_RW_BUFFER 0x53u      /* one sector, in and out */
#define REG_RDO 0x91u            /* request data object of the contract, LE32 */
#define REG_FTP_PASSWORD 0x95u
#define FTP_PASSWORD 0x47u
#define REG_FTP_CTRL_0 0x96u
#define FTP_PWR 0x80u
#define FTP_RST_N 0x40u
#define FTP_REQ 0x10u
#define FTP_SECT 0x07u
#define REG_FTP_CTRL_1 0x97u
#define FTP_SER 0xF8u
#define FTP_OPCODE 0x07u
#define OP_READ 0x00u
#define OP_WRITE_PL 0x01u
#define OP_WRITE_SER 0x02u
#define OP_ERASE_SECTOR 0x05u
#define OP_PROG_SECTOR 0x06u
#define OP_SOFT_PROG_SECTOR 0x07u

/* Each NVM operation finishes in well under a second (an erase is the
 * slowest); a controller that never clears its request bit is abandoned. */
#define POLL_MS 10u
#define POLL_LIMIT 300u

static int put(const pd_trigger_bus *bus, uint8_t reg, uint8_t value) {
  return bus->write(bus->ctx, reg, &value, 1);
}

/* Starts the loaded opcode on `sector` and waits for the controller. */
static int run(const pd_trigger_bus *bus, uint8_t sector) {
  if (put(bus, REG_FTP_CTRL_0, (uint8_t)((sector & FTP_SECT) | FTP_PWR | FTP_RST_N | FTP_REQ)))
    return 1;
  for (uint32_t i = 0; i < POLL_LIMIT; ++i) {
    uint8_t ctrl;
    if (bus->read(bus->ctx, REG_FTP_CTRL_0, &ctrl, 1)) return 1;
    if (!(ctrl & FTP_REQ)) return 0;
    bus->sleep_ms(bus->ctx, POLL_MS);
  }
  return 1;
}

static int opcode(const pd_trigger_bus *bus, uint8_t op, uint8_t sector) {
  if (put(bus, REG_FTP_CTRL_1, (uint8_t)(op & FTP_OPCODE))) return 1;
  return run(bus, sector);
}

static int enter(const pd_trigger_bus *bus) {
  if (put(bus, REG_FTP_PASSWORD, FTP_PASSWORD)) return 1;
  if (put(bus, REG_FTP_CTRL_0, 0)) return 1; /* controller reset */
  return put(bus, REG_FTP_CTRL_0, FTP_PWR | FTP_RST_N);
}

/* Leaves the NVM powered down and locked, whatever happened before. */
static void leave(const pd_trigger_bus *bus) {
  (void)put(bus, REG_FTP_CTRL_0, FTP_RST_N);
  (void)put(bus, REG_FTP_PASSWORD, 0);
}

int pd_trigger_read_nvm(const pd_trigger_bus *bus, pd_trigger_nvm out) {
  int failed = enter(bus);
  for (uint8_t s = 0; !failed && s < PD_TRIGGER_SECTORS; ++s) {
    failed = opcode(bus, OP_READ, s) ||
             bus->read(bus->ctx, REG_RW_BUFFER, out[s], PD_TRIGGER_SECTOR_LEN);
  }
  leave(bus);
  return failed;
}

/* Erases all five sectors and programs them from `image`, in the order ST's
 * flasher and SparkFun's library run it: password, RW buffer cleared, NVM
 * controller reset and powered, then the erase opcodes (SER with every
 * sector, soft program, erase) and one write-and-program per sector. */
static int program(const pd_trigger_bus *bus, const pd_trigger_nvm image) {
  int failed = put(bus, REG_FTP_PASSWORD, FTP_PASSWORD) || put(bus, REG_RW_BUFFER, 0) ||
               put(bus, REG_FTP_CTRL_0, 0) || put(bus, REG_FTP_CTRL_0, FTP_PWR | FTP_RST_N) ||
               put(bus, REG_FTP_CTRL_1, (uint8_t)((0x1Fu << 3) | OP_WRITE_SER)) ||
               run(bus, 0) || opcode(bus, OP_SOFT_PROG_SECTOR, 0) ||
               opcode(bus, OP_ERASE_SECTOR, 0);
  for (uint8_t s = 0; !failed && s < PD_TRIGGER_SECTORS; ++s) {
    failed = bus->write(bus->ctx, REG_RW_BUFFER, image[s], PD_TRIGGER_SECTOR_LEN) ||
             put(bus, REG_FTP_CTRL_0, FTP_PWR | FTP_RST_N) ||
             opcode(bus, OP_WRITE_PL, 0) || opcode(bus, OP_PROG_SECTOR, s);
  }
  leave(bus);
  return failed;
}

/* NVM current codes: 0.25 A steps to 3 A, then 0.5 A steps (SparkFun's
 * mapping). Voltages are 50 mV steps. */
#define CODE_0A5 1u   /* 4 * 0.5 - 1 */
#define CODE_3A 11u   /* 4 * 3 - 1 */
#define CODE_5A 15u   /* 2 * 5 + 5 */
#define V_20 400u     /* 20 V / 50 mV */

void pd_trigger_apply_profile(const pd_trigger_nvm in, pd_trigger_nvm out) {
  memcpy(out, in, sizeof(pd_trigger_nvm));
  /* Sector 3, byte 2 is all profile: PDO1 current (7:4), external power (3)
   * off, PDO count (2:1), USB comms (0) off. */
  out[3][2] = (uint8_t)((CODE_0A5 << 4) | (3u << 1));
  out[3][4] = (uint8_t)((out[3][4] & 0xF0u) | CODE_3A);         /* PDO2 current */
  out[3][5] = (uint8_t)((out[3][5] & 0x0Fu) | (CODE_5A << 4));  /* PDO3 current */
  /* PDO2 voltage: bits 1:0 in sector 4 byte 0 (7:6), bits 9:2 in byte 1. */
  out[4][0] = (uint8_t)((out[4][0] & 0x3Fu) | ((V_20 & 0x03u) << 6));
  out[4][1] = (uint8_t)(V_20 >> 2);
  /* PDO3 voltage: bits 7:0 in sector 4 byte 2, bits 9:8 in byte 3 (1:0). */
  out[4][2] = (uint8_t)(V_20 & 0xFFu);
  out[4][3] = (uint8_t)((out[4][3] & 0xFCu) | (V_20 >> 8));
  /* Sector 4, byte 6: REQ_SRC_CURRENT (4) and POWER_ONLY_ABOVE_5V (3). */
  out[4][6] = (uint8_t)(out[4][6] | 0x18u);
}

uint8_t pd_trigger_provision(const pd_trigger_bus *bus) {
  pd_trigger_nvm found, want, back;
  if (pd_trigger_read_nvm(bus, found)) return PEDAL_PD_PROFILE_NOT_READ;
  pd_trigger_apply_profile(found, want);
  if (memcmp(found, want, sizeof(pd_trigger_nvm)) == 0) return PEDAL_PD_PROFILE_MATCHES;
  if (program(bus, want) || pd_trigger_read_nvm(bus, back) ||
      memcmp(back, want, sizeof(pd_trigger_nvm)) != 0)
    return PEDAL_PD_PROFILE_WRITE_FAILED;
  return PEDAL_PD_PROFILE_WRITTEN;
}

int pd_trigger_read_contract(const pd_trigger_bus *bus, pd_trigger_contract *out) {
  uint8_t rdo[4], volts;
  memset(out, 0, sizeof(*out));
  if (bus->read(bus->ctx, REG_RDO, rdo, 4) || bus->read(bus->ctx, REG_VBUS_SELECT, &volts, 1))
    return 1;
  const uint32_t value = (uint32_t)rdo[0] | (uint32_t)rdo[1] << 8 | (uint32_t)rdo[2] << 16 |
                         (uint32_t)rdo[3] << 24;
  if (!value) return 0; /* no explicit contract */
  /* Fixed-supply RDO: bits 9:0 max operating current, 19:10 operating
   * current (10 mA each), bit 26 capability mismatch. */
  out->max_milliamps = (uint16_t)((value & 0x3FFu) * 10u);
  out->milliamps = (uint16_t)(((value >> 10) & 0x3FFu) * 10u);
  out->mismatch = (uint8_t)((value >> 26) & 1u);
  out->millivolts = (uint16_t)(volts * 100u);
  return 0;
}

/* A fixed-supply sink PDO: bits 19:10 voltage (50 mV), 9:0 current (10 mA).
 * In PDO1, bit 27 is unconstrained (external) power and bit 26 USB comms,
 * both off in the console profile. Other bits stay as the chip has them. */
#define PDO_FIELDS 0x000FFFFFu
#define PDO1_PROFILE_FLAGS 0x0C000000u

static uint32_t pdo(uint32_t found, uint16_t millivolts, uint16_t milliamps) {
  return (found & ~PDO_FIELDS) | (uint32_t)(millivolts / 50u) << 10 | (uint32_t)(milliamps / 10u);
}

static uint32_t le32(const uint8_t *b) {
  return (uint32_t)b[0] | (uint32_t)b[1] << 8 | (uint32_t)b[2] << 16 | (uint32_t)b[3] << 24;
}

static void put_le32(uint8_t *b, uint32_t v) {
  for (uint8_t i = 0; i < 4; ++i) b[i] = (uint8_t)(v >> (8 * i));
}

#define FULL_MILLIAMPS 5000u
#define CONTRACT_POLLS 20u /* of POLL_CONTRACT_MS: a new contract within 1 s */
#define POLL_CONTRACT_MS 50u

uint8_t pd_trigger_renegotiate(const pd_trigger_bus *bus) {
  pd_trigger_contract c;
  if (pd_trigger_read_contract(bus, &c)) return PD_TRIGGER_RENEGOTIATE_NOT_READ;
  if (c.millivolts != 20000u || c.milliamps >= c.max_milliamps)
    return PD_TRIGGER_RENEGOTIATE_NOT_NEEDED;
  const uint16_t offer = c.max_milliamps < FULL_MILLIAMPS ? c.max_milliamps : FULL_MILLIAMPS;

  uint8_t count, found[12], want[12];
  if (bus->read(bus->ctx, REG_DPM_PDO_NUMB, &count, 1) ||
      bus->read(bus->ctx, REG_DPM_SNK_PDO1, found, sizeof(found)))
    return PD_TRIGGER_RENEGOTIATE_NOT_READ;
  put_le32(&want[0], pdo(le32(&found[0]), 5000u, 500u) & ~PDO1_PROFILE_FLAGS);
  put_le32(&want[4], pdo(le32(&found[4]), 20000u, 3000u));
  put_le32(&want[8], pdo(le32(&found[8]), 20000u, offer));
  if ((count & 0x07u) == 3u && memcmp(found, want, sizeof(want)) == 0)
    return PD_TRIGGER_RENEGOTIATE_NOT_NEEDED;

  if (put(bus, REG_DPM_PDO_NUMB, (uint8_t)((count & ~0x07u) | 3u)) ||
      bus->write(bus->ctx, REG_DPM_SNK_PDO1, want, sizeof(want)) ||
      put(bus, REG_TX_HEADER_LOW, MSG_SOFT_RESET) || put(bus, REG_PD_COMMAND_CTRL, CMD_SEND))
    return PD_TRIGGER_RENEGOTIATE_NOT_READ;
  for (uint32_t i = 0; i < CONTRACT_POLLS; ++i) {
    bus->sleep_ms(bus->ctx, POLL_CONTRACT_MS);
    if (pd_trigger_read_contract(bus, &c) == 0 && c.millivolts == 20000u && c.milliamps == offer)
      return PD_TRIGGER_RENEGOTIATE_DONE;
  }
  return PD_TRIGGER_RENEGOTIATE_NO_CONTRACT;
}
