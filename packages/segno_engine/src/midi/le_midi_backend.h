/*
 * le_midi_backend.h - the internal per-OS MIDI-capture backend seam.
 *
 * A thin vtable (a struct of function pointers) that the portable core
 * (midi.c) drives instead of calling CoreMIDI / ALSA / WinMM directly. The core
 * selects one backend with le_midi_select_backend (le_midi_internal.h) and owns
 * the le_midi handle, the lock-free message ring, the atomic callback pointer,
 * and the pure parser; a backend impl only enumerates ports, opens/closes one,
 * and feeds captured bytes back through le_midi_ring_push + le_midi_drain.
 *
 * This mirrors le_device_backend.h (the audio device seam) but is entirely
 * independent of the audio engine: MIDI capture has its own handle, its own
 * ring, and its own lifecycle.
 *
 * Each backend lives in its own OS-guarded translation unit
 * (midi_backend_{apple,linux,windows}.c). All three are listed unconditionally
 * in CMake; the two that don't match the build target compile to near-empty
 * objects (like engine_{linux,apple,windows}.c), and le_midi_select_backend
 * references only the matching one, so the others' factories need not link.
 * midi_backend_serial.c, the console's DIN sockets, is there on every host and
 * takes the ids that begin with "din:".
 *
 * Purely internal: NOT part of the FFI surface (segno_engine_api.h) or ffigen.
 */
#ifndef SEGNO_ENGINE_MIDI_BACKEND_H
#define SEGNO_ENGINE_MIDI_BACKEND_H

#include <stddef.h>
#include <stdint.h>

#include "segno_engine_api.h" /* le_midi (opaque), le_midi_info, le_result */

#ifdef __cplusplus
extern "C" {
#endif

/* One MIDI input backend. enumerate() is a static probe (no open handle).
 * open()/close() drive a single input port; both are idempotent and own all
 * OS-specific state, which they stash on the handle via le_midi_set_backend_state.
 * The core has already stored/cleared the callback pointer around these calls,
 * so a backend never touches the callback directly. */
typedef struct le_midi_backend {
  /* Fills `out` (room for `max`) with the host's MIDI input ports and writes the
   * count into *count (clamped to `max`). Returns LE_OK, or an le_result error;
   * degrades to *count = 0, LE_OK on an empty/again-unavailable host. */
  int32_t (*enumerate)(le_midi_info* out, int32_t max, int32_t* count);
  /* Opens the port matching `id` and starts capture, pushing parsed messages
   * through le_midi_ring_push(m, ...) and draining via le_midi_drain(m). On
   * success stores its OS state with le_midi_set_backend_state(m, state) and
   * returns LE_OK; on failure leaves no state and returns an le_result error. */
  int32_t (*open)(le_midi* m, const char* id);
  /* Stops capture and releases the OS state stored on `m`; idempotent (a no-op
   * when no state is set). Returns LE_OK or an le_result error. */
  int32_t (*close)(le_midi* m);
  /* 1 while the open port still receives from its device. NULL for a port that
   * cannot be unplugged. */
  int32_t (*connected)(le_midi* m);
} le_midi_backend;

/* ---- core services a backend calls (defined in midi.c) ---- */

/* Producer side of the Dart ring: parse one raw MIDI message and, if it is a
 * Note On/Off, Control Change or Program Change, push it onto the handle's
 * lock-free ring. Other messages (SysEx / real-time / aftertouch / pitch-bend /
 * pressure / data bytes) are dropped and 0 is returned. Backends call
 * le_midi_input, which calls this. Wait-free and allocation/lock/syscall free, so
 * it is safe to call directly from an OS MIDI callback (incl. WinMM MidiInProc).
 * Returns 1 when a message was enqueued, 0 when dropped or the ring was full. */
int le_midi_ring_push(le_midi* m, uint8_t status, uint8_t data1, uint8_t data2,
                      uint64_t ts_us);

/* The one entry a backend calls per received message (#1228): the message goes
 * to the bound engine port (le_midi_port.h) when its kind is one the engine
 * consumes, stamped `t_ns` (CLOCK_MONOTONIC, the base of le_now_ns), and then
 * to the Dart ring through le_midi_ring_push (Note, CC and Program only, with
 * ts_us = t_ns / 1000). Wait-free; safe from any OS MIDI thread. */
void le_midi_input(le_midi* m, uint8_t status, uint8_t data1, uint8_t data2,
                   uint64_t t_ns);

/* Splits a raw MIDI 1.0 byte stream (complete messages, no running status)
 * into messages and hands each to le_midi_input with `t_ns`. Real-time bytes
 * (0xF8-0xFF) are delivered where they appear, also between the bytes of
 * another message or inside a SysEx, and skipped over; SysEx is skipped; a
 * message cut short by a new status byte or the end of the buffer is
 * dropped. Used by the CoreMIDI backend. */
void le_midi_split(le_midi* m, const uint8_t* data, size_t len, uint64_t t_ns);

/* The data-byte count of a status byte below 0xF8; 0 for SysEx. */
int le_midi_data_len(uint8_t status);

/* Marks a gap on the bound engine port: the OS dropped messages before the
 * backend could read them (ALSA's -ENOSPC input overrun). Safe from the
 * backend's own thread. */
void le_midi_input_gap(le_midi* m);

/* Marks the bound engine port lost (the source device went away while the
 * capture was open). Safe from the backend's own thread. */
void le_midi_input_lost(le_midi* m);

/* Records whether the backend's capture thread got real-time priority:
 * 1 granted, -1 refused (see le_midi_priority_state). */
void le_midi_set_priority_state(le_midi* m, int32_t state);

/* Consumer side: pop every queued message and deliver each to the registered
 * callback (acquire-loaded; skipped once le_midi_close has nulled it). Call from
 * a backend-owned drain/worker thread, never from a restricted OS callback. */
void le_midi_drain(le_midi* m);

/* Per-handle backend state slot (the backend's own OS structs). */
void le_midi_set_backend_state(le_midi* m, void* state);
void* le_midi_get_backend_state(le_midi* m);

/* Names the physical device behind the handle being opened, where an input's
 * id is not also its output's. A device's input and output must get the same
 * text, and two devices different ones: the engine never sends clock to the
 * device it follows (#1228 D6). Called from open(); without it the id is the
 * name. */
void le_midi_set_device(le_midi* m, const char* device);
void le_midi_out_set_device(le_midi_out* m, const char* device);

/* ---- per-OS backend factories (each defined only in its matching TU) ---- */
const le_midi_backend* le_midi_apple_backend(void);
const le_midi_backend* le_midi_linux_backend(void);
const le_midi_backend* le_midi_windows_backend(void);

/* The serial (DIN) port, on every host: midi_backend_serial.c. */
const le_midi_backend* le_midi_serial_backend(void);

/* ---- MIDI output backend seam --------------------------------------------- *
 *
 * The send-side counterpart of le_midi_backend, kept entirely separate: output
 * has no ring, no callback, and no worker thread, so the portable core (midi.c)
 * only stores the backend pointer + its OS state and forwards open/close/send.
 * Each backend impl lives in the SAME OS-guarded TU as its input counterpart
 * (midi_backend_{apple,linux,windows}.c) and is selected by
 * le_midi_out_select_backend (le_midi_internal.h). */
typedef struct le_midi_out_backend {
  /* Fills `out` (room for `max`) with the host's MIDI *output* ports; writes the
   * count into *count (clamped to `max`). Returns LE_OK or an le_result error;
   * degrades to *count = 0, LE_OK on an empty/again-unavailable host. */
  int32_t (*enumerate)(le_midi_info* out, int32_t max, int32_t* count);
  /* Opens the destination matching `id`. On success stores its OS state with
   * le_midi_out_set_backend_state(m, state) and returns LE_OK; on failure leaves
   * no state and returns an le_result error. */
  int32_t (*open)(le_midi_out* m, const char* id);
  /* Closes the port and releases the OS state stored on `m`; idempotent (a no-op
   * when no state is set). Returns LE_OK or an le_result error. */
  int32_t (*close)(le_midi_out* m);
  /* Sends `len` raw bytes (short message or complete SysEx) to the open port.
   * Returns LE_OK, or LE_ERR_DEVICE when nothing is open / the OS rejects it. */
  int32_t (*send)(le_midi_out* m, const uint8_t* data, int32_t len);
  /* 1 while the open port still reaches its device. NULL for a port that
   * cannot be unplugged. Called while another thread may be in send. */
  int32_t (*connected)(le_midi_out* m);
} le_midi_out_backend;

/* The serial port's output (midi_backend_serial.c). */
const le_midi_out_backend* le_midi_serial_out_backend(void);

/* Per-handle output backend state slot (the backend's own OS structs). */
void le_midi_out_set_backend_state(le_midi_out* m, void* state);
void* le_midi_out_get_backend_state(le_midi_out* m);

/* ---- per-OS output backend factories (each defined only in its TU) ---- */
const le_midi_out_backend* le_midi_apple_out_backend(void);
const le_midi_out_backend* le_midi_linux_out_backend(void);
const le_midi_out_backend* le_midi_windows_out_backend(void);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_MIDI_BACKEND_H */
