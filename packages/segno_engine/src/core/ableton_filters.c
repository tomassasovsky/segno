/*
 * ableton_filters.c — the analog filter circuits Operator's and Wavetable's
 * filters share (SEG-109). See ableton_filters.h.
 */
#include "ableton_filters.h"

#include <math.h>
#include <pthread.h>
#include <string.h>

#include "le_math.h"

/* ---- the filter's circuits ----
 *
 * OSR, MS2, SMP and PRD are circuit models solved per sample in double
 * precision: op-amp, OTA and buffer stages around trapezoidal capacitor
 * companions, each nonlinear part linearised about the last estimate and
 * the network solved twice a sample (the ladders' rest point eight times).
 * The op-amp, diode and buffer curves are cubic segments of the ratio
 * y/x over a range, straight lines beyond it; the OTAs' curve is
 * h(z) = z (1 - z^2/4 + z|z|/16), its ratio in single precision. Each
 * circuit keeps a fixed operation order and precision; its renders null
 * against Live's (see the behavior doc's "Filter and shaper"). */

/* 24 cubic segments: c0, c1, c2, c3 */
static const float kOpampRows[24][4] = {
    {0x1p+0f, 0x0p+0f, 0x1.2d0d02p-26f, -0x1.2d0d02p-26f},
    {0x1p+0f, -0x1.2d0d02p-26f, -0x1.2d0d04p-25f, 0x1.c39384p-25f},
    {0x1p+0f, 0x1.2d0d04p-24f, 0x1.076b62p-23f, -0x1.9df1e4p-23f},
    {0x1p+0f, -0x1.1a3c32p-22f, -0x1.e93524p-22f, 0x1.81b8acp-21f},
    {0x1p+0f, 0x1.076b62p-20f, 0x1.c847b8p-20f, -0x1.67d98ep-19f},
    {0x1p+0f, -0x1.eb8f3ep-19f, -0x1.a9b466p-18f, 0x1.4fbe02p-17f},
    {0x1p+0f, 0x1.caa1d2p-17f, 0x1.8d2feap-16f, -0x1.39406ap-15f},
    {0x1p+0f, -0x1.abe8dep-15f, -0x1.7294a4p-14f, 0x1.24448ap-13f},
    {0x1p+0f, 0x1.8f3ec2p-13f, 0x1.59c1a6p-12f, -0x1.10b084p-11f},
    {0x1p+0f, -0x1.748034p-11f, -0x1.42985cp-10f, 0x1.fcd63cp-10f},
    {0x1.fffffep-1f, 0x1.5b88f2p-9f, 0x1.2cfa96p-8f, -0x1.e3f20ep-8f},
    {0x1.ffed98p-1f, -0x1.520e42p-7f, -0x1.1fb6e4p-6f, -0x1.d9312cp-10f},
    {0x1.f0bb1p-1f, -0x1.a09712p-5f, -0x1.78701ep-6f, 0x1.519cb6p-7f},
    {0x1.d0349p-1f, -0x1.0de8d2p-4f, 0x1.03f5eap-7f, -0x1.04222ep-9f},
    {0x1.b1832cp-1f, -0x1.ca9d18p-5f, 0x1.03712p-9f, 0x1.e37ffep-12f},
    {0x1.96193cp-1f, -0x1.9ed9f4p-5f, 0x1.b8c11ep-9f, -0x1.2e4abp-12f},
    {0x1.7dbe94p-1f, -0x1.6ed792p-5f, 0x1.47651cp-9f, -0x1.5d52bap-14f},
    {0x1.680d94p-1f, -0x1.47f6eap-5f, 0x1.26a55cp-9f, -0x1.ea134ep-14f},
    {0x1.54a57cp-1f, -0x1.26015cp-5f, 0x1.f16718p-10f, -0x1.672a5cp-14f},
    {0x1.4332ep-1f, -0x1.0905aap-5f, 0x1.ae0f26p-10f, -0x1.38b4d4p-14f},
    {0x1.336fc8p-1f, -0x1.dff38cp-6f, 0x1.736d4p-10f, -0x1.014f76p-14f},
    {0x1.2521d6p-1f, -0x1.b489d2p-6f, 0x1.432e5ap-10f, -0x1.b1463p-15f},
    {0x1.18185ap-1f, -0x1.8eadfp-6f, 0x1.1a8fc4p-10f, -0x1.6c73b4p-15f},
    {0x1.0c2a8p-1f, -0x1.6d7ea6p-6f, 0x1.f0c9d8p-11f, -0x1.353da6p-15f},
};
/* 32 cubic segments: c0, c1, c2, c3 */
static const float kMs2DiodeRows[32][4] = {
    {0x1.18601p+0f, 0x1.e815eep-6f, 0x1.b64114p-10f, 0x1.bb75bap-14f},
    {0x1.2074e6p+0f, 0x1.120838p-5f, 0x1.04b394p-9f, 0x1.17de28p-13f},
    {0x1.29904p+0f, 0x1.35e646p-5f, 0x1.392d3cp-9f, 0x1.664d2ep-13f},
    {0x1.33e73cp+0f, 0x1.613ed4p-5f, 0x1.7c5bb4p-9f, 0x1.cffdd8p-13f},
    {0x1.3fbdep+0f, 0x1.963a44p-5f, 0x1.d35b4cp-9f, 0x1.303d7ep-12f},
    {0x1.4d6c64p+0f, 0x1.d7c72p-5f, 0x1.22b92ep-8f, 0x1.90d554p-12f},
    {0x1.5d6664p+0f, 0x1.14ed36p-4f, 0x1.6de12ep-8f, 0x1.0a2128p-11f},
    {0x1.70445cp+0f, 0x1.48e622p-4f, 0x1.d1ad9cp-8f, 0x1.4e3a88p-11f},
    {0x1.86ce32p+0f, 0x1.8af134p-4f, 0x1.2781c8p-7f, 0x1.94ca16p-11f},
    {0x1.a1fee4p+0f, 0x1.de4e64p-4f, 0x1.7367acp-7f, 0x1.281b3ep-12f},
    {0x1.c2dd1ap+0f, 0x1.1f505p-3f, 0x1.8f2a3ap-7f, -0x1.5cd808p-10f},
    {0x1.e98e42p+0f, 0x1.490888p-3f, 0x1.0c5938p-7f, -0x1.9ca3b8p-7f},
    {0x1.08c76p+1f, 0x1.1d34fcp-3f, -0x1.e4c8fap-6f, -0x1.440ac8p-8f},
    {0x1.162f18p+1f, 0x1.0b4374p-4f, -0x1.6be888p-5f, 0x1.8a2f6ap-7f},
    {0x1.1a63cp+1f, 0x1.99659ep-7f, -0x1.1113e2p-7f, 0x1.1c8a14p-9f},
    {0x1.1b3334p+1f, 0x1.3295ap-9f, -0x1.dd62ap-10f, 0x1.d50d28p-12f},
    {0x1.1b52d6p+1f, 0x1.45fbc8p-15f, -0x1.f6630ap-12f, -0x1.aabe92p-12f},
    {0x1.1b3714p+1f, -0x1.18884ap-9f, -0x1.bda7bp-10f, -0x1.ac11bep-10f},
    {0x1.1a83bap+1f, -0x1.5612a6p-7f, -0x1.b0773ap-8f, -0x1.57af6ep-7f},
    {0x1.16fdbcp+1f, -0x1.c3660cp-5f, -0x1.37d27ap-5f, 0x1.73e1cp-10f},
    {0x1.0b3f56p+1f, -0x1.040b76p-3f, -0x1.14f55p-5f, 0x1.a2fbcap-7f},
    {0x1.f09b8cp+0f, -0x1.3ff6e8p-3f, 0x1.2a3c3cp-8f, 0x1.2556b4p-9f},
    {0x1.ca5996p+0f, -0x1.1f9314p-3f, 0x1.711f24p-7f, -0x1.5d6ca2p-14f},
    {0x1.a943fcp+0f, -0x1.e3e46ep-4f, 0x1.68ee9ap-7f, -0x1.617b06p-11f},
    {0x1.8dab64p+0f, -0x1.91f1aap-4f, 0x1.26a788p-7f, -0x1.418e68p-11f},
    {0x1.76b166p+0f, -0x1.4fd12p-4f, 0x1.d4b9a8p-8f, -0x1.056ad6p-11f},
    {0x1.63686p+0f, -0x1.1b5a6cp-4f, 0x1.72b198p-8f, -0x1.904abap-12f},
    {0x1.530c66p+0f, -0x1.e36a3p-5f, 0x1.27a396p-8f, -0x1.32029cp-12f},
    {0x1.450598p+0f, -0x1.a0ad5ap-5f, 0x1.dc8632p-9f, -0x1.d5462ep-13f},
    {0x1.38dfc6p+0f, -0x1.6a9c66p-5f, 0x1.848908p-9f, -0x1.6ba0e6p-13f},
    {0x1.2e41cap+0f, -0x1.3e4e28p-5f, 0x1.405adep-9f, -0x1.1cc548p-13f},
    {0x1.24e6ap+0f, -0x1.19991cp-5f, 0x1.0af5ep-9f, -0x1.c414dp-14f},
};
/* 24 cubic segments: c0, c1, c2, c3 */
static const float kMs2BufferRows[24][4] = {
    {0x1.341d72p-1f, 0x1.dd46b8p-5f, 0x1.60144ep-8f, 0x1.c99884p-11f},
    {0x1.55246cp-1f, 0x1.255f78p-4f, 0x1.05d6cp-7f, 0x1.8f48aep-12f},
    {0x1.7e19ap-1f, 0x1.6b8302p-4f, 0x1.2b459p-7f, 0x1.027dccp-8f},
    {0x1.b23c12p-1f, 0x1.e6cbfep-4f, 0x1.578122p-6f, -0x1.0722fep-5f},
    {0x1.e95f6ap-1f, 0x1.07d81p-4f, -0x1.34d436p-4f, 0x1.d79688p-6f},
    {0x1.f27c9ap-1f, -0x1.f73e2cp-16f, 0x1.66e58ap-7f, -0x1.578eaap-8f},
    {0x1.f56524p-1f, 0x1.92f2e8p-8f, -0x1.38e0ecp-8f, 0x1.cfe8fep-10f},
    {0x1.f7013ep-1f, 0x1.f47f4p-10f, 0x1.186e98p-11f, -0x1.75cedap-12f},
    {0x1.f812dep-1f, 0x1.f492b4p-10f, -0x1.1847aep-11f, 0x1.34a68ap-13f},
    {0x1.f8da6p-1f, 0x1.50097cp-10f, -0x1.86562ep-14f, -0x1.bbf3c4p-17f},
    {0x1.f97476p-1f, 0x1.14d6fep-10f, -0x1.1668ccp-13f, 0x1.5fd2fep-16f},
    {0x1.f9f03cp-1f, 0x1.bf756p-11f, -0x1.24f358p-14f, -0x1.aadf84p-19f},
    {0x1.fa5686p-1f, 0x1.7137ecp-11f, -0x1.4cf84cp-14f, 0x1.202f5cp-15f},
    {0x1.faaceep-1f, 0x1.5402bap-11f, 0x1.8d3af4p-16f, -0x1.bbabbp-14f},
    {0x1.faf72cp-1f, 0x1.8cec0cp-12f, -0x1.33ed16p-12f, 0x1.ac782ap-12f},
    {0x1.fb37dap-1f, 0x1.0a9e98p-10f, 0x1.e8bdb4p-11f, -0x1.8cfa84p-10f},
    {0x1.fb70dcp-1f, -0x1.b3933ep-10f, -0x1.d94858p-9f, 0x1.72e6p-8f},
    {0x1.fba396p-1f, 0x1.09426cp-7f, 0x1.b606eap-7f, -0x1.59f4c6p-6f},
    {0x1.fbd114p-1f, -0x1.d33632p-6f, -0x1.996d6ep-5f, 0x1.8efedap-7f},
    {0x1.d9dc88p-1f, -0x1.789b68p-4f, -0x1.b8b92ap-7f, 0x1.3db68ep-7f},
    {0x1.a8dd1p-1f, -0x1.6fa53ep-4f, 0x1.00354p-6f, -0x1.dd816cp-9f},
    {0x1.810c9p-1f, -0x1.1c4ecp-4f, 0x1.3492dcp-8f, 0x1.16d37p-12f},
    {0x1.600ebap-1f, -0x1.e4efd4p-5f, 0x1.68da8p-8f, -0x1.2dcd8cp-11f},
    {0x1.4445fep-1f, -0x1.98ded8p-5f, 0x1.ef5ad8p-9f, -0x1.9980bap-13f},
};
/* 32 cubic segments: c0, c1, c2, c3 */
static const float kOsrDiodeRows[32][4] = {
    {0x1.981c8ep-1f, -0x1.68f16cp-7f, -0x1.47538ep-11f, -0x1.547894p-15f},
    {0x1.9221a2p-1f, -0x1.95d948p-7f, -0x1.872a2ap-11f, -0x1.b272d2p-15f},
    {0x1.8b61a8p-1f, -0x1.cbd5e6p-7f, -0x1.d89fb2p-11f, -0x1.1a8eb4p-14f},
    {0x1.83b354p-1f, -0x1.06c49ap-6f, -0x1.214a9ap-10f, -0x1.74e386p-14f},
    {0x1.7ae0e2p-1f, -0x1.2f4c98p-6f, -0x1.673544p-10f, -0x1.fae754p-14f},
    {0x1.70a30cp-1f, -0x1.6223f6p-6f, -0x1.c640a4p-10f, -0x1.5833aap-13f},
    {0x1.649948p-1f, -0x1.a2fd42p-6f, -0x1.23aa02p-9f, -0x1.f3ce3ap-13f},
    {0x1.563e78p-1f, -0x1.f79e96p-6f, -0x1.8160acp-9f, -0x1.652364p-12f},
    {0x1.44d37ep-1f, -0x1.345a36p-5f, -0x1.03a6f8p-8f, -0x1.14c544p-11f},
    {0x1.2f415cp-1f, -0x1.823d32p-5f, -0x1.6b70f2p-8f, -0x1.94cf26p-11f},
    {0x1.13e172p-1f, -0x1.f01326p-5f, -0x1.019f5p-7f, -0x1.6a4d94p-10f},
    {0x1.e04938p-2f, -0x1.496d0ap-4f, -0x1.897c68p-7f, -0x1.5e528ep-10f},
    {0x1.8043cp-2f, -0x1.bc3802p-4f, -0x1.066daep-6f, -0x1.2ad962p-9f},
    {0x1.fcf264p-3f, -0x1.2db99ep-3f, -0x1.767f32p-6f, 0x1.72b0bap-6f},
    {0x1.9d7deep-4f, -0x1.005724p-3f, 0x1.70c97ep-5f, -0x1.74f2d8p-10f},
    {0x1.3d8264p-6f, -0x1.42c05cp-5f, 0x1.4dd2b8p-5f, -0x1.cc3654p-7f},
    {0x1.b62fd4p-8f, -0x1.0ea246p-15f, -0x1.6ac0bep-10f, 0x1.d3e6acp-7f},
    {0x1.404beep-6f, 0x1.47fd4cp-5f, 0x1.5396fap-5f, 0x1.1cd8d2p-10f},
    {0x1.a25082p-4f, 0x1.0277e6p-3f, 0x1.6e4b4ep-5f, -0x1.7371c6p-6f},
    {0x1.00626p-2f, 0x1.2e52e2p-3f, -0x1.7dbeb6p-6f, 0x1.3e16dcp-9f},
    {0x1.822c14p-2f, 0x1.bb988cp-4f, -0x1.067624p-6f, 0x1.5dadf4p-10f},
    {0x1.e20882p-2f, 0x1.48c1a2p-4f, -0x1.89cb0cp-7f, 0x1.6c5cbcp-10f},
    {0x1.14ab78p-1f, 0x1.eec67p-5f, -0x1.012846p-7f, 0x1.942286p-11f},
    {0x1.2ff846p-1f, 0x1.8123ecp-5f, -0x1.6ac398p-8f, 0x1.14aa34p-11f},
    {0x1.457a28p-1f, 0x1.336bp-5f, -0x1.0303c6p-8f, 0x1.64719cp-12f},
    {0x1.56d75ep-1f, 0x1.f6097p-6f, -0x1.805cfp-9f, 0x1.f2c442p-13f},
    {0x1.65267ap-1f, 0x1.a1a2cep-6f, -0x1.22d824p-9f, 0x1.576878p-13f},
    {0x1.71262ep-1f, 0x1.60f938p-6f, -0x1.c4e91cp-10f, 0x1.f9949ep-14f},
    {0x1.7b5b5p-1f, 0x1.2e48d2p-6f, -0x1.661d3ep-10f, 0x1.73dfecp-14f},
    {0x1.842628p-1f, 0x1.05e0cap-6f, -0x1.206342p-10f, 0x1.19c0bcp-14f},
    {0x1.8bcdcap-1f, 0x1.ca4348p-7f, -0x1.d71e3ep-11f, 0x1.b12aecp-15f},
    {0x1.9287d4p-1f, 0x1.9473p-7f, -0x1.85e632p-11f, 0x1.5375bap-15f},
};
/* 24 cubic segments: c0, c1, c2, c3 */
static const float kOsrBufferRows[24][4] = {
    {0x1.30880ep-1f, 0x1.d7b9a8p-5f, 0x1.4b5a2p-8f, 0x1.24aab4p-10f},
    {0x1.512cb2p-1f, 0x1.230018p-4f, 0x1.136d14p-7f, -0x1.93b928p-12f},
    {0x1.79a7f2p-1f, 0x1.632032p-4f, 0x1.db277p-8f, 0x1.b6717ep-8f},
    {0x1.ad2f2ap-1f, 0x1.f0ba68p-4f, 0x1.bf9efap-6f, -0x1.20ada6p-5f},
    {0x1.e73894p-1f, 0x1.1f856cp-4f, -0x1.411cbap-4f, 0x1.e00532p-6f},
    {0x1.f205d4p-1f, 0x1.53f6cep-10f, 0x1.373956p-7f, -0x1.3397c6p-8f},
    {0x1.f52586p-1f, 0x1.971bbcp-8f, -0x1.2c54a6p-8f, 0x1.b5edf8p-10f},
    {0x1.f6d60ap-1f, 0x1.0dc9d6p-9f, 0x1.c1dd5p-12f, -0x1.4eaf56p-12f},
    {0x1.f7f23ap-1f, 0x1.00bf6ap-9f, -0x1.151858p-11f, 0x1.276778p-13f},
    {0x1.f8c02ap-1f, 0x1.5b2d46p-10f, -0x1.bc55f6p-14f, -0x1.4b7ccp-17f},
    {0x1.f95e92p-1f, 0x1.1bdd9cp-10f, -0x1.1c525ep-13f, 0x1.5a9498p-16f},
    {0x1.f9dd72p-1f, 0x1.ca0ff6p-11f, -0x1.34b54cp-14f, -0x1.ed962cp-20f},
    {0x1.fa4612p-1f, 0x1.79fe42p-11f, -0x1.4bd856p-14f, 0x1.05ffe4p-15f},
    {0x1.fa9e4ap-1f, 0x1.582828p-11f, 0x1.e93bf6p-17f, -0x1.880762p-14f},
    {0x1.fae9fep-1f, 0x1.a8de86p-12f, -0x1.16bbaap-12f, 0x1.7ce25p-12f},
    {0x1.fb2bdep-1f, 0x1.f90712p-11f, 0x1.aff5a4p-11f, -0x1.607d62p-10f},
    {0x1.fb65ep-1f, -0x1.74fefap-10f, -0x1.a4beaap-9f, 0x1.49680ep-8f},
    {0x1.fb9972p-1f, 0x1.da39c4p-8f, 0x1.84ec6cp-7f, -0x1.333d46p-6f},
    {0x1.fbc7acp-1f, -0x1.9e3cf2p-6f, -0x1.6ba0ccp-5f, 0x1.11293cp-7f},
    {0x1.dc605cp-1f, -0x1.6cc092p-4f, -0x1.3d83bep-6f, 0x1.9088f8p-7f},
    {0x1.ab1e5p-1f, -0x1.754f14p-4f, 0x1.1b49b6p-6f, -0x1.1b816cp-8f},
    {0x1.8317b8p-1f, -0x1.1cd27ep-4f, 0x1.1aa29ap-8f, 0x1.d2f9cap-12f},
    {0x1.61ed0ep-1f, -0x1.e80a7ap-5f, 0x1.72317p-8f, -0x1.48dc1ep-11f},
    {0x1.45fe92p-1f, -0x1.9ae87p-5f, 0x1.edbdc8p-9f, -0x1.79bcp-13f},
};

typedef struct {
  double lo, hi, slope_lo, slope_hi, offset, last, scale;
  const float (*rows)[4];
} op_curve;

static op_curve curve_make(const float (*rows)[4], int n, float lo, float hi, float slo, float shi, float off) {
  op_curve s;
  s.lo = lo; s.hi = hi; s.slope_lo = slo; s.slope_hi = shi; s.offset = off;
  s.last = (double)(n - 1);
  s.scale = (double)n / ((double)hi - (double)lo);
  s.rows = rows;
  return s;
}

/* the segment cubic at t = (x - lo) * scale, x within [lo, hi] */
static double curve_cubic(const op_curve* s, double t) {
  const int32_t i = (int32_t)(float)fmin(t, s->last);
  const float f = (float)(t - (double)(float)i);
  const float* c = s->rows[i];
  return (double)((c[0] + f * c[1]) + (f * f) * (c[2] + f * c[3]));
}

/* the curve's ratio p at x and the line's offset there, so that
 * shape(x) = offset_term + x_clamped * p */
static double curve_at(const op_curve* s, double x, double* p) {
  const double xc = fmin(fmax(x, s->lo), s->hi);
  *p = curve_cubic(s, (xc - s->lo) * s->scale);
  return ((s->offset + fmin(x - s->lo, 0.0) * s->slope_lo) + fmax(x - s->hi, 0.0) * s->slope_hi) + xc * *p;
}

/* the odd shaper on |x| (the input op-amp) */
static double curve_odd(const op_curve* s, double x) {
  const double a = fabs(x);
  const double sg = copysign(1.0, x);
  const double ac = fmin(a, s->hi);
  const double t = ac * s->scale;
  const int32_t i = (int32_t)(float)fmin(fmax(t, 0.0), s->last);
  const float f = (float)(t - (double)(float)i);
  const float* c = s->rows[i];
  const float p = (c[0] + f * c[1]) + (f * f) * (c[2] + f * c[3]);
  return (fmax(a - s->hi, 0.0) * sg * s->slope_hi + s->offset) + (ac * sg) * (double)p;
}

static op_curve g_opamp, g_ms2_diode, g_ms2_buffer, g_osr_diode, g_osr_buffer;
static void tables_build(void) {
  g_opamp = curve_make(kOpampRows, 24, 0.0f, 10.0f, 0.00979988649f, 0.00979988649f, 0.0f);
  g_ms2_diode = curve_make(kMs2DiodeRows, 32, -3.0f, 3.0f, 0.618569732f, 0.621704221f, 0.0f);
  g_ms2_buffer = curve_make(kMs2BufferRows, 24, -6.8f, 9.0f, -1.01926485e-08f, 1.58782332e-05f, -0.894385993f);
  g_osr_diode = curve_make(kOsrDiodeRows, 32, -2.0f, 2.0f, 0.992188334f, 0.992221415f, 0.0f);
  g_osr_buffer = curve_make(kOsrBufferRows, 24, -6.8f, 9.0f, 0.0f, 1.58945913e-05f, -0.950995088f);
}

/* the OTA's linearised transconductance at z: h(z) = z L(z) */
static float ota_secant(float z) {
  return ((z * z) * -0.25f + 1.0f) + z * ((z * fabsf(z)) * 0.0625f);
}

/* ---- MS2: Sallen-Key, two OTAs, buffers, diode feedback ---- */

static void ms2_setup(le_circ_ms2* s, double fs, double inject_c, double inject_1, double inject_2) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c1 = 2.2e-9, c2 = 2.2e-9, c_out = 1e-5, c_min = 1e-15;
  const double r_in = 10000.0, r_out = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.69154; s->fb_scale = 0.91351; s->pi = 3.14159; s->vs = 5.1;
  s->inject_c = inject_c; s->inject_1 = inject_1; s->inject_2 = inject_2;
  const double two = 1.0 / half;
  s->g_cin = two * fmax(c_in, c_min) * fs;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  s->g_cout = two * fmax(c_out, c_min) * fs;
  const double g_rin = 1.0 / fmax(r_in, r_min), g_rout = 1.0 / fmax(r_out, r_min);
  s->kappa = (q_e * 0.0107632) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.02038 / s->kappa;
  s->b_out = 1.0 / (s->g_cout + g_rout);
  s->a_out = s->g_cout * -s->b_out;
  s->b_in = 1.0 / (s->g_cin + g_rin);
  s->a_in = s->g_cin * -s->b_in;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_ms2_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_ms2_buffer, s->vs * 4.0, &p);
}

static double tan_b(double a) {
  return (a * (a * a * -0.075021 + 1.00111)) / (a * a * -0.405097 + 1.0);
}

static void ms2_coefs(le_circ_ms2* s, double fc, double q) {
  const double arg = fmin(fmax(fmax(fc, 1.0) * s->pi * s->inv_fs, -1.54), 1.54);
  s->g = s->g_ota * (s->g_c1 * tan_b(arg));
  s->kfb = q * s->fb_scale;
  s->kg = s->kappa * s->g;
}

static double clampd(double x, double lo, double hi) { return fmin(fmax(x, lo), hi); }
static float clampf2(float x) { return fminf(fmaxf(x, -2.0f), 2.0f); }

static double ms2_tick(le_circ_ms2* s, double x) {
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double uc = s->inject_c * w, u1 = s->inject_1 * w, u2 = s->inject_2 * w;
  const double vin = s->s_in * -s->b_in - uc * s->a_in;
  const double cout = s->s_out * -s->b_out;
  const double v4 = s->vs * 4.0;
  double ve = s->vin, b1 = s->b1, nb1 = s->nb1, b2 = s->b2, nb2 = s->nb2, wo = s->wo, x_d = 0, v1 = 0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    const double d1 = ve - nb1, d2 = nb1 - nb2;
    const double ad = s->kfb * wo + 0.009;
    const float z1 = clampf2((float)(d1 * s->kappa + 0.015));
    const float z2 = clampf2((float)(s->kappa * d2 + 0.01));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2, pd;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    const double kt = s->kfb * pd;
    const double beta = s->a_out * kt;
    const double bp2 = beta * p2;
    const double inv2 = 1.0 / (kl2 * p2 + s->g_c2);
    const double mu2 = s->g_c2 * -inv2;
    const double rho2 = kl2 * -p1 * inv2;
    const double t2 = bp2 * -rho2;
    const double inv1 = 1.0 / (kl1 * p1 + s->g_c1);
    const double a1 = inv1 * (((s->g * (double)(z1 * l1) - d1 * kl1) + s->s_1) - c1 * kl1);
    const double nr1 = inv1 * -kl1;
    const double mu1 = s->g_c1 * -inv1;
    const double a2 = inv2 * (s->s_2 + ((c1 - c2) * kl2 + (s->g * (double)(z2 * l2) - d2 * kl2)));
    const double t1 = t2 * -mu1;
    const double num = ((((((cout * kt + (vd - wo * kt)) - c2 * beta) + vin * (nr1 * t2)) -
                          u2 * (-t1 - bp2 * mu2)) - u1 * t1) - a1 * t2) - a2 * bp2;
    x_d = clampd(1.0 / (t1 + 1.0) * num, -s->vs, s->vs);
    v1 = (u1 - u2) + x_d;
    b1 = clampd((a1 - nr1 * vin) - mu1 * v1, -v4, v4);
    b2 = clampd((a2 - u2 * mu2) - rho2 * b1, -v4, v4);
    nb1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    nb2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
    wo = cout - s->a_out * nb2;
    ve = vin;
  }
  s->vin = vin; s->b1 = b1; s->nb1 = nb1; s->b2 = b2; s->nb2 = nb2; s->wo = wo; s->xd = x_d; s->v1 = v1;
  s->s_in = s->s_in + ((uc - vin) * s->g_cin - s->s_in) * 2.0;
  s->s_1 = s->s_1 + ((b1 - v1) * s->g_c1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + ((b2 - u2) * s->g_c2 - s->s_2) * 2.0;
  s->s_out = s->s_out + ((nb2 - wo) * s->g_cout - s->s_out) * 2.0;
  return wo * s->inv_gi;
}

/* the circuit at rest for input x: eight passes from zero */
static void ms2_rest(le_circ_ms2* s, double x) {
  s->s_in = s->s_1 = s->s_2 = s->s_out = 0.0;
  s->vin = s->b1 = s->nb1 = s->b2 = s->nb2 = s->wo = 0.0;
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double uc = s->inject_c * w, u1 = s->inject_1 * w, u2 = s->inject_2 * w;
  const double v4 = s->vs * 4.0;
  double pd;
  const double xc = fmin(fmax(0.009, g_ms2_diode.lo), g_ms2_diode.hi);
  pd = curve_cubic(&g_ms2_diode, (xc - g_ms2_diode.lo) * g_ms2_diode.scale);
  const double vd = ((g_ms2_diode.offset + fmin(0.009 - g_ms2_diode.lo, 0.0) * g_ms2_diode.slope_lo) +
                     fmax(0.009 - g_ms2_diode.hi, 0.0) * g_ms2_diode.slope_hi) + xc * pd;
  double b1 = 0, nb1 = 0, b2 = 0, nb2 = 0, v1 = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const double d2 = nb1 - nb2;
    const float z1 = clampf2((float)(0.015 - s->kappa * nb1));
    const float z2 = clampf2((float)(s->kappa * d2 + 0.01));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    b1 = clampd((((s->g * (double)(z1 * l1) + nb1 * kl1) / kl1) - c1) / p1, -v4, v4);
    const double nb1n = c1 + b1 * p1;
    const double xd = clampd(vd, -s->vs, s->vs);
    b2 = clampd(((((s->g * (double)(z2 * l2) - d2 * kl2) / kl2) + nb1n) - c2) / p2, -v4, v4);
    const double nb2n = c2 + b2 * p2;
    v1 = (u1 - u2) + xd;
    nb1 = clampd(nb1n, s->buf_lo, s->buf_hi);
    nb2 = clampd(nb2n, s->buf_lo, s->buf_hi);
  }
  s->b1 = b1; s->nb1 = nb1; s->b2 = b2; s->nb2 = nb2;
  s->s_in = uc * s->g_cin;
  s->s_1 = (b1 - v1) * s->g_c1;
  s->s_2 = (b2 - u2) * s->g_c2;
  s->s_out = s->g_cout * nb2;
}


/* ---- MS2's high-pass: the same parts in the high-pass arrangement ---- */

static void ms2hp_setup(le_circ_ms2hp* s, double fs) {
  memset(s, 0, sizeof *s);
  const double c1 = 2.2e-9, c2 = 2.2e-9, c_out = 1e-5, c_min = 1e-15, r_out = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.37138; s->fb_scale = 0.91351; s->pi = 3.14159; s->vs = 5.1;
  const double two = 1.0 / half;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  s->g_cout = two * fmax(c_out, c_min) * fs;
  const double g_rout = 1.0 / fmax(r_out, r_min);
  s->kappa = (q_e * 0.0107632) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.00923 / s->kappa;
  s->b_out = 1.0 / (s->g_cout + g_rout);
  s->a_out = s->g_cout * -s->b_out;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_ms2_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_ms2_buffer, s->vs * 4.0, &p);
}

static void ms2hp_coefs(le_circ_ms2hp* s, double fc, double q) {
  const double arg = fmin(fmax(fmax(fc, 1.0) * s->pi * s->inv_fs, -1.54), 1.54);
  s->g = s->g_ota * (s->g_c1 * tan_b(arg));
  s->kfb = q * s->fb_scale;
  s->kg = s->kappa * s->g;
}

static double ms2hp_tick(le_circ_ms2hp* s, double x) {
  const double u = curve_odd(&g_opamp, s->gi * x);
  const double cout = s->s_out * -s->b_out;
  const double v4 = s->vs * 4.0;
  double b1 = s->b1, nb1 = s->nb1, b2 = s->b2, nb2 = s->nb2, wo = s->wo, xd = s->xd;
  for (int32_t pass = 0; pass < 2; ++pass) {
    const double d1 = xd - nb1;
    const double ad = s->kfb * wo + 0.009;
    const float z1 = clampf2((float)(d1 * s->kappa + 0.015));
    const float z2 = clampf2((float)(0.01 - s->kappa * nb2));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2, pd;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    const double kt = s->kfb * pd;
    const double beta = s->a_out * kt;
    const double bp2 = beta * p2;
    const double inv2 = 1.0 / (kl2 * p2 + s->g_c2);
    const double rho = s->g_c2 * (inv2 * -p1);
    const double t = bp2 * -rho;
    const double inv1 = 1.0 / (kl1 * p1 + s->g_c1);
    const double a2 = inv2 * ((s->s_2 + (c1 * s->g_c2 + (s->g * (double)(z2 * l2) + nb2 * kl2))) - c2 * kl2);
    const double a1 = inv1 * (((s->g * (double)(z1 * l1) - d1 * kl1) + s->s_1) - c1 * kl1);
    const double nr1 = inv1 * -kl1;
    const double q1 = u * (s->g_c1 * -inv1);
    const double num = (((cout * kt + (vd - wo * kt)) + t * (q1 - a1)) - c2 * beta) - bp2 * a2;
    xd = clampd(num / (1.0 - nr1 * t), -s->vs, s->vs);
    b1 = clampd((a1 - q1) - nr1 * xd, -v4, v4);
    b2 = clampd(a2 - rho * b1, -v4, v4);
    nb1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    nb2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
    wo = cout - s->a_out * nb2;
  }
  s->b1 = b1; s->nb1 = nb1; s->b2 = b2; s->nb2 = nb2; s->wo = wo; s->xd = xd;
  s->s_1 = s->s_1 + ((b1 - u) * s->g_c1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + ((b2 - nb1) * s->g_c2 - s->s_2) * 2.0;
  s->s_out = s->s_out + ((nb2 - wo) * s->g_cout - s->s_out) * 2.0;
  return wo * s->inv_gi;
}

static void ms2hp_rest(le_circ_ms2hp* s, double x) {
  s->s_1 = s->s_2 = s->s_out = 0.0;
  s->b1 = s->nb1 = s->b2 = s->nb2 = s->wo = s->xd = 0.0;
  const double u = curve_odd(&g_opamp, s->gi * x);
  const double v4 = s->vs * 4.0;
  const double xc = fmin(fmax(0.009, g_ms2_diode.lo), g_ms2_diode.hi);
  const double pd = curve_cubic(&g_ms2_diode, (xc - g_ms2_diode.lo) * g_ms2_diode.scale);
  const double vd = ((g_ms2_diode.offset + fmin(0.009 - g_ms2_diode.lo, 0.0) * g_ms2_diode.slope_lo) +
                     fmax(0.009 - g_ms2_diode.hi, 0.0) * g_ms2_diode.slope_hi) + xc * pd;
  double xd = 0, b1 = 0, nb1 = 0, b2 = 0, nb2 = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const double d1 = xd - nb1;
    const float z1 = clampf2((float)(d1 * s->kappa + 0.015));
    const float z2 = clampf2((float)(0.01 - s->kappa * nb2));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    xd = clampd(vd, -s->vs, s->vs);
    b1 = clampd(((((s->g * (double)(z1 * l1) - d1 * kl1) / kl1) + xd) - c1) / p1, -v4, v4);
    const double nb1n = c1 + b1 * p1;
    b2 = clampd((((s->g * (double)(z2 * l2) + nb2 * kl2) / kl2) - c2) / p2, -v4, v4);
    const double nb2n = c2 + b2 * p2;
    nb1 = clampd(nb1n, s->buf_lo, s->buf_hi);
    nb2 = clampd(nb2n, s->buf_lo, s->buf_hi);
  }
  s->xd = xd; s->b1 = b1; s->nb1 = nb1; s->b2 = b2; s->nb2 = nb2;
  s->s_1 = (b1 - u) * s->g_c1;
  s->s_2 = (b2 - nb1) * s->g_c2;
  s->s_out = s->g_cout * nb2;
}


/* ---- OSR: a state-variable pair of OTAs with buffers and a diode damping
 * loop, the input and output AC-coupled ---- */

static void osr_setup(le_circ_osr* s, double fs) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c1 = 1e-9, c2 = 1e-9, c_min = 1e-15, r_in = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.59076; s->damp = 0.01; s->peak_scale = 1.5; s->pi = 3.14159; s->vs = 5.2;
  const double two = 1.0 / half;
  s->g_cin = two * fmax(c_in, c_min) * fs;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  const double g_rin = 1.0 / fmax(r_in, r_min);
  s->kappa = (q_e * 0.0049505) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.00934 / s->kappa;
  s->ig_c1 = 1.0 / s->g_c1;
  s->ig_c2 = 1.0 / s->g_c2;
  s->b_in = 1.0 / (s->g_cin + g_rin);
  s->a_in = s->g_cin * -s->b_in;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_osr_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_osr_buffer, s->vs * 4.0, &p);
  s->dc_g = (fs + fs) * 1e-05;
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
  s->w_lp = 1.0;
}

static void osr_coefs(le_circ_osr* s, double fc, double fac, int second) {
  const double gf = s->g_ota * s->g_c1;
  (void)second;
  const double arg = fmin(fmax(s->pi * s->inv_fs * fmax(fc, 1.0), -1.54), 1.54);
  s->g = gf * tan_b(arg);
  s->k = (fac + fac) - s->damp;
  s->kg = s->kappa * s->g;
}

static double osr_tick(le_circ_osr* s, double x) {
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double vin = w * -s->a_in - s->b_in * s->s_in;
  double v = s->v, b1 = s->b1, nb1 = s->nb1, b2 = s->b2, nb2 = 0.0;
  double p2 = 0, c2 = 0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    double p1, pd;
    const double c1 = curve_at(&g_osr_buffer, b1, &p1) - b1 * p1;
    const float z1 = clampf2((float)(s->kappa * v));
    const float l1 = ota_secant(z1);
    const double kl1 = s->kg * (double)l1;
    const double a1 = ((s->g * (double)(z1 * l1) - v * kl1) + s->s_1) * s->ig_c1;
    const double m1 = s->ig_c1 * -kl1;
    const double cd = curve_at(&g_osr_diode, nb1, &pd) - nb1 * pd;
    const double kd = s->k + pd;
    const double n1 = vin - c1 * kd;
    const double n2 = kd * p1;
    const float z2 = clampf2((float)(s->kappa * nb1));
    const float l2 = ota_secant(z2);
    const double kl2 = s->kg * (double)l2;
    const double m2 = kl2 * -p1 * s->ig_c2;
    c2 = curve_at(&g_osr_buffer, b2, &p2) - b2 * p2;
    const double n3 = n2 - m2 * p2;
    const double a2 = s->ig_c2 * (s->s_2 + (c1 * kl2 + (s->g * (double)(z2 * l2) - nb1 * kl2)));
    const double num = (((n1 - a1 * n3) - c2) - a2 * p2) - cd;
    v = clampd(num / (1.0 - m1 * n3), -s->vs, s->vs);
    b1 = clampd(a1 - m1 * v, -s->vs, s->vs);
    nb1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    b2 = clampd(a2 - m2 * b1, -s->vs, s->vs);
  }
  nb2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
  s->v = v; s->b1 = b1; s->nb1 = nb1; s->b2 = b2;
  s->s_in = s->s_in + ((w - vin) * s->g_cin - s->s_in) * 2.0;
  s->s_1 = s->s_1 + (s->g_c1 * b1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + (s->g_c2 * b2 - s->s_2) * 2.0;
  const double y = s->inv_gi * ((s->w_bp * nb1 + v * s->w_hp) + nb2 * s->w_lp);
  const double out = y * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (y - out) - s->s_dc;
  return out;
}

static void osr_rest(le_circ_osr* s, double x) {
  s->s_in = s->s_1 = s->s_2 = 0.0;
  s->v = s->b1 = s->nb1 = s->b2 = 0.0;
  s->s_dc = s->dc_g * 0.0;
  const double w = curve_odd(&g_opamp, s->gi * x);
  double v = 0, b1 = 0, nb1 = 0, b2 = 0, nb2 = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const float z1 = clampf2((float)(s->kappa * v));
    const float z2 = clampf2((float)(s->kappa * nb1));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2, pd;
    const double c1 = curve_at(&g_osr_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_osr_buffer, b2, &p2) - b2 * p2;
    const double cd = curve_at(&g_osr_diode, nb1, &pd) - nb1 * pd;
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    const double vn = clampd(-(s->g * (double)(z1 * l1) - v * kl1) / kl1, -s->vs, s->vs);
    b1 = clampd((-c1 - (s->g * (double)(z2 * l2) - nb1 * kl2) / kl2) / p1, -s->vs, s->vs);
    const double nb1n = c1 + b1 * p1;
    v = vn;
    b2 = clampd(((((s->k + pd) * (-c1 - b1 * p1) - c2) - cd) - v) / p2, -s->vs, s->vs);
    nb1 = clampd(nb1n, s->buf_lo, s->buf_hi);
    nb2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
  }
  s->v = v; s->b1 = b1; s->nb1 = nb1; s->b2 = b2;
  s->s_in = w * s->g_cin;
  s->s_1 = s->g_c1 * b1;
  s->s_2 = s->g_c2 * b2;
  s->s_dc = s->dc_g * s->inv_gi * ((s->w_bp * nb1 + v * s->w_hp) + nb2 * s->w_lp);
}


/* ---- SMP: a Sallen-Key low-pass with two OTAs, buffers, diode feedback,
 * the input and output AC-coupled ---- */

static void smp_setup(le_circ_smp* s, double fs) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c1 = 1e-9, c2 = 1e-9, c_min = 1e-15, r_in = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.47474; s->fb_scale = 0.904249; s->pi = 3.14159; s->vs = 5.1; s->peak_scale = 0.333333;
  const double two = 1.0 / half;
  s->g_cin = two * fmax(c_in, c_min) * fs;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  const double g_rin = 1.0 / fmax(r_in, r_min);
  s->kappa = (q_e * 0.0107632) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.01126 / s->kappa;
  s->b_in = 1.0 / (s->g_cin + g_rin);
  s->a_in = s->g_cin * -s->b_in;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_ms2_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_ms2_buffer, s->vs * 4.0, &p);
  s->dc_g = (fs + fs) * 1e-05;
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
  s->w_lp = 1.0;
}

static void smp_coefs(le_circ_smp* s, double fc, double q) {
  const double gf = s->g_ota * s->g_c1;
  const double arg = fmin(fmax(s->pi * s->inv_fs * fmax(fc, 1.0), -1.54), 1.54);
  s->g = gf * tan_b(arg);
  s->kfb = q * s->fb_scale;
  s->kg = s->kappa * s->g;
}

static double smp_tick(le_circ_smp* s, double x) {
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double vin = w * -s->a_in - s->b_in * s->s_in;
  const double v4 = s->vs * 4.0;
  double n0 = s->n0, b1 = s->b1, n1 = s->n1, b2 = s->b2, n2 = s->n2, xd = 0.0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    const double d2 = n1 - n2;
    const float za = clampf2((float)(s->kappa * d2));
    const float la = ota_secant(za);
    const double kla = s->kg * (double)la;
    double p1, p2, pd;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double inv2 = 1.0 / (s->g_c2 + kla * p2);
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double a2 = inv2 * (s->s_2 + ((c1 - c2) * kla + (s->g * (double)(za * la) - d2 * kla)));
    const double m2 = kla * -p1 * inv2;
    const double d1 = n0 - n1;
    const float zb = clampf2((float)(d1 * s->kappa));
    const float lb = ota_secant(zb);
    const double klb = s->kg * (double)lb;
    const double inv1 = 1.0 / (klb * p1 + s->g_c1);
    const double a1 = inv1 * (((s->g * (double)(zb * lb) - d1 * klb) + s->s_1) - c1 * klb);
    const double m1 = inv1 * -klb;
    const double ad = d2 * s->kfb;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kt = s->kfb * pd;
    const double kp = kt * -p2;
    const double num0 = kp * a2 + ((c1 - c2) * kt + (vd - d2 * kt));
    const double t = m2 * kp - kt * p1;
    const double tm = t * -m1;
    xd = clampd(((num0 - vin * tm) - a1 * t) / (tm + 1.0), -s->vs, s->vs);
    n0 = clampd(vin + xd, -s->vs, s->vs);
    b1 = clampd(a1 - m1 * n0, -v4, v4);
    b2 = clampd(a2 - m2 * b1, -v4, v4);
    n1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    n2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
  }
  s->n0 = n0; s->b1 = b1; s->n1 = n1; s->b2 = b2; s->n2 = n2; s->xd = xd;
  s->s_in = s->s_in + ((w - vin) * s->g_cin - s->s_in) * 2.0;
  s->s_1 = s->s_1 + (s->g_c1 * b1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + (s->g_c2 * b2 - s->s_2) * 2.0;
  const double y = s->inv_gi * ((((n2 + (n0 - (n1 + n1))) * s->w_hp) + (n1 - n2) * s->w_bp) + n2 * s->w_lp);
  const double out = y * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (y - out) - s->s_dc;
  return out;
}

static void smp_rest(le_circ_smp* s, double x) {
  s->s_in = s->s_1 = s->s_2 = 0.0;
  s->n0 = s->b1 = s->n1 = s->b2 = s->n2 = s->xd = 0.0;
  s->s_dc = s->dc_g * 0.0;
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double v4 = s->vs * 4.0;
  double n0 = 0, b1 = 0, n1 = 0, b2 = 0, n2 = 0, xd = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const double d1 = 0.0 - n1, d2 = n1 - n2;
    const double ad = d2 * s->kfb;
    const float za = clampf2((float)(s->kappa * d1));
    const float zb = clampf2((float)(s->kappa * d2));
    const float la = ota_secant(za), lb = ota_secant(zb);
    double p1, p2, pd;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kla = s->kg * (double)la, klb = s->kg * (double)lb;
    const double kt = s->kfb * pd;
    const double inv2 = 1.0 / (klb * p2);
    const double rho = klb * -p1 * inv2;
    const double t = rho * kt * -p2 - kt * p1;
    const double dc = c1 - c2;
    const double inv1 = 1.0 / (kla * p1);
    const double al = inv1 * ((s->g * (double)(za * la) - d1 * kla) - c1 * kla);
    const double mu = inv1 * -kla;
    const double be = inv2 * (dc * klb + (s->g * (double)(zb * lb) - d2 * klb));
    const double xn = (((be * kt * -p2 + dc * kt) + (vd - d2 * kt)) - al * t) / (1.0 - mu * t);
    n0 = clampd(0.0, -s->vs, s->vs);
    b1 = clampd(al - mu * n0, -v4, v4);
    b2 = clampd(be - rho * b1, -v4, v4);
    n1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    n2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
    xd = clampd(xn, -s->vs, s->vs);
  }
  s->n0 = n0; s->b1 = b1; s->n1 = n1; s->b2 = b2; s->n2 = n2; s->xd = xd;
  s->s_in = w * s->g_cin;
  s->s_1 = s->g_c1 * b1;
  s->s_2 = s->g_c2 * b2;
  s->s_dc = s->dc_g * s->inv_gi * ((((n2 - (n1 + n1)) + xd) * s->w_hp + (n1 - n2) * s->w_bp) + n2 * s->w_lp);
}


/* ---- SMP's high-pass: the same parts in the high-pass arrangement ---- */

static void smphp_setup(le_circ_smphp* s, double fs) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c1 = 1e-9, c2 = 1e-9, c_min = 1e-15, r_in = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.41841; s->fb_scale = 0.914414; s->pi = 3.14159; s->vs = 5.1;
  const double two = 1.0 / half;
  s->g_cin = two * fmax(c_in, c_min) * fs;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  s->ig_c1 = 1.0 / s->g_c1;
  const double g_rin = 1.0 / fmax(r_in, r_min);
  s->kappa = (q_e * 0.0107632) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.01292 / s->kappa;
  s->b_in = 1.0 / (s->g_cin + g_rin);
  s->a_in = s->g_cin * -s->b_in;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_ms2_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_ms2_buffer, s->vs * 4.0, &p);
  s->dc_g = (fs + fs) * 1e-05;
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
}

static void smphp_coefs(le_circ_smphp* s, double fc, double q) {
  const double gf = s->g_ota * s->g_c1;
  const double arg = fmin(fmax(s->pi * s->inv_fs * fmax(fc, 1.0), -1.54), 1.54);
  s->g = gf * tan_b(arg);
  s->kfb = q * s->fb_scale;
  s->kg = s->kappa * s->g;
}

static double smphp_tick(le_circ_smphp* s, double x) {
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double vin = w * -s->a_in - s->b_in * s->s_in;
  const double v4 = s->vs * 4.0;
  double n0 = s->n0, b1 = s->b1, n1 = s->n1, b2 = s->b2, n2 = s->n2, xd = 0.0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    const float za = clampf2((float)(n2 * -s->kappa));
    const float la = ota_secant(za);
    const double kla = s->kg * (double)la;
    double p1, p2, pd;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double inv2 = 1.0 / (s->g_c2 + kla * p2);
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double a2 = inv2 * ((s->s_2 + (c1 * s->g_c2 + (s->g * (double)(za * la) + n2 * kla))) - c2 * kla);
    const double m2 = s->g_c2 * (inv2 * -p1);
    const float zb = clampf2((float)(s->kappa * n0));
    const float lb = ota_secant(zb);
    const double klb = s->kg * (double)lb;
    const double a1 = ((s->g * (double)(zb * lb) - n0 * klb) + s->s_1) * s->ig_c1;
    const double m1 = s->ig_c1 * -klb;
    const double r = 1.0 / (1.0 - m1 * p1);
    const double e = (-c1 - a1 * p1) * r;
    const double ad = n2 * s->kfb;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kt = s->kfb * pd;
    const double num0 = c2 * kt + (vd - n2 * kt);
    const double kp = kt * -p2;
    const double t1 = kp * -m2;
    const double t2 = t1 * -m1;
    const double t3 = r * t2;
    xd = clampd(((((num0 - vin * t3) - e * t2) - a1 * t1) - kp * a2) / (t3 + 1.0), -s->vs, s->vs);
    n0 = clampd(e + r * (vin + xd), -s->vs, s->vs);
    b1 = clampd(a1 - m1 * n0, -v4, v4);
    b2 = clampd(a2 - m2 * b1, -v4, v4);
    n2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
    n1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
  }
  s->n0 = n0; s->b1 = b1; s->n1 = n1; s->b2 = b2; s->n2 = n2; s->xd = xd;
  s->s_in = s->s_in + ((w - vin) * s->g_cin - s->s_in) * 2.0;
  s->s_1 = s->s_1 + (s->g_c1 * b1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + ((b2 - n1) * s->g_c2 - s->s_2) * 2.0;
  const double y = (n0 - n2) * s->inv_gi;
  const double out = y * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (y - out) - s->s_dc;
  return out;
}

static void smphp_rest(le_circ_smphp* s, double x) {
  s->s_in = s->s_1 = s->s_2 = 0.0;
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double v4 = s->vs * 4.0;
  double n0 = 0, b1 = 0, n1 = 0, b2 = 0, n2 = 0, xd = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const float za = clampf2((float)(s->kappa * n0));
    const float la = ota_secant(za);
    const double kla = s->kg * (double)la;
    const double n0n = clampd(-(s->g * (double)(za * la) - n0 * kla) / kla, -s->vs, s->vs);
    double p1, p2, pd;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const float zb = clampf2((float)(n2 * -s->kappa));
    const float lb = ota_secant(zb);
    const double klb = s->kg * (double)lb;
    const double b2r = (((s->g * (double)(zb * lb) + n2 * klb) / klb) - c2) / p2;
    const double b2n = clampd(b2r, -v4, v4);
    const double n2n = clampd(c2 + b2n * p2, s->buf_lo, s->buf_hi);
    const double vd = curve_at(&g_ms2_diode, n2 * s->kfb, &pd);
    const double kt = s->kfb * pd;
    xd = clampd((vd - n2 * kt) + kt * (c2 + b2r * p2), -s->vs, s->vs);
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    b1 = clampd(((xd - c1) - n0n) / p1, -v4, v4);
    n1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    n0 = n0n; b2 = b2n; n2 = n2n;
  }
  s->n0 = n0; s->b1 = b1; s->n1 = n1; s->b2 = b2; s->n2 = n2; s->xd = xd;
  s->s_in = w * s->g_cin;
  s->s_1 = s->g_c1 * b1;
  s->s_2 = (b2 - n1) * s->g_c2;
  s->s_dc = s->dc_g * ((n0 - n2) * s->inv_gi);
}


/* ---- PRD: a four-stage transistor ladder (differential pair, four OTA
 * stages, an output buffer), AC-coupled, the input biased at 2.5 V ---- */

static void prd_setup(le_circ_prd* s, double fs, int slope) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c_fb = 1e-5, c[4] = {2.7e-8, 2.6e-8, 2.8e-8, 2.7e-8}, c_min = 1e-15;
  const double r_in = 10000.0, r_b = 10000.0, r_c = 10000.0, r_d = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, i_s = 1e-14, half = 0.5;
  const double ota_ratio = 1.0005, sat_n = 1.0, vt_n = 1.0;
  s->in_scale = 0.16129; s->out_scale = 0.407463; s->vbias = 2.5; s->pi = 3.14159; s->fb_scale = 1.0;
  s->inv_fs = 1.0 / fs;
  const double two = 1.0 / half;
  s->g_cin = fs * (two * fmax(c_in, c_min));
  s->g_cfb = fs * (two * fmax(c_fb, c_min));
  for (int32_t i = 0; i < 4; ++i) s->g_c[i] = fs * (two * fmax(c[i], c_min));
  const double vt = (temp + 273.15) * k_b / q_e;
  const double ivt = 1.0 / (vt * vt_n);
  const double g_ra = 1.0 / fmax(r_in, r_min), g_rb = 1.0 / fmax(r_b, r_min);
  const double g_rc = 1.0 / fmax(r_c, r_min), g_rd = 1.0 / fmax(r_d, r_min);
  s->sat_hi = vt * (sat_n * (le_log(0.1 / i_s + 1.0) * 0.225));
  s->sat_lo = -s->sat_hi;
  s->kappa = ivt * 0.5;
  s->kappa_o = ivt * 0.25;
  s->g_ota = ota_ratio / s->kappa;
  s->gm_o = 2.0 / s->kappa_o;
  s->out_k = 1.0 / s->out_scale;
  s->out_gain = s->out_scale / s->in_scale;
  /* the feedback network */
  s->fb_c = 1.0 / (s->g_cfb + g_rd);
  s->fb_a = g_rd * -s->fb_c;
  s->fb_b = s->g_cfb * -s->fb_c;
  s->fb_d = 1.0 / (g_rc + s->g_cfb * (s->fb_b + 1.0));
  s->fb_e = s->g_cfb * (s->fb_a * s->fb_d);
  s->fb_f = g_rc * -s->fb_d;
  s->fb_bias = s->vbias * -s->fb_e;
  /* the input network */
  s->in_d = g_rb * s->vbias;
  s->in_c = 1.0 / (s->g_cin + g_rb);
  s->in_b = s->g_cin * -s->in_c;
  s->in_a = 1.0 / (g_ra + s->g_cin * (s->in_b + 1.0));
  s->in_e = g_ra * -s->in_a;
  s->dc_g = (fs + fs) * 1e-05;
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
  s->w[0] = 0.0; s->w[1] = -0.0; s->w[2] = slope ? 0.0 : 1.0; s->w[3] = -0.0; s->w[4] = slope ? 1.0 : 0.0;
}


static void prd_coefs(le_circ_prd* s, double fc, double q) {
  s->k4 = q * 4.04;
  s->kk = s->k4 * s->fb_scale;
  s->den = s->kk * 0.309 + 1.0;
  const double arg = fmin(fmax(fmax(fc, 1.0) * s->pi * s->inv_fs, -1.54), 1.54);
  s->g = s->g_ota * (s->g_c[0] * tan_b(arg));
  s->gnorm = ((s->kk + 1.0) * s->out_gain) / s->den;
  s->kg = s->kappa * s->g;
}

/* the soft limit every OTA here has, in double: h(u) = u L(u), u within +-2 */
static double ota_curve_d(double u) {
  u = fmin(fmax(u, -2.0), 2.0);
  return u * (((u * u) * -0.25 + 1.0) + u * ((u * fabs(u)) * 0.0625));
}

static const double kPrdOffset[5] = {-0.00312967, 0.0299215, 0.0217053, -0.0135, 0.0210892};

static double prd_tick(le_circ_prd* s, double x) {
  const double cur = s->gnorm * ota_curve_d(s->in_scale * x);
  const double t14 = (s->in_d - s->s_in) * s->in_c;
  const double t19 = s->in_a * (s->s_in + t14 * s->g_cin) - cur * s->in_e;
  const double ain = t14 - t19 * s->in_b;
  const double t23 = s->s_fb * -s->fb_c;
  const double t25 = t23 - s->vbias * s->fb_a;
  const double t28 = s->fb_d * (s->s_fb + s->g_cfb * t23);
  const double t29 = t28 + s->fb_bias;
  double e[4] = {s->n[0], s->n[1], s->n[2], s->n[3]};
  double ein = s->ein, efb = s->efb;
  double y = 0.0, vfb = 0.0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    float z[5], l[5];
    for (int32_t i = 0; i < 4; ++i) {
      z[i] = clampf2((float)(s->kappa * e[i] + kPrdOffset[i]));
      l[i] = ota_secant(z[i]);
    }
    const double d = ein - efb;
    z[4] = clampf2((float)(s->kappa * d + kPrdOffset[4]));
    l[4] = ota_secant(z[4]);
    double kl[4], gh[4], v[4], m[4];
    for (int32_t i = 0; i < 4; ++i) kl[i] = s->kg * (double)l[i];
    const double i4 = 1.0 / (s->g_c[3] + kl[3]);
    for (int32_t i = 0; i < 4; ++i) gh[i] = s->g * (double)(z[i] * l[i]) - e[i] * kl[i];
    v[3] = i4 * ((s->s[3] + gh[2]) - gh[3]);
    m[3] = kl[2] * -i4;
    const double i3 = 1.0 / (s->g_c[2] + kl[2]);
    v[2] = i3 * ((s->s[2] + gh[1]) - gh[2]);
    m[2] = kl[1] * -i3;
    const double i2 = 1.0 / (kl[1] + s->g_c[1]);
    v[1] = i2 * ((gh[0] + s->s[1]) - gh[1]);
    m[1] = kl[0] * -i2;
    const double i1 = 1.0 / (kl[0] + s->g_c[0]);
    const double kld = s->kg * (double)l[4];
    const double fbk = s->fb_b * kld;
    const double t158 = (s->s[0] + (t23 * kld + s->vbias * (fbk * s->fb_e - kld * s->fb_a))) - t28 * fbk;
    v[0] = i1 * ((t158 - (s->g * (double)(z[4] * l[4]) - d * kld)) - gh[0]);
    const double t168 = kld * i1 * ain;
    const double t169 = v[0] - t168;
    const double t173 = s->k4 * (s->fb_f * (fbk * -i1));
    const float zo = clampf2((float)(0.0145125 - e[3] * s->kappa_o));
    const float lo = ota_secant(zo);
    const double go = s->gm_o * (s->kappa_o * (double)lo);
    const double a = m[3] * -go;
    const double b = a * -m[2];
    const double c = b * -m[1];
    const double num = (((((s->gm_o * (double)(zo * lo) + e[3] * go) - go * v[3]) + c * (t168 - v[0])) - v[1] * b) - v[2] * a);
    y = fmin(fmax(num / (1.0 - t173 * c), -s->gm_o), s->gm_o);
    e[0] = clampd(t169 - t173 * y, s->sat_lo, s->sat_hi);
    e[1] = clampd(v[1] - m[1] * e[0], s->sat_lo, s->sat_hi);
    e[2] = clampd(v[2] - m[2] * e[1], s->sat_lo, s->sat_hi);
    e[3] = clampd(v[3] - m[3] * e[2], s->sat_lo, s->sat_hi);
    vfb = t29 - s->fb_f * (s->k4 * y);
    ein = ain;
    efb = t25 - s->fb_b * vfb;
  }
  for (int32_t i = 0; i < 4; ++i) s->n[i] = e[i];
  s->ein = ein; s->efb = efb;
  s->s_in = s->s_in + (s->g_cin * (t19 - ain) - s->s_in) * 2.0;
  s->s_fb = s->s_fb + (s->g_cfb * (vfb - efb) - s->s_fb) * 2.0;
  s->s[0] = s->s[0] + (e[0] * s->g_c[0] - s->s[0]) * 2.0;
  s->s[1] = s->s[1] + (s->g_c[1] * e[1] - s->s[1]) * 2.0;
  s->s[2] = s->s[2] + (s->g_c[2] * e[2] - s->s[2]) * 2.0;
  s->s[3] = s->s[3] + (e[3] * s->g_c[3] - s->s[3]) * 2.0;
  const double mix = (((((efb - ain) * s->w[0] + e[0] * s->w[1]) + e[1] * s->w[2]) + e[2] * s->w[3]) + e[3] * s->w[4]);
  const double yo = s->den * (s->gm_o * (s->out_k * ota_curve_d(0.0145125 - s->kappa_o * mix)));
  const double out = yo * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (yo - out) - s->s_dc;
  return out;
}

static void prd_rest(le_circ_prd* s, double x) {
  const double cur = s->gnorm * ota_curve_d(s->in_scale * x);
  const double ein = s->vbias;
  double e[4] = {0, 0, 0, 0}, efb = 0.0;
  double v[4] = {0}, m[4] = {0}, t162 = 0.0, e4in = 0.0;
  for (int32_t it = 0; it < 8; ++it) {
    float z[5], l[5];
    for (int32_t i = 0; i < 4; ++i) {
      z[i] = clampf2((float)(s->kappa * e[i] + kPrdOffset[i]));
      l[i] = ota_secant(z[i]);
    }
    const double d = ein - efb;
    z[4] = clampf2((float)(s->kappa * d + kPrdOffset[4]));
    l[4] = ota_secant(z[4]);
    double kl[4], gh[4];
    for (int32_t i = 0; i < 4; ++i) kl[i] = s->kg * (double)l[i];
    for (int32_t i = 0; i < 4; ++i) gh[i] = s->g * (double)(z[i] * l[i]) - e[i] * kl[i];
    const double i4 = 1.0 / kl[3], i3 = 1.0 / kl[2], i2 = 1.0 / kl[1], i1 = 1.0 / kl[0];
    v[3] = i4 * (gh[2] - gh[3]);
    v[2] = i3 * (gh[1] - gh[2]);
    m[3] = kl[2] * -i4;
    m[2] = kl[1] * -i3;
    v[1] = i2 * (gh[0] - gh[1]);
    const double kld = s->kg * (double)l[4];
    v[0] = i1 * ((ein * kld - (s->g * (double)(z[4] * l[4]) - d * kld)) - gh[0]);
    t162 = ein * (kld * i1);
    m[1] = kl[0] * -i2;
    e4in = e[3];
    e[0] = clampd(v[0] - t162, s->sat_lo, s->sat_hi);
    e[1] = clampd(v[1] - e[0] * m[1], s->sat_lo, s->sat_hi);
    e[2] = clampd(v[2] - m[2] * e[1], s->sat_lo, s->sat_hi);
    e[3] = clampd(v[3] - m[3] * e[2], s->sat_lo, s->sat_hi);
    efb = ein;
  }
  const float zo = clampf2((float)(0.0145125 - e4in * s->kappa_o));
  const float lo = ota_secant(zo);
  const double go = s->gm_o * (s->kappa_o * (double)lo);
  const double a = m[3] * -go;
  const double num = (((s->gm_o * (double)(zo * lo) + e4in * go) + (m[2] * (v[1] + (t162 - v[0]) * m[1])) * a) - go * v[3]) - v[2] * a;
  const double y = fmin(fmax(num, -s->gm_o), s->gm_o);
  const double k4y = y * s->k4;
  for (int32_t i = 0; i < 4; ++i) s->n[i] = e[i];
  s->ein = ein; s->efb = ein;
  s->s_in = (cur - s->vbias) * s->g_cin;
  s->s_fb = (k4y - s->vbias) * s->g_cfb;
  s->s[0] = e[0] * s->g_c[0];
  s->s[1] = s->g_c[1] * e[1];
  s->s[2] = s->g_c[2] * e[2];
  s->s[3] = e[3] * s->g_c[3];
  const double mix = ((e[0] * s->w[1] + e[1] * s->w[2]) + e[2] * s->w[3]) + e[3] * s->w[4];
  s->s_dc = s->dc_g * (s->den * (s->gm_o * (s->out_k * ota_curve_d(0.0145125 - s->kappa_o * mix))));
}


/* ---- PRD's high-pass: a four-stage ladder of high-pass cells with
 * diode-pair buffers, the feedback around the input pair ---- */

/* PRD's high-pass buffer: a quadratic and its tangent */
static const double kPrdHpBuf[5] = {-1.0150551795959473, 0.99624073505401611, 0.00013347165076993406,
                                    0.99624073505401611, 0.00026694330153986812};

static double prdhp_buf(double x, double* p) {
  const double f = (kPrdHpBuf[0] + x * kPrdHpBuf[1]) + x * (x * kPrdHpBuf[2]);
  *p = kPrdHpBuf[3] + x * kPrdHpBuf[4];
  return f - x * *p;
}

static float prdhp_secant(float z) {
  return ((z * z) * 0.10447673499584198f + 1.0f) + (z * 0.0494404099881649f) * (z * fabsf(z));
}

/* the input's limiter: a Pade tanh within +-6 */
static double prdhp_tanh(double u) {
  u = fmin(fmax(u, -6.0), 6.0);
  const double u2 = u * u, u4 = u2 * u2;
  return u * (((u2 * 0.09713866643739003 + 1.0) + u4 * 0.0005187561102793681) *
              (1.0 / ((u2 * 0.4298347838464428 + 1.0) + u4 * 0.0112204839857536)));
}

static void prdhp_setup(le_circ_prdhp* s, double fs, int slope) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c[4] = {2.7e-8, 2.6e-8, 2.8e-8, 2.7e-8}, c_out = 1e-5, c_min = 1e-15;
  const double r_a = 10000.0, r_b = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5, one = 1.0;
  s->kk_scale = 1.03; s->pre = 0.0900785; s->in_bias = 0.001; s->pi = 3.14159;
  s->inv_fs = 1.0 / fs;
  const double two = 1.0 / half;
  const double ivt = q_e / ((temp + 273.15) * k_b * one);
  s->g_cin = two * fmax(c_in, c_min) * fs;
  for (int32_t i = 0; i < 4; ++i) s->g_c[i] = two * fmax(c[i], c_min) * fs;
  const double g_ra = 1.0 / fmax(r_a, r_min);
  s->g_cout = two * fmax(c_out, c_min) * fs;
  const double g_rb = 1.0 / fmax(r_b, r_min);
  s->gd_k = ivt * 0.25;
  s->kappa = ivt * 0.5;
  s->g_ota = 0.99098 / s->kappa;
  s->out_k = 1.0 / s->pre;
  const double t40 = s->g_ota * 10.0;
  s->b_hi = t40 + t40;
  s->b_lo = t40 * -2.0;
  s->in_k = 1.0 / t40;
  s->cur_k = s->pre * t40;
  s->gd_k2 = 1.0 / s->gd_k;
  s->g_lim = t40;
  s->b_out = 1.0 / (s->g_cout + g_rb);
  s->a_out = s->g_cout * -s->b_out;
  s->b_in = 1.0 / (s->g_cin + g_ra);
  s->a_in = s->g_cin * -s->b_in;
  s->dc_g = 1e-05 * (fs + fs);
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
  s->w[0] = slope ? 0.0 : 1.0;
  s->w[1] = slope ? 1.0 : 0.0;
}

static void prdhp_coefs(le_circ_prdhp* s, double fc, double q) {
  s->k4 = q * 4.0;
  s->kk = s->k4 * s->kk_scale;
  s->cur_g = (s->k4 + 1.0) * s->cur_k;
  const double arg = fmin(fmax(fmax(fc, 1.0) * s->pi * s->inv_fs, -1.54), 1.54);
  s->g = s->g_ota * (s->kappa * (s->g_c[0] * tan_b(arg)));
}


static const double kPrdHpOffset[4] = {0.003, 0.001, -0.004, 0.002};

static double prdhp_tick(le_circ_prdhp* s, double x) {
  const double cur = s->cur_g * prdhp_tanh(s->in_k * x);
  const double vin = s->s_in * -s->b_in - cur * s->a_in;
  const double cout = s->s_out * -s->b_out;
  double b[4] = {s->b[0], s->b[1], s->b[2], s->b[3]};
  double nb[4] = {0}, y = 0.0, vout = 0.0, d = s->vd;
  for (int32_t pass = 0; pass < 2; ++pass) {
    double p[4], c[4], a[4], m[4], in[4];
    for (int32_t i = 3; i >= 0; --i) {
      c[i] = prdhp_buf(b[i], &p[i]);
      const float z = (float)(kPrdHpOffset[i] - s->kappa * b[i]);
      const double kl = s->g * (double)prdhp_secant(z);
      in[i] = i == 3 ? 1.0 / (s->g_c[3] + kl) : 1.0 / (kl + s->g_c[i]);
      a[i] = s->s[i] * in[i];
      m[i] = s->g_c[i] * -in[i];
    }
    const double w = fmin(fmax(d * s->gd_k + s->in_bias, -2.0), 2.0);
    const double lw = ((w * w) * -0.25 + 1.0) + w * ((w * fabs(w)) * 0.0625);
    const double gd = s->gd_k2 * (s->gd_k * lw);
    const double t150 = s->kk * gd;
    const double t152 = s->a_out * -t150;
    const double t155 = t152 * (m[3] * -p[3]);
    const double t156 = (m[2] * -p[2]) * t155;
    const double t159 = t156 * (m[1] * -p[1]);
    const double t161 = gd * vin + ((-c[0] - p[0] * a[0]) * t159);
    const double t167 = (s->gd_k2 * (w * lw) - d * gd) - cout * t150;
    const double t181 = t152 * (-c[3] - p[3] * a[3]) + ((-c[2] - p[2] * a[2]) * t155 + (-c[1] - p[1] * a[1]) * t156);
    const double m0 = s->g_c[0] * -in[0];
    y = fmin(fmax((t161 + (t167 + t181)) / (1.0 - t159 * (p[0] * m0)), -s->gd_k2), s->gd_k2);
    double up = y;
    for (int32_t i = 0; i < 4; ++i) {
      b[i] = clampd(i == 0 ? a[0] - up * m0 : a[i] - m[i] * up, s->b_lo, s->b_hi);
      nb[i] = c[i] + p[i] * b[i];
      up = nb[i];
    }
    vout = cout - s->a_out * nb[3];
    d = vin - s->kk * vout;
  }
  for (int32_t i = 0; i < 4; ++i) s->b[i] = b[i];
  s->vd = d;
  s->s_in = s->s_in + ((cur - vin) * s->g_cin - s->s_in) * 2.0;
  s->s[0] = s->s[0] + ((b[0] - y) * s->g_c[0] - s->s[0]) * 2.0;
  for (int32_t i = 1; i < 4; ++i) s->s[i] = s->s[i] + ((b[i] - nb[i - 1]) * s->g_c[i] - s->s[i]) * 2.0;
  s->s_out = s->s_out + ((nb[3] - vout) * s->g_cout - s->s_out) * 2.0;
  const double yo = s->out_k * (nb[1] * s->w[0] + nb[3] * s->w[1]);
  const double out = yo * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (yo - out) - s->s_dc;
  return out;
}

static void prdhp_rest(le_circ_prdhp* s, double x) {
  const double b0 = fmin(fmax(s->b_lo, 0.0), s->b_hi);
  const double p = kPrdHpBuf[3] + b0 * kPrdHpBuf[4];
  const double nb0 = b0 * p + (((kPrdHpBuf[0] + b0 * kPrdHpBuf[1]) + b0 * (b0 * kPrdHpBuf[2])) - b0 * p);
  const double w = fmin(fmax(s->in_bias, -2.0), 2.0);
  const double lw = ((w * w) * -0.25 + 1.0) + w * ((w * fabs(w)) * 0.0625);
  const double y = fmin(fmax(s->gd_k2 * (w * lw), -s->gd_k2), s->gd_k2);
  const double cur = s->cur_g * prdhp_tanh(s->in_k * x);
  for (int32_t i = 0; i < 4; ++i) s->b[i] = b0;
  s->vd = 0.0;
  s->s_out = nb0 * s->g_cout;
  for (int32_t i = 1; i < 4; ++i) s->s[i] = (b0 - nb0) * s->g_c[i];
  s->s[0] = s->g_c[0] * (b0 - y);
  s->s_in = cur * s->g_cin;
  s->s_dc = s->dc_g * (s->out_k * (nb0 * s->w[0] + nb0 * s->w[1]));
}

/* ---- the filter: ramps, the cutoff-dependent q, circuits ---- */

void le_circuit_init(le_circuit* f, double fs, int32_t type, int32_t circuit, int32_t slope,
                     float level) {
  memset(f, 0, sizeof *f);
  f->type = type; f->circuit = circuit; f->slope = slope; f->level = level;
  f->inv_fs = 1.0 / fs;
  f->qa = f->inv_fs;
  f->qb = fmin(f->inv_fs * 10000.0 + 0.25, 0.5);
  f->qc = 1.0 / (f->qb * f->qb * f->qb);
  f->rmax = 2.0;
  f->at_fc = -1.0;
  f->gout = circuit == LE_CIRC_PRD ? (double)(1.0f / level) / 0.275 : (double)(1.0f / level);
  for (int32_t i = 0; i < 2; ++i) {
    switch (circuit) {
      case LE_CIRC_OSR: {
        le_circ_osr* o = &f->u.osr[i];
        osr_setup(o, fs);
        o->w_bp = type == 2 ? 1.0 : 0.0;
        o->w_hp = (type == 1 || type == 3) ? 1.0 : 0.0;
        o->w_lp = (type == 0 || type == 3) ? 1.0 : 0.0;
      } break;
      case LE_CIRC_MS2:
        if (type == 0) ms2_setup(&f->u.ms2[i], fs, 1.0, 0.0, 0.0); else ms2hp_setup(&f->u.ms2hp[i], fs);
        break;
      case LE_CIRC_SMP:
        if (type == 0) smp_setup(&f->u.smp[i], fs); else smphp_setup(&f->u.smphp[i], fs);
        break;
      default:
        if (i == 0) { if (type == 0) prd_setup(&f->u.prd, fs, slope); else prdhp_setup(&f->u.prdhp, fs, slope); }
        break;
    }
  }
}

static void osr_morph_weights(float m, double* w) {
  const float m4 = m * 4.0f;
  const float hp = 1.5f - fabsf(m4 + -2.5f);
  const float whp = hp < 0.0f ? 0.0f : fminf(hp, 1.0f);
  const float lp = fabsf(m4 + -1.5f) + -0.5f;
  const float wlp = lp < 0.0f ? 0.0f : fminf(lp, 1.0f);
  const float s = wlp + whp;
  w[0] = wlp; w[1] = sqrtf(fmaxf(1.0f - s * s, 0.0f)); w[2] = whp;
}

void le_circuit_set_morph(le_circuit* f, float morph, float ramp) {
  double w[3];
  osr_morph_weights((float)fmod((double)morph, 1.0), w);
  for (int32_t j = 0; j < 3; ++j) {
    if (ramp > 0.0f) f->dwm[j] = (w[j] - f->wm[j]) * (double)ramp;
    else { f->wm[j] = w[j]; f->dwm[j] = 0.0; }
  }
}

void le_circuit_set(le_circuit* f, float fc, float r, float drive, float ramp) {
  const double gin = f->circuit == LE_CIRC_PRD ? (double)(f->level * drive) * 0.275 : (f->circuit == LE_CIRC_OSR && f->type == 4) ? (double)f->level : (double)(f->level * drive);
  if (ramp > 0.0f) {
    f->dfc = ((double)fc - f->fc) * (double)ramp;
    f->dr = ((double)r - f->r) * (double)ramp;
    f->dgin = (gin - f->gin) * (double)ramp;
  } else {
    f->fc = fc; f->r = r; f->gin = gin;
    f->dfc = f->dr = f->dgin = 0.0;
  }
}

void le_circuit_reset(le_circuit* f) { f->rest = 1; }

static double circ_q(const le_circuit* f, double fc, double r) {
  const double rr = fmin(r, f->rmax);
  const double e = fmax(rr + -1.0, 0.0);
  const double q = (rr * 4.0) / (rr * 3.0 + 1.0) + e * e * 4.0;
  const double d = fmin(f->qb, fc * f->qa) - f->qb;
  const double qmax = (d * d) * (d * (f->qc * (1.0 - fmax(q, 1.0)))) + 1.0;
  return fmin(q, qmax);
}

static double circ_q_prd(const le_circuit* f, double fc, double r) {
  const double rr = fmin(r, 1.25);
  const double e = fmax(rr + -1.0, 0.0);
  const double qa = rr + e * e * 4.0;
  const double q0 = f->slope ? qa : fmin(qa, (rr * 4.0) / (rr * -3.0 + 7.0));
  const double d = fmin(f->qb, fc * f->qa) - f->qb;
  const double qmax = d * (d * (d * (f->qc * (1.0 - fmax(q0, 1.0))))) + 1.0;
  return fmin(q0, qmax);
}

static double circ_q_prdhp(const le_circuit* f, double fc, double r) {
  const double rr = fmin(r, 1.25);
  const double e = fmax(rr + -1.0, 0.0);
  const double qa = rr + e * (e * 4.0);
  const double q0 = f->slope ? qa : fmin(qa, (rr * 4.0) / (rr * -3.0 + 7.0));
  const double d = fmin(f->qb, fc * f->qa) - f->qb;
  const double qmax = d * (d * (d * (f->qc * (1.0 - fmax(q0, 1.0))))) + 1.0;
  return fmin(q0, qmax);
}

static void circ_work_out(le_circuit* f, double q) {
  const int32_t n = f->slope ? 2 : 1;
  if (f->circuit == LE_CIRC_PRD && f->type == 0) { prd_coefs(&f->u.prd, f->fc, circ_q_prd(f, f->fc, f->r)); return; }
  if (f->circuit == LE_CIRC_PRD) { prdhp_coefs(&f->u.prdhp, f->fc, circ_q_prdhp(f, f->fc, f->r)); return; }
  if (f->circuit == LE_CIRC_OSR) {
    osr_coefs(&f->u.osr[0], f->fc, 1.0 - q, 0);
    if (n == 2) osr_coefs(&f->u.osr[1], f->fc, q * -0.5 + 1.0, 1);
    return;
  }
  for (int32_t i = 0; i < n; ++i) {
    const double qi = i ? q * 0.5 : q;
    if (f->circuit == LE_CIRC_SMP) { if (f->type == 0) smp_coefs(&f->u.smp[i], f->fc, qi); else smphp_coefs(&f->u.smphp[i], f->fc, qi); }
    else if (f->type == 0) ms2_coefs(&f->u.ms2[i], f->fc, qi); else ms2hp_coefs(&f->u.ms2hp[i], f->fc, qi);
  }
}

/* The coefficients at the cutoff and resonance of now, unless they stand. */
static void circ_coefs(le_circuit* f) {
  if (f->fc == f->at_fc && f->r == f->at_r) return;
  f->at_fc = f->fc;
  f->at_r = f->r;
  circ_work_out(f, circ_q(f, f->fc, f->r));
}

float le_circuit_tick(le_circuit* f, float x) {
  const int32_t n = f->slope ? 2 : 1;
  if (f->rest) {
    circ_coefs(f);
    for (int32_t i = 0; i < n; ++i) {
      if (f->circuit == LE_CIRC_PRD) { if (i == 0) { if (f->type == 0) prd_rest(&f->u.prd, 0.0); else prdhp_rest(&f->u.prdhp, 0.0); } }
      else if (f->circuit == LE_CIRC_OSR) osr_rest(&f->u.osr[i], 0.0);
      else if (f->circuit == LE_CIRC_SMP) { if (f->type == 0) smp_rest(&f->u.smp[i], 0.0); else smphp_rest(&f->u.smphp[i], 0.0); }
      else if (f->type == 0) ms2_rest(&f->u.ms2[i], 0.0); else ms2hp_rest(&f->u.ms2hp[i], 0.0);
    }
    f->rest = 0;
  }
  f->fc = f->fc + f->dfc;
  f->r = f->r + f->dr;
  f->gin = f->gin + f->dgin;
  double y = f->gin * (double)x;
  circ_coefs(f);
  if (f->circuit == LE_CIRC_OSR) {
    if (f->type == 4) for (int32_t j = 0; j < 3; ++j) f->wm[j] = f->wm[j] + f->dwm[j];
    for (int32_t i = 0; i < n; ++i) {
      le_circ_osr* o = &f->u.osr[i];
      if (f->type == 4) { o->w_lp = f->wm[0]; o->w_bp = f->wm[1]; o->w_hp = f->wm[2]; }
      y = osr_tick(o, y);
    }
  } else
  if (f->circuit == LE_CIRC_PRD) y = f->type == 0 ? prd_tick(&f->u.prd, y) : prdhp_tick(&f->u.prdhp, y); else
  if (f->circuit == LE_CIRC_SMP) { for (int32_t i = 0; i < n; ++i) y = f->type == 0 ? smp_tick(&f->u.smp[i], y) : smphp_tick(&f->u.smphp[i], y); } else
  for (int32_t i = 0; i < n; ++i) y = f->type == 0 ? ms2_tick(&f->u.ms2[i], y) : ms2hp_tick(&f->u.ms2hp[i], y);
  return (float)(y * f->gout);
}

static pthread_once_t g_tables_once = PTHREAD_ONCE_INIT;

void le_circuit_tables(void) { (void)pthread_once(&g_tables_once, tables_build); }
