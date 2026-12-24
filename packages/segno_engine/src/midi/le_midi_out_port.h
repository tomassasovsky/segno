/*
 * le_midi_out_port.h - what the engine sees of an open MIDI output (#1228
 * Part 6): the first member of every output handle, as le_midi_sink is of
 * every capture (le_midi_port.h). The engine reaches a handle only through
 * this, so it never links midi.c, and a test can stand in for a device.
 *
 * Control thread, except `send`: while the output is attached the engine's
 * MIDI-out scheduler is the only thread that calls it.
 */
#ifndef SEGNO_ENGINE_MIDI_OUT_PORT_H
#define SEGNO_ENGINE_MIDI_OUT_PORT_H

#include <stdint.h>

#include "le_midi_port.h" /* LE_MIDI_DEVICE_CHARS */

#ifdef __cplusplus
extern "C" {
#endif

typedef struct le_midi_out_port {
  int32_t (*send)(struct le_midi_out_port* p, const uint8_t* data,
                  int32_t len);
  /* While attached: takes the output off its engine. */
  void (*detach)(struct le_midi_out_port* p);
  void* engine;
  int32_t slot;
  /* The physical device, "" while closed (see le_midi_sink.device). */
  char device[LE_MIDI_DEVICE_CHARS];
} le_midi_out_port;

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_MIDI_OUT_PORT_H */
