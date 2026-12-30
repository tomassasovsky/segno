/*
 * instrument_fx_convolver.h — plays stereo sound through an impulse
 * response, for the effects after an instrument (SEG-109). Exact and without
 * delay: the response's first frames are applied directly, the rest in the
 * frequency domain, in short blocks and then in long and longer ones whose
 * work is spread over the blocks before it is heard.
 */
#ifndef SEGNO_INSTRUMENT_FX_CONVOLVER_H
#define SEGNO_INSTRUMENT_FX_CONVOLVER_H

#include <stddef.h>
#include <stdint.h>

/* The most frames le_fx_convolver_process takes at once. */
#define LE_FX_CONVOLVER_MAX 256

typedef struct le_fx_convolver le_fx_convolver;

/* Off the audio thread. A convolver for the response `h`: `frames` frames of
 * each of its `channels`, one channel after another. 1 channel plays both
 * sides; 2 play a side each; 4 are what the left input gives the left and the
 * right, then what the right input gives them. One allocation, to free with
 * le_rt_free; NULL for another shape, or out of memory. */
le_fx_convolver* le_fx_convolver_new(const float* h, int32_t frames, int32_t channels);

/* The bytes le_fx_convolver_new takes for such a response, 0 for a shape it
 * refuses. */
size_t le_fx_convolver_bytes(int32_t frames, int32_t channels);

/* Audio thread. The response to the input's next `frames` frames; the outputs
 * are not the inputs. */
void le_fx_convolver_process(le_fx_convolver* c, const float* in_l, const float* in_r,
                             float* out_l, float* out_r, int32_t frames);

/* Audio thread. Forgets the input so far, a bounded piece a call: 1 once all
 * of it is gone. Nothing is to be processed in between. */
int le_fx_convolver_reset(le_fx_convolver* c);

#endif /* SEGNO_INSTRUMENT_FX_CONVOLVER_H */
