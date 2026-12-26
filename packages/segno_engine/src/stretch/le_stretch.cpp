/*
 * le_stretch.cpp — the one C++ translation unit that includes Signalsmith
 * Stretch (see le_stretch.h). Vendored at
 * packages/segno_engine/third_party/signalsmith-stretch (tag 1.1.0, MIT); the
 * relative include keeps every build (CMake, run_native_tests.sh, the
 * benches) free of a new include path.
 *
 * Exception safety: every exported function is noexcept, and every one that
 * reaches the library or allocates catches everything inside, so a
 * std::bad_alloc or std::length_error becomes NULL / LE_STRETCH_ERR_ALLOC
 * instead of unwinding into C frames (which ends in std::terminate). The
 * getters only read geometry stored at configure time and cannot throw.
 */
#include "le_stretch.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <memory>
#include <new>
#include <vector>

#include "../../third_party/signalsmith-stretch/signalsmith-stretch.h"

struct le_stretch {
  signalsmith::stretch::SignalsmithStretch<float> st;
  int32_t channels;
  int32_t sample_rate;
  int32_t cheaper;
  explicit le_stretch(uint32_t seed) : st((long)seed), channels(0),
                                       sample_rate(0), cheaper(0) {}
};

namespace {

/* Frames fed to the stretcher per process() call by the offline render; the
 * output side of a call is at most this many frames plus two (rounding). */
constexpr int32_t kRenderChunk = 512;

/* Whether [a, a + na) and [b, b + nb) share a float. Compared as addresses,
 * since relational operators on pointers into different arrays are
 * unspecified. */
bool spans_overlap(const float* a, int32_t na, const float* b, int32_t nb) {
  const auto x = reinterpret_cast<std::uintptr_t>(a);
  const auto y = reinterpret_cast<std::uintptr_t>(b);
  return x < y + (std::uintptr_t)nb * sizeof(float) &&
         y < x + (std::uintptr_t)na * sizeof(float);
}

le_stretch* create_or_throw(int32_t channels, int32_t sample_rate,
                            int32_t cheaper, uint32_t seed) {
  std::unique_ptr<le_stretch> s(new le_stretch(seed));
  s->channels = channels;
  s->sample_rate = sample_rate;
  s->cheaper = cheaper;
  if (cheaper) {
    s->st.presetCheaper(channels, (float)sample_rate);
  } else {
    s->st.presetDefault(channels, (float)sample_rate);
  }
  return s.release();
}

/* The offline render (see le_stretch.h). Arguments are already validated.
 * Throws only what allocation throws; the exported wrapper catches.
 *
 * The stretcher sees a virtual input of W + in_frames + W frames, W = block +
 * interval: W frames of pre-roll (the lap's tail when cyclic, silence
 * otherwise), the lap, then W frames of run-out (the lap's head when cyclic,
 * silence otherwise). It is never materialised: the lap is fed straight from
 * in[], and only chunks that touch the pre-roll or the run-out are assembled
 * in a W-frame scratch. On the output side, the first `discard` frames and
 * anything past out_frames go to a small sink; every chunk wholly inside the
 * requested window is written straight into out[].
 *
 * Alignment (library README, "Seeking and starting"): after a seek of W
 * frames the processing time sits input_latency frames before in[0], so the
 * output that precedes in[0]'s content is output_latency + input_latency *
 * ratio frames: `discard`. The run-out carries the processing time past the
 * end of the lap before the flush drains output_latency frames of tail. */
int32_t render_offline(const float* const* in, int32_t in_frames,
                       int32_t channels, int32_t sample_rate, double ratio,
                       float semitones, float tonality_limit, int32_t cheaper,
                       uint32_t seed, int32_t cyclic, float* const* out,
                       int32_t out_frames) {
  std::unique_ptr<le_stretch> s(
      create_or_throw(channels, sample_rate, cheaper, seed));
  s->st.setTransposeSemitones(semitones, tonality_limit);

  const int32_t W = s->st.blockSamples() + s->st.intervalSamples();
  const int32_t in_lat = s->st.inputLatency();
  const int32_t out_lat = s->st.outputLatency();
  const int64_t in_end = (int64_t)in_frames + W; /* lap + run-out */
  const int64_t out_target = std::llround((double)in_end * ratio);
  const int64_t total_out = out_target + out_lat;
  const int64_t discard =
      out_lat + (int64_t)std::llround((double)in_lat * ratio);
  if (discard + out_frames > total_out) {
    return LE_STRETCH_ERR_INVALID; /* out_frames inconsistent with ratio */
  }

  /* At most kRenderChunk input frames per call, and few enough that the
   * output side stays near kRenderChunk too when ratio > 1. */
  const int32_t step_in = std::max<int32_t>(
      1, (int32_t)std::min<double>(kRenderChunk, kRenderChunk / ratio));
  const int32_t out_step_max =
      (int32_t)std::ceil((double)step_in * ratio) + 2;
  const size_t in_scratch = (size_t)std::max(W, step_in);
  const size_t out_scratch = (size_t)std::max(out_lat, out_step_max);

  std::vector<float> in_buf((size_t)channels * in_scratch);
  std::vector<float> out_buf((size_t)channels * out_scratch);
  std::vector<const float*> in_ptr((size_t)channels);
  std::vector<float*> out_ptr((size_t)channels);

  /* Virtual input frame k in [-W, in_end): the lap, wrapped when cyclic. */
  const auto sample_at = [&](int32_t c, int64_t k) -> float {
    if (k >= 0 && k < in_frames) return in[c][k];
    if (!cyclic) return 0.0f;
    int64_t m = k % in_frames;
    if (m < 0) m += in_frames;
    return in[c][m];
  };
  /* Points in_ptr at n virtual frames from k: in[] itself when they lie in
   * the lap, otherwise a copy in the scratch. */
  const auto point_input = [&](int64_t k, int32_t n) {
    const bool in_lap = k >= 0 && k + n <= in_frames;
    for (int32_t c = 0; c < channels; ++c) {
      if (in_lap) {
        in_ptr[(size_t)c] = in[c] + k;
        continue;
      }
      float* dst = in_buf.data() + (size_t)c * in_scratch;
      for (int32_t i = 0; i < n; ++i) dst[i] = sample_at(c, k + i);
      in_ptr[(size_t)c] = dst;
    }
  };
  /* Copies the part of a scratch output chunk at stream frame `at` that
   * falls inside [discard, discard + out_frames) into out[]. */
  const auto keep_output = [&](int64_t at, int32_t n) {
    const int64_t from = std::max<int64_t>(at, discard);
    const int64_t to = std::min<int64_t>(at + n, discard + out_frames);
    if (from >= to) return;
    for (int32_t c = 0; c < channels; ++c) {
      const float* src = out_buf.data() + (size_t)c * out_scratch + (from - at);
      std::copy(src, src + (to - from), out[c] + (from - discard));
    }
  };

  point_input(-W, W);
  s->st.seek(in_ptr.data(), (int)W, 1.0 / ratio);

  int64_t q = 0;        /* next virtual input frame */
  int64_t produced = 0; /* output frames so far */
  while (q < in_end) {
    const int32_t n_in = (int32_t)std::min<int64_t>(step_in, in_end - q);
    const int64_t target = std::llround((double)(q + n_in) * ratio);
    const int32_t n_out = (int32_t)(target - produced);
    point_input(q, n_in);
    const bool direct =
        produced >= discard && produced + n_out <= discard + out_frames;
    for (int32_t c = 0; c < channels; ++c) {
      out_ptr[(size_t)c] = direct ? out[c] + (produced - discard)
                                  : out_buf.data() + (size_t)c * out_scratch;
    }
    s->st.process(in_ptr.data(), (int)n_in, out_ptr.data(), (int)n_out);
    if (!direct) keep_output(produced, n_out);
    q += n_in;
    produced = target;
  }
  for (int32_t c = 0; c < channels; ++c) {
    out_ptr[(size_t)c] = out_buf.data() + (size_t)c * out_scratch;
  }
  s->st.flush(out_ptr.data(), (int)out_lat);
  keep_output(produced, out_lat);
  return LE_STRETCH_OK;
}

/* Crosses from u to v over n frames, every channel with one gain. The two are
 * versions of the same sound, so they are correlated, and a fixed law swells
 * (equal-power, in phase) or dips (out of phase) by several dB. The crossfade
 * is linear, a = 1 - b, scaled so its power is the linear blend of the two
 * signals' own local powers:
 *   g^2 (a^2 Puu + b^2 Pvv + 2 a b Puv) = a Puu + b Pvv,
 * from sliding 2.5 ms sums, so the law follows the pair's correlation as it
 * moves (r = 1 is plain equal-gain, r = 0 equal-power), capped at +12 dB where
 * they cancel. The sums run over every channel, so a stereo image keeps its
 * balance. Deterministic: the offline renderer replays the same arithmetic.
 * out[] may be u or v itself. */
void crossfade(const float* const* u, const float* const* v, int32_t channels,
               int32_t n, int32_t sample_rate, float* const* out) {
  const int32_t half = std::max(1, sample_rate / 800);
  std::vector<double> suv((size_t)n + 1), suu((size_t)n + 1),
      svv((size_t)n + 1);
  for (int32_t k = 0; k < n; ++k) {
    /* Accumulated straight onto the running sums, so one channel computes
     * exactly what the mono render always did (one fused add per sum). */
    double puv = suv[(size_t)k], puu = suu[(size_t)k], pvv = svv[(size_t)k];
    for (int32_t ch = 0; ch < channels; ++ch) {
      const double x = u[ch][(size_t)k];
      const double y = v[ch][(size_t)k];
      puv = puv + x * y;
      puu = puu + x * x;
      pvv = pvv + y * y;
    }
    suv[(size_t)k + 1] = puv;
    suu[(size_t)k + 1] = puu;
    svv[(size_t)k + 1] = pvv;
  }
  for (int32_t k = 0; k < n; ++k) {
    const size_t lo = (size_t)std::max(0, k - half);
    const size_t hi = (size_t)std::min(n, k + half + 1);
    const double puv = suv[hi] - suv[lo], puu = suu[hi] - suu[lo],
                 pvv = svv[hi] - svv[lo];
    const double b = (double)k / (double)n, a = 1.0 - b;
    const double mix = a * a * puu + b * b * pvv + 2.0 * a * b * puv;
    const double want = a * puu + b * pvv;
    const double g = mix * 16.0 > want && mix > 0.0
                         ? std::sqrt(want / mix)
                         : want > 0.0 ? 4.0 : 1.0;
    for (int32_t ch = 0; ch < channels; ++ch) {
      out[ch][k] =
          (float)(g * (v[ch][(size_t)k] * b + u[ch][(size_t)k] * a));
    }
  }
}

/* le_stretch_render_map's work: the lap through one stretcher whose ratio
 * follows the points, then the loop point folded as render_loop_planar does.
 *
 * A frame at input time x leaves the stretcher when it has been fed up to
 * x + input_latency, plus output_latency frames. So by input time q the
 * output has to have reached heard(q - input_latency): that is what each call
 * is asked for, and the constant part is skipped. */
void render_map(const float* const* in, int32_t channels, int32_t frames,
                int32_t sample_rate, int32_t cyclic, const double* at,
                const double* heard, int32_t points, int32_t cheaper,
                uint32_t seed, int32_t fold, float* const* out) {
  std::unique_ptr<le_stretch> s(
      create_or_throw(channels, sample_rate, cheaper, seed));
  const int32_t W = s->st.blockSamples() + s->st.intervalSamples();
  const int32_t in_lat = s->st.inputLatency();
  const int32_t out_lat = s->st.outputLatency();
  fold = cyclic ? std::min(fold, frames / 2) : 0;

  /* Heard time of input frame x. The points repeat every lap when cyclic;
   * past the ends of a loop played once time runs on unchanged. */
  const auto heard_at = [&](double x) -> double {
    double lap = 0.0;
    if (cyclic) {
      lap = std::floor((x - at[0]) / frames) * frames;
      x -= lap;
    } else if (x <= at[0]) {
      return heard[0] + (x - at[0]);
    }
    const int32_t i =
        (int32_t)(std::upper_bound(at, at + points, x) - at) - 1;
    const double x0 = at[i], y0 = heard[i];
    double x1, y1;
    if (i + 1 < points) {
      x1 = at[i + 1];
      y1 = heard[i + 1];
    } else if (cyclic) {
      x1 = at[0] + frames;
      y1 = heard[0] + frames;
    } else {
      x1 = x0 + 1.0;
      y1 = y0 + 1.0;
    }
    return lap + (x1 > x0 ? y0 + (y1 - y0) * (x - x0) / (x1 - x0) : y1);
  };

  const size_t C = (size_t)channels;
  std::vector<float> in_buf(C * (size_t)std::max(W, kRenderChunk));
  std::vector<float> out_buf;
  std::vector<float*> in_ptr(C), out_ptr(C);
  const auto feed = [&](int64_t k, int32_t n) {
    for (int32_t c = 0; c < channels; ++c) {
      float* dst = in_buf.data() + (size_t)c * (in_buf.size() / C);
      for (int32_t i = 0; i < n; ++i) {
        int64_t m = k + i;
        if (cyclic) {
          m %= frames;
          if (m < 0) m += frames;
        }
        dst[i] = m >= 0 && m < frames ? in[c][m] : 0.0f;
      }
      in_ptr[(size_t)c] = dst;
    }
  };
  const size_t span = (size_t)frames + (size_t)fold;
  std::vector<float> lap(span * C);

  const double base = heard_at(-(double)in_lat);
  const int64_t need = (int64_t)span; /* heard frames [0, need) are kept */
  feed(-W, W);
  const double first = heard_at((double)kRenderChunk - in_lat) - base;
  s->st.seek(in_ptr.data(), (int)W, kRenderChunk / std::max(first, 1.0));
  int64_t made = 0;
  /* Heard time of the next output frame. */
  const int64_t start = std::llround(base) - out_lat;
  for (int64_t q = 0; start + made < need; q += kRenderChunk) {
    const int64_t target =
        std::llround(heard_at((double)(q + kRenderChunk) - in_lat) - base);
    const int32_t n = (int32_t)std::max<int64_t>(target - made, 0);
    if (out_buf.size() < C * (size_t)n) out_buf.resize(C * (size_t)n);
    for (int32_t c = 0; c < channels; ++c) {
      out_ptr[(size_t)c] = out_buf.data() + (size_t)c * (size_t)n;
    }
    feed(q, kRenderChunk);
    s->st.process(in_ptr.data(), (int)kRenderChunk, out_ptr.data(), (int)n);
    for (int32_t i = 0; i < n; ++i) {
      const int64_t to = start + made + i;
      if (to < 0 || to >= need) continue;
      for (int32_t c = 0; c < channels; ++c) {
        lap[(size_t)c * span + (size_t)to] = out_ptr[(size_t)c][i];
      }
    }
    made += n;
  }
  for (int32_t c = 0; c < channels; ++c) {
    const float* src = lap.data() + (size_t)c * span;
    std::copy(src, src + frames, out[c]);
    in_ptr[(size_t)c] = lap.data() + (size_t)c * span + frames;
  }
  if (fold > 0) {
    crossfade(in_ptr.data(), out, channels, fold, sample_rate, out);
  }
}

}  // namespace

extern "C" {

le_stretch* le_stretch_create(int32_t channels, int32_t sample_rate,
                              int32_t cheaper, uint32_t seed) noexcept {
  if (channels <= 0 || channels > LE_STRETCH_MAX_CHANNELS) return nullptr;
  if (sample_rate <= 0 || sample_rate > LE_STRETCH_MAX_SAMPLE_RATE) {
    return nullptr;
  }
  try {
    return create_or_throw(channels, sample_rate, cheaper, seed);
  } catch (...) {
    return nullptr;
  }
}

void le_stretch_destroy(le_stretch* s) noexcept { delete s; }

void le_stretch_reset(le_stretch* s) noexcept {
  if (s == nullptr) return;
  try {
    s->st.reset();
  } catch (...) {
  }
}

int32_t le_stretch_channels(const le_stretch* s) noexcept {
  return s != nullptr ? s->channels : 0;
}
int32_t le_stretch_block_samples(const le_stretch* s) noexcept {
  return s != nullptr ? s->st.blockSamples() : 0;
}
int32_t le_stretch_interval_samples(const le_stretch* s) noexcept {
  return s != nullptr ? s->st.intervalSamples() : 0;
}
int32_t le_stretch_input_latency(const le_stretch* s) noexcept {
  return s != nullptr ? s->st.inputLatency() : 0;
}
int32_t le_stretch_output_latency(const le_stretch* s) noexcept {
  return s != nullptr ? s->st.outputLatency() : 0;
}

void le_stretch_set_semitones(le_stretch* s, float semitones,
                              float tonality_limit) noexcept {
  if (s == nullptr) return;
  try {
    s->st.setTransposeSemitones(semitones, tonality_limit);
  } catch (...) {
  }
}

void le_stretch_process(le_stretch* s, const float* const* in, int32_t n_in,
                        float* const* out, int32_t n_out) noexcept {
  if (s == nullptr || in == nullptr || out == nullptr) return;
  if (n_in < 0 || n_out < 0) return;
  try {
    s->st.process(in, (int)n_in, out, (int)n_out);
  } catch (...) {
  }
}

void le_stretch_seek(le_stretch* s, const float* const* in, int32_t n_in,
                     double rate) noexcept {
  if (s == nullptr || in == nullptr || n_in <= 0) return;
  try {
    s->st.seek(in, (int)n_in, rate);
  } catch (...) {
  }
}

void le_stretch_flush(le_stretch* s, float* const* out,
                      int32_t n_out) noexcept {
  if (s == nullptr || out == nullptr || n_out <= 0) return;
  try {
    s->st.flush(out, (int)n_out);
  } catch (...) {
  }
}

int32_t le_stretch_render_offline(const float* const* in, int32_t in_frames,
                                  int32_t channels, int32_t sample_rate,
                                  double ratio, float semitones,
                                  float tonality_limit, int32_t cheaper,
                                  uint32_t seed, int32_t cyclic,
                                  float* const* out,
                                  int32_t out_frames) noexcept {
  if (in == nullptr || out == nullptr) return LE_STRETCH_ERR_INVALID;
  if (in_frames <= 0 || out_frames <= 0) return LE_STRETCH_ERR_INVALID;
  if (channels <= 0 || channels > LE_STRETCH_MAX_CHANNELS) {
    return LE_STRETCH_ERR_INVALID;
  }
  if (sample_rate <= 0 || sample_rate > LE_STRETCH_MAX_SAMPLE_RATE) {
    return LE_STRETCH_ERR_INVALID;
  }
  if (!(ratio >= 1.0 / LE_STRETCH_MAX_RATIO && ratio <= LE_STRETCH_MAX_RATIO) ||
      !std::isfinite(semitones)) {
    return LE_STRETCH_ERR_INVALID;
  }
  for (int32_t c = 0; c < channels; ++c) {
    if (in[c] == nullptr || out[c] == nullptr) return LE_STRETCH_ERR_INVALID;
  }
  /* The render reads in[] while it writes out[] (the cyclic run-out reads
   * the lap's head after out[] has been written), so an output that shares
   * memory with any input would read its own result; two outputs that share
   * memory would write over each other. */
  for (int32_t c = 0; c < channels; ++c) {
    for (int32_t d = 0; d < channels; ++d) {
      if (spans_overlap(out[c], out_frames, in[d], in_frames) ||
          (d > c && spans_overlap(out[c], out_frames, out[d], out_frames))) {
        return LE_STRETCH_ERR_INVALID;
      }
    }
  }
  try {
    return render_offline(in, in_frames, channels, sample_rate, ratio,
                          semitones, tonality_limit, cheaper, seed, cyclic,
                          out, out_frames);
  } catch (...) {
    return LE_STRETCH_ERR_ALLOC;
  }
}

int32_t le_stretch_render_loop_planar(const float* const* in,
                                      int32_t channels, int32_t frames,
                                      int32_t out_frames, int32_t sample_rate,
                                      float semitones, float tonality_limit,
                                      int32_t cheaper, uint32_t seed,
                                      int32_t fold,
                                      float* const* out) noexcept {
  if (in == nullptr || out == nullptr || channels < 1 ||
      channels > LE_STRETCH_MAX_CHANNELS || frames <= 1 || out_frames <= 1 ||
      fold < 0) {
    return LE_STRETCH_ERR_INVALID;
  }
  for (int32_t ch = 0; ch < channels; ++ch) {
    if (in[ch] == nullptr || out[ch] == nullptr) return LE_STRETCH_ERR_INVALID;
  }
  const double ratio = (double)out_frames / (double)frames;
  if (!(ratio >= 1.0 / LE_STRETCH_MAX_RATIO && ratio <= LE_STRETCH_MAX_RATIO)) {
    return LE_STRETCH_ERR_INVALID;
  }
  if (sample_rate <= 0 || sample_rate > LE_STRETCH_MAX_SAMPLE_RATE) {
    return LE_STRETCH_ERR_INVALID;
  }
  try {
    /* What the run-out can carry past the lap: (W - in_lat) input frames,
     * ratio times as many output frames. */
    std::unique_ptr<le_stretch> probe(
        create_or_throw(channels, sample_rate, cheaper, seed));
    const int32_t room = (int32_t)std::floor(
        (double)(probe->st.blockSamples() + probe->st.intervalSamples() -
                 probe->st.inputLatency()) *
        ratio);
    probe.reset();
    fold = std::min(fold, std::min(room, out_frames / 2));
    const size_t span = (size_t)out_frames + (size_t)fold;
    std::vector<float> tmp(span * (size_t)channels);
    float* outs[LE_STRETCH_MAX_CHANNELS];
    for (int32_t ch = 0; ch < channels; ++ch) {
      outs[ch] = tmp.data() + (size_t)ch * span;
    }
    const int32_t rc = le_stretch_render_offline(
        in, frames, channels, sample_rate, ratio, semitones, tonality_limit,
        cheaper, seed, 1, outs, out_frames + fold);
    if (rc != LE_STRETCH_OK) return rc;
    for (int32_t ch = 0; ch < channels; ++ch) {
      std::copy(outs[ch], outs[ch] + out_frames, out[ch]);
    }
    frames = out_frames; /* the lap's output length, below */
    const float* tails[LE_STRETCH_MAX_CHANNELS];
    for (int32_t ch = 0; ch < channels; ++ch) tails[ch] = outs[ch] + frames;
    crossfade(tails, outs, channels, fold, sample_rate, out);
    return LE_STRETCH_OK;
  } catch (...) {
    return LE_STRETCH_ERR_ALLOC;
  }
}

int32_t le_stretch_render_map(const float* const* in, int32_t channels,
                              int32_t frames, int32_t sample_rate,
                              int32_t cyclic, const double* at,
                              const double* heard, int32_t points,
                              int32_t cheaper, uint32_t seed, int32_t fold,
                              float* const* out) noexcept {
  if (in == nullptr || out == nullptr || at == nullptr || heard == nullptr ||
      channels < 1 || channels > LE_STRETCH_MAX_CHANNELS || frames <= 1 ||
      points < 1 || fold < 0 || sample_rate <= 0 ||
      sample_rate > LE_STRETCH_MAX_SAMPLE_RATE) {
    return LE_STRETCH_ERR_INVALID;
  }
  for (int32_t c = 0; c < channels; ++c) {
    if (in[c] == nullptr || out[c] == nullptr) return LE_STRETCH_ERR_INVALID;
  }
  for (int32_t i = 0; i < points; ++i) {
    if (!std::isfinite(at[i]) || !std::isfinite(heard[i])) {
      return LE_STRETCH_ERR_INVALID;
    }
    if (i > 0 && (at[i] < at[i - 1] || heard[i] < heard[i - 1])) {
      return LE_STRETCH_ERR_INVALID;
    }
  }
  if (cyclic && (at[points - 1] > at[0] + frames ||
                 heard[points - 1] > heard[0] + frames)) {
    return LE_STRETCH_ERR_INVALID;
  }
  try {
    render_map(in, channels, frames, sample_rate, cyclic, at, heard, points,
               cheaper, seed, fold, out);
    return LE_STRETCH_OK;
  } catch (...) {
    return LE_STRETCH_ERR_ALLOC;
  }
}

int32_t le_stretch_crossfade(const float* const* from, const float* const* to,
                             int32_t channels, int32_t frames,
                             int32_t sample_rate,
                             float* const* out) noexcept {
  if (from == nullptr || to == nullptr || out == nullptr || channels < 1 ||
      frames < 0 || sample_rate <= 0) {
    return LE_STRETCH_ERR_INVALID;
  }
  try {
    crossfade(from, to, channels, frames, sample_rate, out);
    return LE_STRETCH_OK;
  } catch (...) {
    return LE_STRETCH_ERR_ALLOC;
  }
}

int32_t le_stretch_render_loop(const float* in, int32_t frames,
                               int32_t out_frames,
                               int32_t sample_rate, float semitones,
                               float tonality_limit, int32_t cheaper,
                               uint32_t seed, int32_t fold,
                               float* out) noexcept {
  const float* ins[1] = {in};
  float* outs[1] = {out};
  return le_stretch_render_loop_planar(ins, 1, frames, out_frames, sample_rate,
                                       semitones, tonality_limit, cheaper,
                                       seed, fold, outs);
}

} /* extern "C" */
