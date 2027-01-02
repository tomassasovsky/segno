/* Chains of a rack that between them hold every device and every effect, for
 * the tests of chains that play at the same time (SEG-341). The includer has
 * CHECK. */
#ifndef SEGNO_TEST_RACK_EVERY_H
#define SEGNO_TEST_RACK_EVERY_H

#include <math.h>
#include <string.h>

#include "segno_engine_api.h"

enum { RKE_CHAINS = 11, RKE_EFFECTS = LE_INST_FX_SPECTRAL_RESONATOR, RKE_SR = 48000 };

static le_inst_chain rke_chain(int32_t rack, int32_t device) {
  const le_inst_range all = {0, 127, 0, 127};
  return (le_inst_chain){.rack = rack, .device = device, .pad_note = -1, .play_note = 60,
                         .key = all, .velocity = all, .out = -1};
}

/* A second of a sine for the devices that play samples; the others need none. */
static void rke_samples(le_engine* e, int32_t slot, int32_t chain, int32_t device) {
  static float wave[RKE_SR];
  for (int32_t i = 0; i < RKE_SR; ++i) wave[i] = 0.5f * sinf(6.2831853f * 220.0f * (float)i / RKE_SR);
  if (device == LE_INST_DEVICE_IMPULSE || device == LE_INST_DEVICE_DRUM_SAMPLER) {
    const double pad[LE_PAD_SAMPLE_SETTINGS] = {0.0, 0.0, (double)(RKE_SR - 1)};
    CHECK(le_engine_begin_pad_samples(e, device, slot, chain) == LE_OK);
    CHECK(le_engine_add_pad_sample(e, device, slot, chain, pad, NULL, wave, RKE_SR, 1, RKE_SR, NULL,
                                   0) == LE_OK);
    CHECK(le_engine_commit_pad_samples(e, device, slot, chain) == LE_OK);
  }
  if (device != LE_INST_DEVICE_SAMPLER) return;
  float z[LE_SAMPLER_ZONE_SETTINGS] = {0};
  z[LE_SMP_ZONE_KEY_MAX] = z[LE_SMP_ZONE_KEY_FADE_MAX] = 127.0f;
  z[LE_SMP_ZONE_VEL_MIN] = z[LE_SMP_ZONE_VEL_FADE_MIN] = 1.0f;
  z[LE_SMP_ZONE_VEL_MAX] = z[LE_SMP_ZONE_VEL_FADE_MAX] = 127.0f;
  z[LE_SMP_ZONE_ROOT_KEY] = 60.0f;
  z[LE_SMP_ZONE_TUNE_SCALE] = 100.0f;
  z[LE_SMP_ZONE_VOLUME] = 1.0f;
  z[LE_SMP_ZONE_END] = (float)(RKE_SR - 1);
  z[LE_SMP_ZONE_RELEASE_MODE] = 3.0f;
  CHECK(le_engine_begin_instrument_samples(e, slot, chain) == LE_OK);
  CHECK(le_engine_add_instrument_sample(e, slot, chain, z, NULL, wave, RKE_SR, 1, RKE_SR, NULL, 0,
                                        NULL) == LE_OK);
  CHECK(le_engine_commit_instrument_samples(e, slot, chain) == LE_OK);
}

/* Adds `c` to the rack being built, its samples with it. */
static int32_t rke_add(le_engine* e, int32_t slot, const le_inst_chain* c) {
  const int32_t at = le_engine_add_rack_chain(e, slot, c, NULL);
  CHECK(at >= 0);
  rke_samples(e, slot, at, c->device);
  return at;
}

/* Chain `i` of RKE_CHAINS: one device each, every effect among them. It plays
 * key 60. */
static int32_t rke_every(le_engine* e, int32_t slot, int32_t i) {
  const int32_t device = i + 1 < LE_INST_DEVICE_RACK ? i + 1 : LE_INST_DEVICE_DRUM_SAMPLER;
  const le_inst_chain c = rke_chain(-1, device);
  const int32_t at = rke_add(e, slot, &c);
  int32_t fx[RKE_EFFECTS], n = 0;
  for (int32_t id = 1 + i; id <= RKE_EFFECTS; id += RKE_CHAINS) fx[n++] = id;
  static float noise[RKE_SR / 4];
  uint32_t x = 1;
  for (int32_t k = 0; k < RKE_SR / 4; ++k) {
    x = x * 1664525u + 1013904223u;
    noise[k] = ((float)(x >> 16) / 32768.0f - 1.0f) * expf(-8.0f * (float)k / RKE_SR);
  }
  le_inst_fx_sound sounds[RKE_EFFECTS];
  memset(sounds, 0, sizeof(sounds));
  for (int32_t k = 0; k < n; ++k) {
    if (fx[k] == LE_INST_FX_HYBRID) sounds[k] = (le_inst_fx_sound){noise, RKE_SR / 4, 1, RKE_SR};
  }
  CHECK(le_engine_set_rack_chain_effects(e, slot, at, fx, n, NULL, sounds) == LE_OK);
  return at;
}

/* An arpeggio of steps of `ms` on chain `at`. */
static void rke_arp(le_engine* e, int32_t slot, int32_t at, float ms) {
  const int32_t kind = LE_NOTE_FX_ARPEGGIATOR;
  const float v[LE_NFX_ARP_PARAMS] = {[LE_NFX_ARP_TIME] = ms, [LE_NFX_ARP_GATE] = 20,
                                      [LE_NFX_ARP_OCTAVES] = 1, [LE_NFX_ARP_DISTANCE] = 12,
                                      [LE_NFX_ARP_DECAY] = 1000};
  CHECK(le_engine_set_rack_chain_note_effects(e, slot, at, &kind, 1, v) == LE_OK);
}

#endif /* SEGNO_TEST_RACK_EVERY_H */
