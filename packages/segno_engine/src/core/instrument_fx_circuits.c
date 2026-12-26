/*
 * instrument_fx_circuits.c — the analogue filters (instrument_fx_circuits.h,
 * SEG-109). A capacitor takes the trapezoidal rule. What bends — amplifiers,
 * buffers, diodes and the transconductors that set the frequency — is taken as
 * a line through where it was last, the network solved for that, and the same
 * done once more from there.
 */
#include "instrument_fx_circuits.h"

#include <math.h>

#include "le_math.h"

/* The thermal voltage at 300 K, and what 10 kilohms conduct. */
#define CIR_VT (300.0 * 1.38e-23 / 1.60218e-19)
#define CIR_10K 1.0e-4

/* `value` = `c` + `k` times the unknown that a circuit is solved for. */
typedef struct line {
  double c, k;
} line;

static inline line line_of(double c, double k) { return (line){c, k}; }
static inline line line_add(line a, line b) { return (line){a.c + b.c, a.k + b.k}; }
static inline line line_by(line a, double k) { return (line){a.c * k, a.k * k}; }
static inline line line_plus(line a, double c) { return (line){a.c + c, a.k}; }
/* `f`, itself a line, at `a` */
static inline line line_at(line f, line a) { return (line){f.c + f.k * a.c, f.k * a.k}; }
static inline double line_on(line f, double x) { return f.c + f.k * x; }
/* where the unknown is what the line says */
static inline double line_meets(line a) { return a.c / (1.0 - a.k); }

static inline double cir_limit(double v, double lo, double hi) {
  return v < lo ? lo : v > hi ? hi : v;
}

/* ---- the curves ---- */

/* What a part puts out over what is put in, in pieces of the third order. */
typedef struct curve {
  const float (*rows)[4];
  int32_t count;
  float lo, hi, slope_lo, slope_hi, offset;
} curve;

static const float kAmpRows[24][4] = {
    {1.0f, 0.0f, 1.75234636e-08f, -1.75234636e-08f},
    {1.0f, -1.75234636e-08f, -3.50469307e-08f, 5.25703925e-08f},
    {1.0f, 7.00938614e-08f, 1.22664247e-07f, -1.92758108e-07f},
    {1.0f, -2.62851955e-07f, -4.55610063e-07f, 7.18462047e-07f},
    {1.0f, 9.81313974e-07f, 1.69977602e-06f, -2.68109011e-06f},
    {1.0f, -3.66240397e-06f, -6.34349408e-06f, 1.00058978e-05f},
    {1.0f, 1.3668302e-05f, 2.36741998e-05f, -3.73425028e-05f},
    {1.0f, -5.10108039e-05f, -8.83533066e-05f, 0.000139364114f},
    {1.0f, 0.000190374922f, 0.000329739036f, -0.000520113972f},
    {1.0f, -0.000710488879f, -0.00123060285f, 0.00194105855f},
    {0.99999994f, 0.00265148119f, 0.0045925728f, -0.0073844227f},
    {0.999859571f, -0.0103166411f, -0.0175606944f, -0.00180508452f},
    {0.970177174f, -0.0508532859f, -0.0229759496f, 0.0103031052f},
    {0.90665102f, -0.0658958629f, 0.00793336798f, -0.00198466121f},
    {0.846703887f, -0.0559831113f, 0.00197938457f, 0.000461101503f},
    {0.793161273f, -0.0506410375f, 0.00336268893f, -0.000288287876f},
    {0.745594621f, -0.0447805263f, 0.00249782531f, -8.32851292e-05f},
    {0.703228593f, -0.04003473f, 0.00224797009f, -0.000116843083f},
    {0.665325046f, -0.0358893201f, 0.00189744076f, -8.56317201e-05f},
    {0.63124752f, -0.0323513336f, 0.00164054555f, -7.4555006e-05f},
    {0.600462198f, -0.0292939059f, 0.00141688064f, -6.13475786e-05f},
    {0.572523773f, -0.026644187f, 0.00123283791f, -5.1650306e-05f},
    {0.547060788f, -0.0243334621f, 0.0010778869f, -4.34460599e-05f},
    {0.523761749f, -0.0223080274f, 0.000947548775f, -3.68643778e-05f},
};
static const curve kAmp = {kAmpRows, 24, 0.0f, 10.0f, 0.00979988649f, 0.00979988649f, 0.0f};

static const float kDiodeARows[32][4] = {
    {1.0952158f, 0.0297903847f, 0.00167180714f, 0.000105729072f},
    {1.12678373f, 0.0334511846f, 0.00198899442f, 0.000133451365f},
    {1.16235733f, 0.0378295295f, 0.00238934858f, 0.000170851461f},
    {1.20274711f, 0.0431207791f, 0.00290190289f, 0.000221248425f},
    {1.24899101f, 0.0495883301f, 0.0035656481f, 0.000290146068f},
    {1.30243516f, 0.0575900674f, 0.0044360864f, 0.000382264436f},
    {1.36484361f, 0.0676090345f, 0.00558287976f, 0.00050760177f},
    {1.43854308f, 0.0802975968f, 0.00710568484f, 0.000637490535f},
    {1.52658379f, 0.0964214355f, 0.00901815668f, 0.000772074505f},
    {1.63279557f, 0.116773978f, 0.0113343801f, 0.000282389083f},
    {1.76118624f, 0.140289903f, 0.0121815475f, -0.00133073376f},
    {1.91232693f, 0.160660803f, 0.00818934664f, -0.012592759f},
    {2.06858444f, 0.139261216f, -0.0295889322f, -0.00494449027f},
    {2.17331219f, 0.0652498752f, -0.044422403f, 0.012029578f},
    {2.20616913f, 0.0124938032f, -0.00833366904f, 0.0021708631f},
    {2.2125001f, 0.0023390539f, -0.00182108022f, 0.000447322265f},
    {2.21346545f, 3.88602639e-05f, -0.000479113456f, -0.000406975189f},
    {2.21261835f, -0.0021402922f, -0.00170003902f, -0.00163295481f},
    {2.20714498f, -0.0104392348f, -0.00659890333f, -0.0104884421f},
    {2.17961836f, -0.0551023707f, -0.0380642302f, 0.00141861662f},
    {2.08787036f, -0.126974985f, -0.0338083804f, 0.0127863633f},
    {1.93987346f, -0.156232655f, 0.00455070939f, 0.00223799655f},
    {1.79042947f, -0.140417248f, 0.0112646986f, -8.33092563e-05f},
    {1.66119361f, -0.118137769f, 0.0110147716f, -0.000674210663f},
    {1.55339646f, -0.0981308594f, 0.00899213925f, -0.00061331992f},
    {1.46364439f, -0.0819865465f, 0.00715217926f, -0.000498613983f},
    {1.38831139f, -0.0691780299f, 0.00565633737f, -0.000381748105f},
    {1.32440794f, -0.0590105951f, 0.00451109326f, -0.000291834061f},
    {1.2696166f, -0.0508639105f, 0.00363559113f, -0.000223767347f},
    {1.22216451f, -0.0442640297f, 0.00296428893f, -0.000173391585f},
    {1.18069136f, -0.0388556272f, 0.0024441143f, -0.000135789218f},
    {1.14414406f, -0.0343747661f, 0.00203674659f, -0.000107784581f},
};
static const curve kDiodeA = {kDiodeARows, 32, -3.0f, 3.0f, 0.618569732f, 0.621704221f, 0.0f};

static const float kBufferARows[24][4] = {
    {0.60178715f, 0.0582612604f, 0.005372304f, 0.000872794655f},
    {0.666293502f, 0.0716242492f, 0.00799068809f, 0.000380786805f},
    {0.746289253f, 0.0887479857f, 0.00913304836f, 0.00394426566f},
    {0.84811455f, 0.118846886f, 0.0209658463f, -0.0321211778f},
    {0.955806077f, 0.0644150376f, -0.0753976926f, 0.028783448f},
    {0.973606884f, -2.99956118e-05f, 0.0109526562f, -0.00524226809f},
    {0.979287267f, 0.00614851154f, -0.00477414858f, 0.00176967669f},
    {0.982431352f, 0.00190924481f, 0.000534881605f, -0.000356491102f},
    {0.984518945f, 0.00190953468f, -0.000534591672f, 0.000147176048f},
    {0.986041069f, 0.00128187961f, -9.30635069e-05f, -1.32308069e-05f},
    {0.987216651f, 0.00105606008f, -0.000132755929f, 2.09703558e-05f},
    {0.988160968f, 0.000853459351f, -6.98448566e-05f, -3.1804525e-06f},
    {0.988941371f, 0.000704228296f, -7.93862127e-05f, 3.43543288e-05f},
    {0.989600599f, 0.00064851885f, 2.36767701e-05f, -0.000105779327f},
    {0.990167022f, 0.000378534372f, -0.000293661229f, 0.000408620253f},
    {0.990660489f, 0.0010170727f, 0.000932199531f, -0.00151435309f},
    {0.991095424f, -0.00166158739f, -0.00361085963f, 0.00565946102f},
    {0.991482437f, 0.00809507631f, 0.0133675234f, -0.0211154874f},
    {0.991829515f, -0.0285163391f, -0.049978938f, 0.0121763768f},
    {0.925510645f, -0.0919450819f, -0.0134498077f, 0.00969583448f},
    {0.829811573f, -0.0897571966f, 0.0156376958f, -0.00364307826f},
    {0.752048969f, -0.0694110394f, 0.00470846053f, 0.000265909126f},
    {0.687612355f, -0.0591963902f, 0.00550618768f, -0.000575643382f},
    {0.633346498f, -0.0499109477f, 0.00377925765f, -0.00019526617f},
};
static const curve kBufferA = {kBufferARows, 24, -6.8f, 9.0f, -1.01926485e-08f, 1.58782332e-05f, -0.894385993f};

static const float kDiodeBRows[32][4] = {
    {0.797092855f, -0.0110151079f, -0.000624325534f, -4.0587307e-05f},
    {0.785412848f, -0.0123855211f, -0.000746087462f, -5.1790299e-05f},
    {0.772229433f, -0.014033067f, -0.000901458377f, -6.73669419e-05f},
    {0.75722754f, -0.0160380844f, -0.00110355916f, -8.89036091e-05f},
    {0.73999697f, -0.0185119137f, -0.00137027004f, -0.000120855242f},
    {0.719993949f, -0.0216150191f, -0.00173283578f, -0.000164128214f},
    {0.696481943f, -0.0255730767f, -0.00222522044f, -0.000238325869f},
    {0.668445349f, -0.0307384934f, -0.00294019794f, -0.000340593571f},
    {0.634426057f, -0.0376406722f, -0.00396197848f, -0.000527897966f},
    {0.592295527f, -0.0471483208f, -0.00554567249f, -0.000772112224f},
    {0.538829386f, -0.0605560057f, -0.00786200911f, -0.00138207641f},
    {0.469029307f, -0.0804262534f, -0.0120082386f, -0.0013363742f},
    {0.375258446f, -0.108451851f, -0.0160173606f, -0.00228003808f},
    {0.248509198f, -0.147326693f, -0.0228574742f, 0.0226251427f},
    {0.100950174f, -0.125166208f, 0.045017954f, -0.00142268604f},
    {0.0193792321f, -0.0393983647f, 0.0407498926f, -0.0140445624f},
    {0.00668620039f, -3.22620726e-05f, -0.00138379249f, 0.0142792072f},
    {0.019549353f, 0.0400377735f, 0.0414538272f, 0.0010866049f},
    {0.102127559f, 0.126205251f, 0.0447136424f, -0.0226711687f},
    {0.250375271f, 0.147619024f, -0.0232998636f, 0.00242682872f},
    {0.37712127f, 0.108299777f, -0.0160193779f, 0.00133392145f},
    {0.47073558f, 0.0802627876f, -0.0120176133f, 0.00138993165f},
    {0.540370703f, 0.0603973567f, -0.00784781855f, 0.000770826067f},
    {0.593691051f, 0.0470141992f, -0.00553533994f, 0.000527696335f},
    {0.635697603f, 0.0375266075f, -0.00395225128f, 0.000339931285f},
    {0.669611871f, 0.0306418985f, -0.00293245725f, 0.000237830463f},
    {0.697559178f, 0.0254904758f, -0.00221896591f, 0.000163749733f},
    {0.720994413f, 0.0215437934f, -0.00172771676f, 0.000120539793f},
    {0.740931034f, 0.0184499789f, -0.00136609736f, 8.86618363e-05f},
    {0.758103609f, 0.0159837697f, -0.00110011187f, 6.71751186e-05f},
    {0.773054421f, 0.0139850713f, -0.000898586528f, 5.16376094e-05f},
    {0.786192536f, 0.0123428106f, -0.000743673707f, 4.04667699e-05f},
};
static const curve kDiodeB = {kDiodeBRows, 32, -2.0f, 2.0f, 0.992188334f, 0.992221415f, 0.0f};

static const float kBufferBRows[24][4] = {
    {0.594788015f, 0.057583645f, 0.00505603105f, 0.00111643528f},
    {0.658544123f, 0.0710450113f, 0.00840533711f, -0.00038502051f},
    {0.737609446f, 0.0867006257f, 0.00725027546f, 0.00669011427f},
    {0.838250458f, 0.121271521f, 0.0273206178f, -0.035239052f},
    {0.951603532f, 0.0701956004f, -0.0783965364f, 0.0292981137f},
    {0.972700715f, 0.00129686005f, 0.00949780177f, -0.00469349464f},
    {0.978801906f, 0.00621198025f, -0.00458268216f, 0.00167056872f},
    {0.982101738f, 0.00205832231f, 0.000429024221f, -0.000319180399f},
    {0.984269917f, 0.00195882958f, -0.000528516946f, 0.000140859687f},
    {0.985841095f, 0.00132437458f, -0.000105937906f, -9.87909152e-06f},
    {0.987049639f, 0.00108286156f, -0.000135575174f, 2.06578043e-05f},
    {0.988017619f, 0.000873684592f, -7.36017682e-05f, -1.83875341e-06f},
    {0.988815844f, 0.000720964803f, -7.91180282e-05f, 3.12327829e-05f},
    {0.9894889f, 0.000656427117f, 1.4580316e-05f, -9.34669588e-05f},
    {0.990066469f, 0.000405186875f, -0.000265820563f, 0.00036323932f},
    {0.990569055f, 0.000963263738f, 0.000823897426f, -0.00134464179f},
    {0.99101162f, -0.00142286683f, -0.00321002793f, 0.00502634374f},
    {0.99140507f, 0.00723610912f, 0.011869004f, -0.0187524017f},
    {0.991757751f, -0.0252830852f, -0.0443881974f, 0.00833621435f},
    {0.930422664f, -0.0890508369f, -0.0193795543f, 0.0122233592f},
    {0.834215641f, -0.0911398679f, 0.0172905233f, -0.00432595145f},
    {0.756040335f, -0.0695366785f, 0.00431267032f, 0.000445342768f},
    {0.691261709f, -0.0595753081f, 0.00564869866f, -0.000627250352f},
    {0.636707842f, -0.050159663f, 0.00376694743f, -0.000180117786f},
};
static const curve kBufferB = {kBufferBRows, 24, -6.8f, 9.0f, 0.0f, 1.58945913e-05f, -0.950995088f};

/* The curve as the line through the origin and where it is at `x`. */
static line curve_line(const curve* t, double at) {
  const float x = (float)at;
  const float in = x < t->lo ? t->lo : x > t->hi ? t->hi : x;
  const float place = (in - t->lo) * (float)t->count / (t->hi - t->lo);
  int32_t i = (int32_t)place;
  if (i > t->count - 1) i = t->count - 1;
  const float f = place - (float)i;
  const float* c = t->rows[i];
  const float ratio = c[0] + f * c[1] + f * f * (c[2] + f * c[3]);
  const float under = x < t->lo ? (x - t->lo) * t->slope_lo : 0.0f;
  const float over = x > t->hi ? (x - t->hi) * t->slope_hi : 0.0f;
  const double value = (double)t->offset + (double)under + (double)over + (double)in * (double)ratio;
  return line_of(value - (double)ratio * at, (double)ratio);
}

static double curve_on(const curve* t, double x) { return line_on(curve_line(t, x), x); }

/* The amplifier, the same both ways. */
static double cir_amp(double x) { return copysign(curve_on(&kAmp, fabs(x)), x); }

/* Where a buffer gives `y`. */
static double curve_back(const curve* t, double y) {
  double lo = t->lo, hi = t->hi;
  for (int i = 0; i < 48; ++i) {
    const double mid = 0.5 * (lo + hi);
    if (curve_on(t, mid) < y) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return 0.5 * (lo + hi);
}

/* How far a transconductor falls short of a straight line at `z`. */
static inline double cir_short(double z) {
  z = cir_limit(z, -2.0, 2.0);
  return 1.0 - z * z * 0.25 + z * z * fabs(z) * 0.0625;
}

static inline double cir_bent(double z) { return cir_limit(z, -2.0, 2.0) * cir_short(z); }

/* The current of one of conductance `g` that is at `d` volts. */
static inline line cir_current(double g, double scale, double offset, double d) {
  const double z = scale * d + offset;
  const double slope = g * cir_short(z);
  return line_of(slope * cir_limit(z, -2.0, 2.0) - scale * slope * d, scale * slope);
}

/* ---- the capacitors ---- */

static inline void cir_store(double* s, double g, double v) { *s = 2.0 * g * v - *s; }

/* `v` through a coupling capacitor of 10 microfarads into 10 kilohms, as a
 * line in it. */
static inline line cir_coupled(double g, double s) {
  return line_of(-s / (g + CIR_10K), g / (g + CIR_10K));
}

static double cir_block(double* s, double g, double y) {
  const double out = line_on(cir_coupled(g, *s), y);
  cir_store(s, g, y - out);
  return out;
}

/* ---- the settings ---- */

void fx_pass_weights(int pass, float x, float weights[3]) {
  float low = 0.0f, band = 0.0f, high = 0.0f;
  switch (pass) {
    case FX_PASS_LOW:
      low = 1.0f;
      break;
    case FX_PASS_HIGH:
      high = 1.0f;
      break;
    case FX_PASS_BAND:
      band = 1.0f;
      break;
    case FX_PASS_NOTCH:
      low = high = 1.0f;
      break;
    default:
      low = fminf(fmaxf(fabsf(x - 1.5f) - 0.5f, 0.0f), 1.0f);
      high = fminf(fmaxf(1.5f - fabsf(x - 2.5f), 0.0f), 1.0f);
      band = sqrtf(fmaxf(1.0f - (low + high) * (low + high), 0.0f));
      break;
  }
  weights[0] = low;
  weights[1] = band;
  weights[2] = high;
}

void fx_circuit_shape_set(fx_circuit_shape* shape, fx_circuit_kind kind, int pass, int steep,
                          float morph, double rate) {
  *shape = (fx_circuit_shape){.kind = kind, .pass = pass, .steep = steep, .rate = rate};
  fx_pass_weights(pass, morph, shape->weights);
  /* the ladder makes high and band of the differences between its stages */
  const double low = (double)shape->weights[0], band = (double)shape->weights[1];
  const double high = (double)shape->weights[2];
  const double a = high, b = -2.0 * high - band, c = low + band + high;
  const double taps[2][5] = {{a, b, c, 0.0, 0.0},
                             {a * a, 2.0 * a * b, 2.0 * a * c + b * b, 2.0 * b * c, c * c}};
  for (int i = 0; i < 5; ++i) shape->taps[i] = taps[steep ? 1 : 0][i];
}

/* What a frame's frequency and resonance make of a circuit. */
typedef struct setting {
  double tan;  /* of half the turn a frame */
  double q;    /* how much it rings */
  double big;  /* a coupling capacitor */
} setting;

static setting cir_setting(const fx_circuit_shape* shape, float hz, float r) {
  const double rate = shape->rate;
  const double w = fmin(3.14159 * fmax((double)hz, 1.0) / rate, 1.54);
  double q;
  if (shape->kind == FX_CIRCUIT_PRD) {
    const double at = fmin((double)r, 1.25), over = fmax(at - 1.0, 0.0);
    q = at + 4.0 * over * over;
    if (!shape->steep) q = fmin(q, 4.0 * at / (7.0 - 3.0 * at));
  } else {
    q = (double)fx_ringing(fminf(r, 2.0f));
  }
  /* near the top it may ring for good less and less */
  const double b = fmin(10000.0 / rate + 0.25, 0.5), d = fmin(b, (double)hz / rate) - b;
  const double top = d * d * d * (1.0 - fmax(q, 1.0)) / (b * b * b) + 1.0;
  return (setting){.tan = w * (1.00111 - 0.075021 * w * w) / (1.0 - 0.405097 * w * w),
                   .q = fmin(q, top),
                   .big = 2.0 * 10.0e-6 * rate};
}

/* ---- MS2 ---- */

/* The voltages it is worked out from: across its two transconductors, at its
 * two buffers and at its output. */
enum { MS2_D1, MS2_D2, MS2_B1, MS2_B2, MS2_OUT };

static double cir_ms2(const fx_circuit_shape* shape, fx_circuit_section* c, const setting* t,
                      double q, double in, int rests) {
  const double limit = 5.1, scale = 0.0107632 / CIR_VT, gc = 2.0 * 2.2e-9 * shape->rate;
  const int high = shape->pass == FX_PASS_HIGH;
  const double most = high ? 2.37138 : 2.69154, feedback = 0.91351 * q;
  const double g = (high ? 1.00923 : 1.02038) / scale * gc * t->tan;
  double *s = c->s, *at = c->at;
  if (rests) {
    const double x = curve_on(&kDiodeA, 0.009);
    const double n1 = (high ? x : 0.0) + 0.015 / scale, n2 = high ? 0.01 / scale : 0.025 / scale;
    at[MS2_D1] = -0.015 / scale;
    at[MS2_D2] = -0.01 / scale;
    at[MS2_B1] = curve_back(&kBufferA, n1);
    at[MS2_B2] = curve_back(&kBufferA, n2);
    at[MS2_OUT] = 0.0;
    s[0] = 0.0;
    s[1] = gc * (at[MS2_B1] - (high ? 0.0 : x));
    s[2] = gc * (at[MS2_B2] - (high ? n1 : 0.0));
    s[3] = t->big * n2;
  }
  const double w = cir_amp(most * in);
  const double uc = high ? 0.0 : (double)shape->weights[0] * w;
  const double u1 = (double)shape->weights[1] * w, u2 = high ? 0.0 : (double)shape->weights[2] * w;
  const double vin = high ? 0.0 : line_on(cir_coupled(t->big, s[0]), uc);
  const line out = cir_coupled(t->big, s[3]);
  double x = 0.0, n1 = 0.0, n2 = 0.0;
  for (int pass = 0; pass < 2; ++pass) {
    const line i1 = cir_current(g, scale, 0.015, at[MS2_D1]);
    const line i2 = cir_current(g, scale, 0.01, at[MS2_D2]);
    const line b1n = curve_line(&kBufferA, at[MS2_B1]), b2n = curve_line(&kBufferA, at[MS2_B2]);
    const line diode = curve_line(&kDiodeA, feedback * at[MS2_OUT] + 0.009);
    /* all in the diodes' voltage */
    const double y1 = 1.0 / (gc + i1.k * b1n.k), y2 = 1.0 / (gc + i2.k * b2n.k);
    const line b1 =
        high ? line_of((gc * w + s[1] + i1.c - i1.k * b1n.c) * y1, i1.k * y1)
             : line_of((gc * (u1 - u2) + s[1] + i1.c + i1.k * (vin - b1n.c)) * y1, gc * y1);
    const line b2 =
        high ? line_of((s[2] + i2.c + gc * b1n.c - i2.k * b2n.c) * y2, gc * b1n.k * y2)
             : line_of((s[2] + gc * u2 + i2.c + i2.k * (b1n.c - b2n.c)) * y2, i2.k * b1n.k * y2);
    const line o = line_at(out, line_at(b2n, line_at(b2, b1)));
    x = cir_limit(line_meets(line_at(diode, line_plus(line_by(o, feedback), 0.009))), -limit, limit);
    at[MS2_B1] = cir_limit(line_on(b1, x), -4.0 * limit, 4.0 * limit);
    at[MS2_B2] = cir_limit(line_on(b2, at[MS2_B1]), -4.0 * limit, 4.0 * limit);
    const double lo = curve_on(&kBufferA, -4.0 * limit), hi = curve_on(&kBufferA, 4.0 * limit);
    n1 = cir_limit(line_on(b1n, at[MS2_B1]), lo, hi);
    n2 = cir_limit(line_on(b2n, at[MS2_B2]), lo, hi);
    at[MS2_OUT] = line_on(out, n2);
    at[MS2_D1] = (high ? x : vin) - n1;
    at[MS2_D2] = high ? -n2 : n1 - n2;
  }
  cir_store(&s[0], t->big, uc - vin);
  cir_store(&s[1], gc, at[MS2_B1] - (high ? w : u1 - u2 + x));
  cir_store(&s[2], gc, at[MS2_B2] - (high ? n1 : u2));
  cir_store(&s[3], t->big, n2 - at[MS2_OUT]);
  return at[MS2_OUT] / most;
}

/* ---- OSR ---- */

enum { OSR_D, OSR_N1, OSR_B1, OSR_B2 };

static double cir_osr(const fx_circuit_shape* shape, fx_circuit_section* c, const setting* t,
                      double q, double in, int rests) {
  const double limit = 5.2, scale = 0.0049505 / CIR_VT, gc = 2.0 * 1.0e-9 * shape->rate;
  const double most = 2.59076, damping = 2.0 * (1.0 - q) - 0.01;
  const double g = 1.00934 / scale * gc * t->tan;
  double *s = c->s, *at = c->at;
  if (rests) {
    at[OSR_D] = at[OSR_N1] = 0.0;
    at[OSR_B1] = at[OSR_B2] = curve_back(&kBufferB, 0.0);
    s[0] = s[3] = 0.0;
    s[1] = s[2] = gc * at[OSR_B1];
  }
  const double w = cir_amp(most * in);
  const double vin = line_on(cir_coupled(t->big, s[0]), w);
  double n1 = 0.0, n2 = 0.0;
  for (int pass = 0; pass < 2; ++pass) {
    const line i1 = cir_current(g, scale, 0.0, at[OSR_D]);
    const line i2 = cir_current(g, scale, 0.0, at[OSR_N1]);
    const line b1n = curve_line(&kBufferB, at[OSR_B1]), b2n = curve_line(&kBufferB, at[OSR_B2]);
    const line diode = curve_line(&kDiodeB, at[OSR_N1]);
    const line b1 = line_by(line_plus(i1, s[1]), 1.0 / gc);
    const line b2 = line_by(line_plus(i2, s[2]), 1.0 / gc);
    const line first = line_at(b1n, b1), second = line_at(b2n, line_at(b2, first));
    const line taken = line_add(line_add(line_by(first, damping), line_at(diode, first)), second);
    at[OSR_D] = cir_limit(line_meets(line_plus(line_by(taken, -1.0), vin)), -limit, limit);
    at[OSR_B1] = cir_limit(line_on(b1, at[OSR_D]), -limit, limit);
    const double lo = curve_on(&kBufferB, -4.0 * limit), hi = curve_on(&kBufferB, 4.0 * limit);
    n1 = cir_limit(line_on(b1n, at[OSR_B1]), lo, hi);
    at[OSR_B2] = cir_limit(line_on(b2, n1), -limit, limit);
    n2 = cir_limit(line_on(b2n, at[OSR_B2]), lo, hi);
    at[OSR_N1] = n1;
  }
  cir_store(&s[0], t->big, w - vin);
  cir_store(&s[1], gc, at[OSR_B1]);
  cir_store(&s[2], gc, at[OSR_B2]);
  const float* mix = shape->weights;
  const double y = (double)mix[0] * n2 + (double)mix[1] * n1 + (double)mix[2] * at[OSR_D];
  return cir_block(&s[3], t->big, y / most);
}

/* ---- SMP ---- */

enum { SMP_D1, SMP_D2, SMP_B1, SMP_B2 };

static double cir_smp(const fx_circuit_shape* shape, fx_circuit_section* c, const setting* t,
                      double q, double in, int rests) {
  const double limit = 5.1, scale = 0.0107632 / CIR_VT, gc = 2.0 * 1.0e-9 * shape->rate;
  const int high = shape->pass == FX_PASS_HIGH;
  const double most = high ? 2.41841 : 2.47474, feedback = (high ? 0.914414 : 0.904249) * q;
  const double g = (high ? 1.01292 : 1.01126) / scale * gc * t->tan;
  double *s = c->s, *at = c->at;
  if (rests) {
    at[SMP_D1] = at[SMP_D2] = 0.0;
    at[SMP_B1] = at[SMP_B2] = curve_back(&kBufferA, 0.0);
    s[0] = s[3] = 0.0;
    s[1] = s[2] = gc * at[SMP_B1];
  }
  const double w = cir_amp(most * in);
  const double vin = line_on(cir_coupled(t->big, s[0]), w);
  double n0 = 0.0, n1 = 0.0, n2 = 0.0;
  for (int pass = 0; pass < 2; ++pass) {
    const line i1 = cir_current(g, scale, 0.0, at[SMP_D1]);
    const line i2 = cir_current(g, scale, 0.0, at[SMP_D2]);
    const line b1n = curve_line(&kBufferA, at[SMP_B1]), b2n = curve_line(&kBufferA, at[SMP_B2]);
    const double lo = curve_on(&kBufferA, -4.0 * limit), hi = curve_on(&kBufferA, 4.0 * limit);
    const double y2 = 1.0 / (gc + i2.k * b2n.k);
    if (high) {
      const line diode = curve_line(&kDiodeA, feedback * at[SMP_D2] * -1.0);
      /* in the diodes' voltage: the input less the first stage, then it */
      const line b1i = line_by(line_plus(i1, s[1]), 1.0 / gc);
      const double y0 = 1.0 / (1.0 + b1n.k * b1i.k);
      const line n0x = line_of((vin - b1n.c - b1n.k * b1i.c) * y0, y0);
      const line b2 = line_of((s[2] + i2.c + gc * b1n.c - i2.k * b2n.c) * y2, gc * b1n.k * y2);
      const line second = line_at(b2n, line_at(b2, line_at(b1i, n0x)));
      const double x = cir_limit(line_meets(line_at(diode, line_by(second, feedback))), -limit, limit);
      n0 = cir_limit(line_on(n0x, x), -limit, limit);
      at[SMP_B1] = cir_limit(line_on(b1i, n0), -4.0 * limit, 4.0 * limit);
      at[SMP_B2] = cir_limit(line_on(b2, at[SMP_B1]), -4.0 * limit, 4.0 * limit);
    } else {
      const line diode = curve_line(&kDiodeA, feedback * at[SMP_D2]);
      const double y1 = 1.0 / (gc + i1.k * b1n.k);
      const line b1 = line_of((s[1] + i1.c + i1.k * (vin - b1n.c)) * y1, i1.k * y1);
      const line b2 = line_of((s[2] + i2.c + i2.k * (b1n.c - b2n.c)) * y2, i2.k * b1n.k * y2);
      const line across = line_add(line_at(b1n, b1), line_by(line_at(b2n, line_at(b2, b1)), -1.0));
      const double x = cir_limit(line_meets(line_at(diode, line_by(across, feedback))), -limit, limit);
      n0 = cir_limit(vin + x, -limit, limit);
      at[SMP_B1] = cir_limit(line_on(b1, n0 - vin), -4.0 * limit, 4.0 * limit);
      at[SMP_B2] = cir_limit(line_on(b2, at[SMP_B1]), -4.0 * limit, 4.0 * limit);
    }
    n1 = cir_limit(line_on(b1n, at[SMP_B1]), lo, hi);
    n2 = cir_limit(line_on(b2n, at[SMP_B2]), lo, hi);
    at[SMP_D1] = high ? n0 : n0 - n1;
    at[SMP_D2] = high ? -n2 : n1 - n2;
  }
  cir_store(&s[0], t->big, w - vin);
  cir_store(&s[1], gc, at[SMP_B1]);
  cir_store(&s[2], gc, at[SMP_B2] - (high ? n1 : 0.0));
  return cir_block(&s[3], t->big, (high ? n0 - n2 : n2) / most);
}

/* ---- PRD ---- */

static const double kLadder[4] = {27.0e-9, 26.0e-9, 28.0e-9, 27.0e-9};

/* The voltages of its four stages, and across its first transconductor. */
enum { PRD_FIRST = 4 };

static double cir_prd(const fx_circuit_shape* shape, fx_circuit_section* c, const setting* t,
                      double in, int rests) {
  static const double offsets[4] = {-0.00312967, 0.0299215, 0.0217053, -0.0135};
  const double scale = 1.0 / (2.0 * CIR_VT), last = 1.0 / (4.0 * CIR_VT), most = 2.0 / last;
  const double shift = 0.0145125, start = 0.0210892, bias = 2.5;
  const double k4 = 4.04 * t->q, den = 1.0 + 0.309 * k4, big = t->big;
  const double level = den * most / 0.407463;
  const double top = 0.225 * CIR_VT * 29.933606208922594; /* ln(1e13 + 1) */
  double gc[4], *s = c->s, *e = c->at;
  for (int i = 0; i < 4; ++i) gc[i] = 2.0 * kLadder[i] * shape->rate;
  const double g = 1.0005 / scale * gc[0] * t->tan;
  /* a coupling capacitor between two 10 kilohms, the far one to the bias */
  const double pair = 1.0 / (1.0 + 2.0 * big / CIR_10K);
  if (rests) {
    for (int i = 0; i < 4; ++i) {
      e[i] = -(start + offsets[i]) / scale;
      s[i] = gc[i] * e[i];
    }
    e[PRD_FIRST] = 0.0;
    s[4] = -bias * big;
    s[5] = (k4 * most * cir_bent(shift - last * e[3]) - bias) * big;
    double still = 0.0;
    for (int i = 0; i < 4; ++i) still += shape->taps[i + 1] * e[i];
    s[6] = big * level * cir_bent(shift - last * still);
  }
  const double j = (k4 + 1.0) / den * 0.407463 / 0.16129 * cir_bent(0.16129 * in);
  const double through = (big * (j - bias) - s[4]) * pair / CIR_10K;
  const double q = bias + through;
  double y = 0.0, back = 0.0;
  for (int pass = 0; pass < 2; ++pass) {
    const double z = shift - last * e[3], slope = -last * most * cir_short(z);
    const line output = line_of(most * cir_bent(z) - slope * e[3], slope);
    const line returned = line_of(bias - (big * bias + s[5]) * pair / CIR_10K,
                                  big * k4 * pair / CIR_10K);
    const line i0 = cir_current(g, scale, start, e[PRD_FIRST]);
    line stage[4], all = {0.0, 1.0}; /* each in the one before it, the first in `returned` */
    line before = line_of(-i0.c - i0.k * q, i0.k);
    for (int i = 0; i < 4; ++i) {
      const line own = cir_current(g, scale, offsets[i], e[i]);
      stage[i] = line_by(line_plus(before, s[i] - own.c), 1.0 / (gc[i] + own.k));
      all = line_at(stage[i], all);
      before = own;
    }
    y = cir_limit(line_meets(line_at(output, line_at(all, returned))), -most, most);
    back = line_on(returned, y);
    double x = back;
    for (int i = 0; i < 4; ++i) x = e[i] = cir_limit(line_on(stage[i], x), -top, top);
    e[PRD_FIRST] = q - back;
  }
  double mix = shape->taps[0] * (back - q);
  for (int i = 0; i < 4; ++i) mix += shape->taps[i + 1] * e[i];
  for (int i = 0; i < 4; ++i) cir_store(&s[i], gc[i], e[i]);
  cir_store(&s[4], big, j - bias - 2.0 * through);
  cir_store(&s[5], big, k4 * y - bias - 2.0 * (back - bias));
  const double out = level * cir_bent(shift - last * mix);
  return cir_block(&s[6], big, out);
}

/* The buffer between the stages of the high-pass ladder, and its slope. */
static inline double prd_buffer(double b) {
  return -1.0150551795959 + 0.99624073505402 * b + 0.000133471650769934 * b * b;
}
static inline line prd_buffer_line(double b) {
  const double k = 0.99624073505402 + 2.0 * 0.000133471650769934 * b;
  return line_of(prd_buffer(b) - k * b, k);
}

static double cir_prd_high(const fx_circuit_shape* shape, fx_circuit_section* c, const setting* t,
                           double in, int rests) {
  static const double offsets[4] = {0.003, 0.001, -0.004, 0.002};
  const double scale = 1.0 / (2.0 * CIR_VT), last = 1.0 / (4.0 * CIR_VT);
  const double most = 9.9098 / scale, level = 0.0900785, big = t->big;
  const double k4 = 4.0 * t->q;
  double gc[4], *s = c->s, *b = c->at; /* the last of them the first transconductor's */
  for (int i = 0; i < 4; ++i) gc[i] = 2.0 * kLadder[i] * shape->rate;
  const double g = 0.99098 * gc[0] * t->tan;
  if (rests) {
    const double n0 = prd_buffer(0.0);
    for (int i = 0; i < 5; ++i) b[i] = 0.0;
    s[0] = -gc[0] * cir_bent(0.001) / last;
    for (int i = 1; i < 4; ++i) s[i] = -gc[i] * n0;
    s[4] = 0.0;
    s[5] = big * n0;
    s[6] = big * n0 / level;
  }
  const double u = cir_limit(in / most, -6.0, 6.0), u2 = u * u;
  const double bent = u * (1.0 + u2 * (0.09713866643739 + u2 * 0.00051875611027937)) /
                      (1.0 + u2 * (0.42983478384644 + u2 * 0.0112204839857536));
  const double j = (k4 + 1.0) * level * most * bent;
  const double vin = line_on(cir_coupled(big, s[4]), j);
  const line out = cir_coupled(big, s[5]);
  double y = 0.0, stage_in[4] = {0.0}, vo = 0.0, end = 0.0;
  for (int pass = 0; pass < 2; ++pass) {
    const double z0 = last * b[4] + 0.001, slope = cir_short(z0);
    const line first = line_of(cir_bent(z0) / last - slope * b[4], slope);
    line stage[4], buffer[4], all = {0.0, 1.0};
    for (int i = 0; i < 4; ++i) {
      const double z = (double)(float)(offsets[i] - scale * b[i]);
      const double by = g * (1.0 + 0.104476735 * z * z + 0.04944041 * z * z * fabs(z));
      stage[i] = line_of(s[i] / (gc[i] + by), gc[i] / (gc[i] + by));
      buffer[i] = prd_buffer_line(b[i]);
      all = line_at(buffer[i], line_at(stage[i], all));
    }
    const line returned = line_at(out, all);
    y = cir_limit(line_meets(line_at(first, line_plus(line_by(returned, -1.03 * k4), vin))),
                  -1.0 / last, 1.0 / last);
    end = y;
    for (int i = 0; i < 4; ++i) {
      stage_in[i] = end;
      b[i] = cir_limit(line_on(stage[i], end), -2.0 * most, 2.0 * most);
      end = line_on(buffer[i], b[i]);
    }
    vo = line_on(out, end);
    b[4] = vin - 1.03 * k4 * vo;
  }
  for (int i = 0; i < 4; ++i) cir_store(&s[i], gc[i], b[i] - stage_in[i]);
  cir_store(&s[4], big, j - vin);
  cir_store(&s[5], big, end - vo);
  return cir_block(&s[6], big, prd_buffer(b[shape->steep ? 3 : 1]) / level);
}

/* ---- the filter ---- */

double fx_circuit_run(const fx_circuit_shape* shape, fx_circuit* c, double x, float hz, float r) {
  const setting t = cir_setting(shape, hz, r);
  const int rests = !c->runs;
  c->runs = 1;
  if (shape->kind == FX_CIRCUIT_PRD) {
    return shape->pass == FX_PASS_HIGH ? cir_prd_high(shape, &c->section[0], &t, x, rests)
                                       : cir_prd(shape, &c->section[0], &t, x, rests);
  }
  for (int k = 0; k < (shape->steep ? 2 : 1); ++k) {
    const double q = k == 0 ? t.q : t.q * 0.5;
    fx_circuit_section* at = &c->section[k];
    x = shape->kind == FX_CIRCUIT_MS2   ? cir_ms2(shape, at, &t, q, x, rests)
        : shape->kind == FX_CIRCUIT_OSR ? cir_osr(shape, at, &t, q, x, rests)
                                        : cir_smp(shape, at, &t, q, x, rests);
  }
  return x;
}
