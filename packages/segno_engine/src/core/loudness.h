/*
 * loudness.h — brings a recording to one loudness, without a peak over the
 * ceiling (SEG-350). Two passes over the same frames:
 *
 *   1. le_loud_meter_*: hears the recording and gives the one gain that
 *      brings the LIMITED result to LE_LOUD_TARGET_LUFS;
 *   2. le_loud_limiter_*: applies that gain and holds the peaks.
 *
 * Loudness is ITU-R BS.1770-4 integrated loudness: K-weighted, 400 ms blocks
 * every 100 ms, gated at -70 LUFS and at 10 LU under the mean. A mono
 * recording counts twice, because it plays from both speakers.
 *
 * Limiting takes loudness away, so the gain cannot be read off the
 * recording's own loudness. The meter therefore runs the limiter's gain curve
 * for LE_LOUD_CANDIDATES gains at once, a millisecond at a time, and
 * measures each result. Its memory is fixed, whatever the length.
 *
 * Plain C without an engine, a file or a thread. Not for the audio thread.
 */
#ifndef SEGNO_LOUDNESS_H
#define SEGNO_LOUDNESS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LE_LOUD_TARGET_LUFS (-12.0)
/* 0.5 dB under the -1 dBTP that a lossy encoder needs: the peak between two
 * samples is read at four points, which can miss the top of it. */
#define LE_LOUD_CEILING_DB (-1.5)
/* The most a quiet recording is raised, so that noise stays noise. One under
 * -32 LUFS always ends under the target. */
#define LE_LOUD_MAX_GAIN_DB 20
#define LE_LOUD_MIN_GAIN_DB (-40)
#define LE_LOUD_CANDIDATES (LE_LOUD_MAX_GAIN_DB - LE_LOUD_MIN_GAIN_DB + 1)
/* 60 dB over full scale, where the file decoder refuses a sample too: what is
 * louder, or no number at all, is damage and counts as silence. */
#define LE_LOUD_MAX_SAMPLE 1000.0f

typedef struct le_loud_meter le_loud_meter;
typedef struct le_loud_limiter le_loud_limiter;

/* NULL without memory, or for other than 1 or 2 channels at 8 to 192 kHz. */
le_loud_meter* le_loud_meter_new(int32_t sample_rate, int32_t channels);
void le_loud_meter_free(le_loud_meter* m);

/* Hears `frames` more interleaved frames. */
void le_loud_meter_push(le_loud_meter* m, const float* in, int32_t frames);

/* The gain for the whole recording, linear. 1 when nothing in it can be
 * measured: it is silent, or shorter than one block. Call once, at the end. */
double le_loud_meter_gain(le_loud_meter* m);

/* The loudness of the recording as it would be after gain `gain_db` (a whole
 * number of dB) and the limiter, in LUFS; -INFINITY when it cannot be
 * measured. After le_loud_meter_gain. */
double le_loud_meter_result(const le_loud_meter* m, int32_t gain_db);

/* NULL as for the meter. */
le_loud_limiter* le_loud_limiter_new(int32_t sample_rate, int32_t channels,
                                     double gain);
void le_loud_limiter_free(le_loud_limiter* l);

/* Takes `frames` interleaved frames and writes those that are ready to `out`,
 * which may hold as many. The first ones come later, by a few milliseconds of
 * lookahead; pushing silence (NULL) brings the last ones out. Returns the
 * frames written. */
int32_t le_loud_limiter_push(le_loud_limiter* l, const float* in,
                             int32_t frames, float* out);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_LOUDNESS_H */
