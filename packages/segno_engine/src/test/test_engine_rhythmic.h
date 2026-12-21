/* The chains' musical time and the beat-locked kinds: the Looper X's
 * Pumper, Slicer and LPF, which match the pedal's (SEG-123). Included by
 * test_engine_core.c after the rack-path tests and the lo-fi tests, whose
 * helpers (dyn_state, dyn_free, fxd_state) it reuses.
 *
 * The RH_REF_* tables are reference renders of the three, made outside the
 * repo from processing that scores -110 to -117 dB against the pedal's
 * captures, with the transport these tests give the kinds: 48 kHz, beat 0
 * at frame 0, every RH_REF_STRIDE-th frame from frame RH_REF_STRIDE - 1. */

#include "engine_fx_lx_vf.h" /* le_lx_vf (test_lpf_lfo_starts_on_the_beat) */

#define RH_SR 48000
#define RH_REF_N 128
#define RH_REF_STRIDE 557

/* [bpm] in 4/4 with beat 0 at clock 0. */
static le_fx_tempo rh_tempo_at(double bpm, int sr) {
  le_fx_tempo t;
  memset(&t, 0, sizeof(t));
  t.qpf = (float)(bpm / 60.0 / (double)sr);
  t.num = 4;
  t.den = 4;
  return t;
}

static le_fx_tempo rh_tempo(double bpm) { return rh_tempo_at(bpm, RH_SR); }

/* The references' noise: uniform, [amp] peak to peak, from [*s]. */
static float rh_noise(uint32_t* s, float amp) {
  *s = *s * 1664525u + 1013904223u;
  return ((float)(*s >> 8) / 16777216.0f - 0.5f) * amp;
}

/* A one-slot [type] state at [sr] on [tempo], clocked as a render is. */
static le_fx_state* rh_state(int32_t type, const le_fx_tempo* tempo, int sr) {
  le_fx_state* fx = fxd_state(type, sr);
  fx->tempo = tempo;
  fx->clocked = 1;
  return fx;
}

/* A one-slot Pumper state on [tempo], seeded at [p] as a render's is. */
static le_fx_state* rh_pumper(const le_fx_tempo* tempo, const float* p) {
  le_fx_state* fx = rh_state(LE_FX_PUMPER, tempo, RH_SR);
  le_fx_pumper_seed_settled(fx, 0, p, RH_SR);
  return fx;
}

/* Runs [n] frames of [in] (NULL: a constant 1; both channels, the right
 * inverted) through slot 0 of [fx] as [type] at [p] and [sr], from clock
 * [from]; the left output into [out]. Checks the right is the left
 * inverted. */
static void rh_run_at(le_fx_state* fx, int32_t type, const float* p, int sr,
                      const float* in, float* out, int n, uint32_t from) {
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int s = 0; s < LE_FX_MAX; ++s) types[s] = LE_FX_NONE;
  types[0] = type;
  memset(params[0], 0, sizeof(params[0]));
  memcpy(params[0], p, sizeof(float) * (size_t)le_fx_param_count(type));
  for (int i = 0; i < n; ++i) {
    fx->clock = from + (uint32_t)i;
    float l = in != NULL ? in[i] : 1.0f;
    float r = -l;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
    CHECK(r == -l);
    out[i] = l;
  }
}

/* The Pumper's gain on a constant 1 for [n] frames from clock 0. */
static void rh_pump_run(le_fx_state* fx, const float* p, float* gain, int n) {
  rh_run_at(fx, LE_FX_PUMPER, p, RH_SR, NULL, gain, n, 0);
}

/* The setting of rate position [pos] (of 11). */
static float rh_rate(int pos) { return (float)pos / 10.0f; }

/* The residual of [y] against reference [ref], in dB under the reference,
 * at the frames the references sample. */
static double rh_ref_db(const float* y, const float* ref) {
  double e = 0.0;
  double s = 0.0;
  for (int k = 0; k < RH_REF_N; ++k) {
    const double d = (double)y[(k + 1) * RH_REF_STRIDE - 1] - (double)ref[k];
    e += d * d;
    s += (double)ref[k] * ref[k];
  }
  return e > 0.0 ? 10.0 * log10(e / s) : -300.0;
}

/* rate position, depth, BPM: 1/8 70 % 120; 1/4 100 % 97 (the gain on a constant
 * 1) */
static const float RH_REF_PUMP_A[128] = {
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 0.101024941, 0.103960797, 0.111524433,
    0.122601554, 0.138484135, 0.160757869, 0.191259414, 0.231981635, 0.28488028,
    0.351544917, 0.432803214, 0.528108835, 0.634865046, 0.747653961, 0.857394218,
    0.950039864, 1, 1, 1, 1, 1,
    1, 0.100951515, 0.107044637, 0.116068557, 0.12915951, 0.147743806,
    0.173529088, 0.208440304, 0.254484296, 0.313497454, 0.386781871, 0.474622428,
    0.575623691, 0.686001062, 0.798783183, 0.902855992, 0.980832934, 1,
    1, 1, 1, 1, 0.115917198, 0.103427611,
    0.110734344, 0.121455193, 0.136856392, 0.158497408, 0.188195795, 0.227937043,
    0.279690892, 0.345098406, 0.425071865, 0.519212186, 0.625130534, 0.737692595,
    0.848180056, 0.943074226, 0.999035597, 1, 1, 1,
    1, 1, 0.100524724, 0.106405467, 0.115130566, 0.127810895,
    0.145846754, 0.170923099, 0.204949707, 0.249936819, 0.307748079, 0.379747719,
    0.466333389, 0.566287398, 0.676067233, 0.789016366, 0.89443326, 0.975680709,
    1, 1, 1, 1, 1, 0.150925606,
    0.102913663, 0.109971151, 0.120344847, 0.135275513, 0.156297132, 0.185209185,
    0.223987103, 0.274612188, 0.338767231, 0.417450458, 0.510405183, 0.615448236,
    0.727717996, 0.838846803, 0.935819626, 0.996910334, 1, 1,
    1, 1};
static const float RH_REF_PUMP_B[128] = {
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 0.0342051908,
    0.011721544, 0.0146620404, 0.0182614475, 0.0226454623, 0.0279588513, 0.0343646407,
    0.0420459658, 0.0512064546, 0.0620674454, 0.0748712048, 0.0898766741, 0.107354425,
    0.127581686, 0.15083611, 0.177386358, 0.207481116, 0.241348863, 0.279151142,
    0.320980787, 0.366846949, 0.416647971, 0.470146924, 0.52694571, 0.586458325,
    0.647883892, 0.710176528, 0.772014737, 0.831761241, 0.887400389, 0.936413407,
    0.97543931, 0.998714328, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 0.150671437, 0.0109381983,
    0.0137000093, 0.0170858782, 0.0212161019, 0.0262293164, 0.0322831422, 0.0395543538,
    0.0482405983, 0.0585582368, 0.070742324, 0.0850477368, 0.101741582, 0.121099792,
    0.143400863, 0.168917909, 0.197906554, 0.230601043, 0.267190009, 0.307784647,
    0.352423579, 0.401041955};
/* pattern, step, mix, BPM on noise (rh_noise from 12345): AABB 1/16 100 % 120;
 * <<<< 1/8 75 % 120; ABcccc 1/16T 50 % 132 */
static const float RH_REF_SLICE_A[128] = {
    0.0148492381, -0.127322018, 0.217108011, -0.0618933067, 0.0227995962, -0.0475157499,
    -0.106338926, -0.0886594504, 0.0470707417, 0.0745623782, -0.0701566637, 0.174340338,
    0.0770369098, -0.0222663581, -0.164580762, -0.120780371, 0.082423836, 0.00477297604,
    0.198080361, 0.0151510313, -0.114042662, -0.162085503, -0.0683733225, -0.17418015,
    -0.10711804, -0.0271885097, -0.208747655, -0.0810871273, 0.0642608404, -0.126987427,
    0.175653934, 0.0207793564, -0.0810719728, 0.137043625, 0.177737519, 0.205378056,
    0.159675241, 0.0907173529, 0.0422814488, 0.231758207, -0.0895443261, -0.0864909515,
    -0.000476337969, 0.00365766883, -0.0861293972, 0.0256512836, 0.019644931, -0.096785374,
    0.0126614273, 0.0184888169, 0.0369210169, 0.0491551161, -0.150043041, 0.0998054445,
    -0.16509831, -0.0440264791, 0.148927748, 0.0392626598, -0.0545059294, -0.090743117,
    -0.190356225, 0.159188837, -0.0848718807, 0.0993515328, -0.0741682574, 0.130630508,
    -0.111236803, -0.0117858797, 0.00367426127, 0.168271244, 0.146311134, -0.0161251798,
    0.0277119949, -0.124935493, 0.0990172476, 0.116844222, 0.203903377, -0.00306072086,
    -0.179181278, -0.0270731002, -0.10403055, 0.0782295763, 0.0723932385, -0.0214743987,
    -0.092940107, -0.111745156, -0.11054121, -0.0920700356, -0.202445522, -0.0914315209,
    0.132558078, 0.0618142486, -0.0462956354, 0.0756784827, 0.00959852338, -0.0654259101,
    0.145772919, 0.0752167627, -0.0805513337, -0.0524607301, -0.0954015031, -0.146896258,
    0.185772955, 0.0242240876, 0.100808956, -0.164270386, 0.0696711838, -0.022099629,
    -0.0263624713, -0.0608511791, 0.133814305, 0.00380074978, -0.108369961, -0.0343773365,
    0.220988303, -0.130966842, -0.165125728, -0.135033011, 0.102947854, -0.226664931,
    0.022040315, -0.0935085267, -0.0961166173, 0.0757855326, -0.0745533332, -0.0995720103,
    0.027273789, -0.0188447684};
static const float RH_REF_SLICE_B[128] = {
    -0.0228793751, -0.0999377742, 0.0961581171, -0.0355994105, 0.0244780406, -0.0552806333,
    -0.0724855214, -0.0840481669, 0.0146338698, 0.0488029048, 0.00113406405, -0.01453715,
    -0.0901630446, 0.0382766761, 0.0270440727, 0.0790715963, 0.0674628615, -0.049074091,
    0.0971871465, -0.0344227105, 0.0500399843, -0.116212443, 0.101611748, -0.209878683,
    -0.094260931, 0.121293366, -0.215910524, 0.0363467261, -0.107355759, -0.201513872,
    0.22715345, 0.00334230345, 0.185784727, 0.254087031, -0.201026455, -0.192440122,
    -0.0100743547, 0.208747849, -0.125206426, -0.12290597, -0.261778742, 0.0731018037,
    -0.0495083816, 0.0453504473, -0.0140397996, -0.110821024, -0.0422406271, -0.095801428,
    0.135048747, 0.114139766, 0.0382232442, -0.127908826, 0.0310724452, -0.0322669595,
    0.0699759945, 0.0821308345, -0.0931028202, -0.143664002, -0.0173355229, 0.117913984,
    0.0572364293, -0.0295491554, 0.103342429, -0.149164364, 0.0787187889, 0.0831025317,
    0.0502086841, 0.180568695, 0.136987001, 0.145341322, 0.0509439223, -0.107106797,
    0.166801736, 0.119080432, 0.225632757, -0.125229537, 0.0393957272, 0.102753945,
    0.131668702, 0.0884390473, -0.149486527, -0.0772869959, 0.0201324821, 0.00251871347,
    0.201568991, -0.151042148, 0.0670673996, -0.159938812, -0.0609725825, -0.0487882458,
    0.156601429, -0.0204909593, 0.0383985974, 0.183306187, -0.0177029707, 0.0154486001,
    0.215979248, 0.0953352451, -0.0160564892, -0.0682832599, 0.0878521428, -0.0489263609,
    -0.132425591, 0.240755439, -0.0784604624, 0.0304321833, 0.253180325, -0.0139651392,
    -0.145662233, 0.193959028, -0.0564680025, -0.0557336807, -0.0645816177, -0.0435641482,
    0.0933363065, -0.0728894919, -0.194533706, -0.141880274, -0.0108028501, 0.0761087388,
    -0.0818008333, 0.0679049566, -0.078802973, 0.0288150404, 0.0327157006, -0.142743915,
    -0.215038836, 0.0517996177};
static const float RH_REF_SLICE_C[128] = {
    -0.0280848574, -0.266813397, 0.327673495, -0.107447542, 0.0590620525, -0.130403608,
    -0.204015076, -0.21057716, 0.0603896901, 0.139583915, -0.0295363851, -0.0485336483,
    -0.259674042, 0.0798100084, 0.118969075, 0.244801298, 0.238007471, -0.116856039,
    0.332544267, -0.0281784721, 0.067860879, -0.114692405, -0.0263196118, 0.0491655469,
    -0.122722253, -0.178372532, -0.0843726546, -0.178607196, -0.139093339, -0.296375155,
    0.225485533, -0.0965045989, 0.27918005, 0.0952951312, -0.126323462, -0.0757962242,
    -0.299281359, 0.186592102, -0.167066187, -0.061857909, -0.188433617, 0.343443274,
    -0.175132796, -0.0143736005, -0.200760037, 0.021256445, 0.0255286731, -0.195452213,
    0.0248288512, 0.0806285143, 0.0904296637, 0.0921673626, -0.209892243, 0.297376037,
    0.000748543069, 0.0479136966, -0.263641864, 0.0548333488, -0.0776100606, -0.023639828,
    -0.052759707, -0.219204247, 0.00606447458, 0.197323769, 0.0332144201, 0.0437995344,
    -0.152933955, 0.154639915, -0.0789221674, 0.0869336724, 0.193799496, -0.0642057583,
    0.118485831, 0.0392567888, -0.0646005943, -0.102850541, 0.0345134512, 0.0992529616,
    0.0973692089, 0.0774510354, 0.179946512, 0.245627224, -0.183545619, -0.231681034,
    0.0865641758, -0.0166018456, -0.166289255, -0.184651151, -0.306181669, -0.216397181,
    0.18128711, 0.134259179, -0.0744221285, 0.145252943, 0.0429690108, -0.0655451715,
    0.242926478, -0.104456253, -0.221423566, -0.0731883794, -0.119259253, -0.0208548848,
    -0.113524258, 0.147608817, -0.089318186, 0.0459460989, 0.15686661, 0.158244073,
    -0.0971897393, -0.0298131388, 0.027889207, -0.00532304496, -0.0611787364, -0.0545811206,
    0.168879643, -0.03508389, -0.133130327, -0.256595492, 0.354708552, 0.243790135,
    0.0339371525, 0.144319028, -0.173702776, -0.0836112797, -0.0787447318, 0.0830270723,
    -0.130206138, 0.237105742};
/* The three fades of AABB: 1 and 2 at 1/16 and 100 %, 3 at 1/8 and 75 %, 120
 * BPM. */
static const float RH_REF_SLICE_D[128] = {
    0.0148492381, -0.127322018, 0.217108011, -0.0618933067, 0.0227995962, -0.0415762812,
    -0.0930465609, -0.0775770172, 0.0411868989, 0.0652420819, -0.0543937422, 0.130755246,
    0.0577776805, -0.0166997686, -0.123435572, -0.0905852765, 0.0515148975, 0.00298311003,
    0.123800226, 0.00946939457, -0.0712766647, -0.0810427517, -0.0341866612, -0.087090075,
    -0.0535590202, -0.0135942549, -0.0990735963, -0.0304076727, 0.0240978152, -0.0476202853,
    0.0658702254, 0.00779225864, -0.0202679932, 0.0342609063, 0.0444343798, 0.0513445139,
    0.0399188101, 0.0128752608, 0.00528518111, 0.0289697759, -0.0111930408, -0.0108113689,
    -5.95422462e-05, 0.00365766883, -0.0861293972, 0.0256512836, 0.019644931, -0.096785374,
    0.0110787489, 0.0161777139, 0.0323058888, 0.0430107266, -0.131287664, 0.0881760791,
    -0.123823732, -0.0330198593, 0.111695811, 0.0294469949, -0.040879447, -0.0567144491,
    -0.118972644, 0.0994930267, -0.0530449264, 0.062094707, -0.0370841287, 0.065315254,
    -0.0556184016, -0.00589293987, 0.00183713064, 0.0841356218, 0.0548666753, -0.00604694244,
    0.0103919981, -0.046850808, 0.037131466, 0.0292110555, 0.0509758443, -0.000765180215,
    -0.0447953194, -0.00676827505, -0.0180834346, 0.00977869704, 0.00904915482, -0.00268429983,
    -0.0116175134, -0.0139681445, -0.11054121, -0.0920700356, -0.202445522, -0.0914315209,
    0.132558078, 0.0540874675, -0.04050868, 0.0662186742, 0.00839870796, -0.0572476722,
    0.127835155, 0.0564125702, -0.0604135022, -0.0393455476, -0.0715511292, -0.110172197,
    0.116108097, 0.0151400547, 0.0630055964, -0.102668993, 0.0435444899, -0.01214083,
    -0.0131812356, -0.0304255895, 0.0669071525, 0.00190037489, -0.0541849807, -0.0128915012,
    0.0828706175, -0.0491125658, -0.0619221479, -0.0506373793, 0.0257369634, -0.0566662326,
    0.00551007874, -0.0233771317, -0.0240291543, 0.0155912936, -0.00931916665, -0.0124465013,
    0.00340922363, -0.00235559605};
static const float RH_REF_SLICE_E[128] = {
    0.0148492381, -0.127322018, 0.217108011, -0.0618933067, 0.0227995962, -0.0445460156,
    -0.0996927395, -0.0831182376, 0.0441288203, 0.0699022263, -0.0622752011, 0.152547792,
    0.0674072951, -0.0194830634, -0.14400816, -0.105682828, 0.0669693649, 0.00387804303,
    0.160940289, 0.0123102125, -0.0926596597, -0.121564128, -0.0512799919, -0.130635113,
    -0.0803385302, -0.0203913823, -0.153910622, -0.055747401, 0.0441793278, -0.0873038545,
    0.12076208, 0.0142858075, -0.050669983, 0.085652262, 0.111085951, 0.128361285,
    0.0997970253, 0.0517963059, 0.023783315, 0.130363986, -0.0503686816, -0.0486511588,
    -0.000267940108, 0.00182883441, -0.0430646986, 0.0128256418, 0.00982246548, -0.048392687,
    0.00553937443, 0.00808885694, 0.0161529444, 0.0215053633, -0.0656438321, 0.0440880395,
    -0.0619118661, -0.0165099297, 0.0558479056, 0.0147234974, -0.0204397235, -0.0283572245,
    -0.0594863221, 0.0497465134, -0.0265224632, 0.0310473535, -0.0185420644, 0.032657627,
    -0.0278092008, -0.00294646993, 0.000918565318, 0.0420678109, 0.0274333376, -0.00302347122,
    0.00519599905, -0.023425404, 0.018565733, 0.0146055277, 0.0254879221, -0.000382590108,
    -0.0223976597, -0.00338413753, -0.00904171728, 0.00488934852, 0.00452457741, -0.00134214992,
    -0.00580875669, -0.00698407227, -0.11054121, -0.0920700356, -0.202445522, -0.0914315209,
    0.132558078, 0.057950858, -0.0434021577, 0.0709485784, 0.00899861567, -0.0613367893,
    0.136804044, 0.0658146665, -0.0704824179, -0.0459031388, -0.0834763125, -0.128534228,
    0.150940523, 0.0196820721, 0.0819072798, -0.133469686, 0.056607835, -0.0171202309,
    -0.0197718535, -0.0456383824, 0.100360729, 0.00285056233, -0.0812774748, -0.0236344188,
    0.151929453, -0.0900397003, -0.113523938, -0.0928351954, 0.0643424094, -0.141665578,
    0.0137751969, -0.058442831, -0.060072884, 0.0456884131, -0.0419362485, -0.0560092553,
    0.0153415063, -0.0106001822};
static const float RH_REF_SLICE_F[128] = {
    -0.00895821489, -0.219302177, 0.299696863, -0.0936243832, 0.0458526611, -0.0998266488,
    -0.172178268, -0.167166412, 0.0587626919, 0.118705131, -0.0349629596, -0.0403636731,
    -0.205125809, 0.053800106, 0.106458858, 0.198563784, 0.201290667, -0.084871456,
    0.278681517, -0.0946980938, 0.163725138, -0.0444716066, 0.0304303579, 0.00164529681,
    -0.0762919039, -0.0574413314, -0.0728635043, -0.0597521737, -0.0462036058, -0.0315180086,
    0.0358933024, 0.0234174673, -0.00937003642, 0.0806408748, 0.032021977, -0.123505786,
    -0.172364503, 0.159115285, -0.0154543938, -0.0671311468, -0.0421958156, 0.0231010914,
    -0.135735005, -0.0078416653, -0.129894853, 0.0162072033, 0.0178077705, -0.128380373,
    0.0163629279, 0.0497777387, 0.0582311004, 0.0610607564, -0.14470914, 0.191567987,
    -0.000190427527, 0.0291840602, -0.158997893, 0.0323847681, -0.0860650688, -0.0159509927,
    0.0576950014, -0.0833483785, -0.0799708515, 0.0620522499, 0.099989742, 0.161327332,
    -0.170783594, 0.193079233, -0.112259284, 0.247182772, 0.247637361, -0.0185115449,
    0.0272718407, -0.0180923864, 0.10986837, -0.0560977198, 0.0721908063, 0.00585769676,
    0.014527373, 0.0574090593, 0.0782287866, 0.0622311421, -0.073157385, -0.0902606472,
    0.0468967222, 0.00651398487, -0.0486402884, -0.0674325302, -0.0900360495, -0.0862303972,
    0.047756657, 0.0512741208, -0.0231585689, 0.0516215451, 0.0208659023, -0.00961084664,
    0.0715878531, -0.0437338129, -0.115397274, -0.0173973478, -0.111506701, 0.00668500923,
    -0.0982200205, 0.157425076, -0.157799318, 0.0967792273, 0.0619411469, 0.130440563,
    0.028222546, -0.0397569612, -0.00324815512, -0.0852916539, -0.028708268, -0.074322775,
    0.146227449, -0.0798230767, -0.184793815, -0.0823250264, 0.0343963355, 0.0959944502,
    0.0588781983, 0.00321013853, -0.045673009, 0.0348582938, -0.120916486, 0.00458971411,
    -0.132179856, 0.0831424743};
/* cutoff, resonance, LFO depth, LFO rate position, BPM on noise (rh_noise from
 * 777): 0.5033 0.502 0.5 6 120; 0.3 0.95 0 9 120, 0.1 s of noise then silence;
 * 0.7 0.2 1 15 140 */
static const float RH_REF_LPF_A[128] = {
    0.00444586016, -0.0316948667, -0.0311891176, -0.0198646486, 0.0494841039, 0.0851104483,
    -0.0818034038, -0.0576102547, -0.0266749598, 0.0287739206, 0.140123665, 0.0476000123,
    -0.0134770684, 0.0575097129, -0.00434107333, -0.0479230396, -0.0459907763, -0.0183671694,
    0.0861636326, 0.0469058119, 0.0366376638, -0.0363342464, -0.0918131769, 0.0792723894,
    0.0189982895, 0.0590571873, 0.0417355187, -0.021007508, 0.0822005197, -0.0604128987,
    0.0561264642, -0.0214722771, 0.0100712413, -0.000385167077, 0.031926468, 0.00774132274,
    0.0399791747, -0.0293412618, -0.0142002534, -0.0414856821, 0.0107845394, 0.00404850394,
    -0.00347583485, 0.0138617028, 0.030646041, 0.00602138415, -0.0587559119, 0.0229107067,
    -0.0179329589, -0.0195839405, -0.0110979918, 0.00103063881, -0.0303622577, 0.000216175802,
    0.00769436359, -0.0142487716, -0.004982193, 0.00946348719, 0.0290121753, -0.00482500624,
    -0.0327504873, -0.00302875228, 0.00772873871, -0.0134828463, -0.0174072031, 0.0167376716,
    0.0220788997, -0.00940649211, -0.0020566117, -0.00402198359, -0.0405024588, -0.000735653564,
    -0.00636801124, -0.0199083462, -0.0135548059, -0.0207444914, -0.0119435471, 0.00638233684,
    0.010223845, 0.0170107652, 0.00752519164, 0.0290476233, 0.00625534542, 0.015038874,
    -0.0160368439, 0.0101521881, 0.0396560431, 0.0763478354, -0.0374748074, 0.0232548658,
    -0.0308017544, 0.0611885712, 0.0299814381, 0.0114208031, 0.0527446195, -0.0282951221,
    -0.0530398265, -0.109203838, 0.0073472131, -0.0309473425, -0.0265533477, 0.0524264909,
    0.0260584392, -0.0850075185, -0.0271275472, 0.0322782993, 0.027002465, -0.102799326,
    0.021395389, -0.0122766588, 0.0363297649, 0.0101415915, 0.0172265507, 0.0149560962,
    0.0670816004, 0.031609986, -0.178233728, -0.00551873725, 0.0816383511, -0.0343320929,
    -0.00701516494, -0.0154116843, 0.122422561, 0.000529349549, 0.00810976513, 0.0191415958,
    0.0193832256, -0.0341746919};
static const float RH_REF_LPF_B[128] = {
    -0.063595593, 0.00107507035, -0.0166624933, -0.0258950628, -0.00301193818, 0.00371666253,
    0.0163194537, -0.0104253059, -0.0224642046, -0.0205519162, -0.00865899213, 0.00972170383,
    0.019950347, 0.0131510263, -0.0055103777, -0.0201382805, -0.0174625572, 0.000662465347,
    0.0186898094, 0.02106959, 0.00513891922, -0.0160758812, -0.0238998551, -0.0108107962,
    0.0120715089, 0.0250841137, 0.0167562217, -0.00668032654, -0.0252600368, -0.0220392663,
    0.000700735487, 0.0233366936, 0.0264082681, 0.00653305277, -0.0200743936, -0.0298808385,
    -0.0134238228, 0.0151285371, 0.0312077347, 0.020728875, -0.00848386437, -0.0314799435,
    -0.0271254573, 0.00129710417, 0.0290715359, 0.032401152, 0.00753854029, -0.0252206586,
    -0.0366853438, -0.0157112814, 0.0193367898, 0.0382540487, 0.0245592799, -0.0114513878,
    -0.0388392694, -0.0321679451, 0.00310503598, 0.0360465609, 0.0385406278, 0.00738014374,
    -0.0318671204, -0.0438412279, -0.0167713426, 0.0251956675, 0.0458689183, 0.0272988938,
    -0.0163290258, -0.0471356288, -0.03612829, 0.00703286938, 0.0442269444, 0.0438576937,
    0.00493507273, -0.0402504653, -0.0503751487, -0.0153248226, 0.0331141651, 0.053251408,
    0.0275752563, -0.0238626655, -0.0556877293, -0.0375014693, 0.0139706535, 0.0531373173,
    0.046916455, -0.0009901952, -0.050142955, -0.0547629334, -0.0100579998, 0.0430222787,
    0.0590699837, 0.023897849, -0.034318015, -0.0631456301, -0.0346678123, 0.0242562462,
    0.0616454408, 0.0460857898, -0.0110880928, -0.060487058, -0.0552032292, -0.000258707441,
    0.0540083572, 0.0616466589, 0.0152471401, -0.0469700247, -0.0676194653, -0.0265550092,
    0.0371961296, 0.0680486858, 0.0400815532, -0.0249763597, -0.0693788379, -0.0502388999,
    0.0136388773, 0.0643419027, 0.0594412014, 0.00163634401, -0.0599969476, -0.0672430322,
    -0.0132215004, 0.051068671, 0.0705385059, 0.0284977946, -0.0410568267, -0.0745868236,
    -0.039391607, 0.030040184};
static const float RH_REF_LPF_C[128] = {
    -0.147289306, -0.209767759, -0.00852975994, -0.178005382, -0.000341335312, 0.0181090944,
    -0.00905373506, 0.00420644507, -0.0349806845, 0.136348173, -0.247299001, -0.0589731671,
    0.0170174353, 0.0221943408, -0.0095891105, 0.00394751132, -0.00399552193, 0.00787482783,
    -0.0256438777, -0.0536520146, -0.234581038, -0.0899604857, 0.0829071924, 0.00262756366,
    -0.011830776, 0.00706338882, -0.0138503537, 0.0451458544, -0.124015786, -0.197265849,
    0.197850078, 0.0506072976, -0.043873664, -0.00466506556, 0.0073648924, -0.00201188028,
    0.0105568618, -0.00113537535, 0.00761381863, -0.267739266, 0.00741242245, 0.0149092916,
    -0.00515639782, 0.00638295757, 0.0025269324, 0.019380141, -0.237150788, -0.0241172239,
    0.00339771481, 0.124402151, 0.0225850977, 0.00197332911, 0.0102056991, -0.00839069672,
    0.00811692514, 0.10699825, -0.139960453, -0.0377665646, 0.0142224655, -0.00904196315,
    -0.0216757394, -0.0103732832, 0.00149547216, 0.000967305154, -0.073709406, -0.245468393,
    0.253432512, 0.144141003, -0.0117819505, 0.00679558981, 0.021211708, -0.00873972848,
    -0.0130196251, 0.0303552561, -0.123790771, 0.075224787, 0.0591950864, -0.0219292194,
    -0.010673671, 0.00193416886, -0.00818618946, 0.0056624189, -0.006018457, -0.148592919,
    -0.0470744707, 0.0797547325, -0.119006693, 0.0639595017, -0.00569424499, 0.00486870296,
    -0.00634813868, 0.00278912298, -0.0439708345, -0.141224623, 0.0250132792, 0.140370637,
    -0.0424566902, -0.0078210216, 0.0134298038, 0.0012860056, -0.0173450671, -0.0117644202,
    0.137461066, 0.177787229, -0.190366283, 0.0173575208, 0.00246084528, -0.00709112035,
    -0.000721971504, -0.00590568408, -0.0205761287, -0.0655631572, -0.0999957994, -0.132392079,
    0.0127062043, 0.0148908738, 0.000279566273, 0.000464150682, -0.000432972796, 0.0170762092,
    -0.144612774, -0.101127416, -0.0942408592, -0.0968260989, 0.00837849267, -0.00931898039,
    0.0037388131, -0.00189302489};

/* ---- The reference renders ---- */

/* The Pumper matches the Looper X's: its gain on a constant 1 is the
 * reference's to the float floor (1/8 at 70 % and 120 BPM; 1/4 at 100 % and
 * 97 BPM, two ducks in its 1.5 s), on both channels. */
static void test_pumper_matches_the_reference(void) {
  printf("test_pumper_matches_the_reference\n");
  static const struct {
    int pos;
    float depth;
    double bpm;
    const float* ref;
  } c[2] = {{5, 0.7f, 120.0, RH_REF_PUMP_A}, {3, 1.0f, 97.0, RH_REF_PUMP_B}};
  const int n = RH_REF_N * RH_REF_STRIDE;
  float* g = (float*)malloc(sizeof(float) * (size_t)n);
  for (int k = 0; k < 2; ++k) {
    const le_fx_tempo t = rh_tempo(c[k].bpm);
    const float p[LE_FX_PARAMS] = {rh_rate(c[k].pos), c[k].depth};
    le_fx_state* fx = rh_state(LE_FX_PUMPER, &t, RH_SR);
    rh_pump_run(fx, p, g, n);
    const double db = rh_ref_db(g, c[k].ref);
    printf("  rate %d, depth %.0f %%, %.0f BPM: %.1f dB off the reference\n",
           c[k].pos, 100.0 * c[k].depth, c[k].bpm, db);
    CHECK(db <= -90.0);
    dyn_free(fx);
  }
  free(g);
}

/* The Slicer matches the Looper X's: on noise its output is the reference's to
 * the float floor (AABB at 1/16 and 100 %, 120 BPM; <<<< at 1/8 and 75 %, 120
 * BPM; ABcccc at 1/16T and 50 %, 132 BPM; the three fades of AABB), on both
 * channels. */
static void test_slicer_matches_the_reference(void) {
  printf("test_slicer_matches_the_reference\n");
  static const struct {
    int patt, step;
    float mix;
    double bpm;
    const float* ref;
  } c[6] = {{0, 4, 1.0f, 120.0, RH_REF_SLICE_A},
            {16, 2, 0.75f, 120.0, RH_REF_SLICE_B},
            {7, 5, 0.5f, 132.0, RH_REF_SLICE_C},
            {17, 4, 1.0f, 120.0, RH_REF_SLICE_D},
            {18, 4, 1.0f, 120.0, RH_REF_SLICE_E},
            {19, 2, 0.75f, 120.0, RH_REF_SLICE_F}};
  const int n = RH_REF_N * RH_REF_STRIDE;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  for (int k = 0; k < 6; ++k) {
    uint32_t s = 12345u;
    for (int i = 0; i < n; ++i) in[i] = rh_noise(&s, 0.5f);
    const le_fx_tempo t = rh_tempo(c[k].bpm);
    const float p[LE_FX_PARAMS] = {(float)c[k].patt / 19.0f, (float)c[k].step / 8.0f,
                        c[k].mix};
    le_fx_state* fx = rh_state(LE_FX_SLICER, &t, RH_SR);
    rh_run_at(fx, LE_FX_SLICER, p, RH_SR, in, y, n, 0);
    const double db = rh_ref_db(y, c[k].ref);
    printf("  pattern %d, step %d, mix %.0f %%, %.0f BPM: %.1f dB off the "
           "reference\n",
           c[k].patt, c[k].step, 100.0 * c[k].mix, c[k].bpm, db);
    CHECK(db <= -90.0);
    dyn_free(fx);
  }
  free(in);
  free(y);
}

/* The LPF matches the Looper X's: on noise its output is the reference's
 * to the float floor, its LFO swept at a half note (the
 * cutoff and resonance the pedal's s17rhy captures were made at), ringing
 * on after a burst at 95 % resonance, and swept at a sixteenth at 140 BPM.
 * Both channels alike. */
static void test_lpf_matches_the_reference(void) {
  printf("test_lpf_matches_the_reference\n");
  static const struct {
    float cutoff, res, depth;
    int rate;
    double bpm;
    int burst;
    const float* ref;
  } c[3] = {{0.5033f, 0.502f, 0.5f, 6, 120.0, 0, RH_REF_LPF_A},
            {0.3f, 0.95f, 0.0f, 9, 120.0, 1, RH_REF_LPF_B},
            {0.7f, 0.2f, 1.0f, 15, 140.0, 0, RH_REF_LPF_C}};
  const int n = RH_REF_N * RH_REF_STRIDE;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  float* yr = (float*)malloc(sizeof(float) * (size_t)n);
  for (int k = 0; k < 3; ++k) {
    uint32_t s = 777u;
    for (int i = 0; i < n; ++i) {
      in[i] = c[k].burst && i >= RH_SR / 10 ? 0.0f : rh_noise(&s, 0.5f);
    }
    le_fx_tempo t = rh_tempo(c[k].bpm);
    const float p[LE_FX_PARAMS] = {c[k].cutoff, c[k].res, c[k].depth,
                        (float)c[k].rate / 15.0f};
    le_fx_state* fx = rh_state(LE_FX_LPF, &t, RH_SR);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_LPF, p, RH_SR, in, y, yr, n, &clock);
    const double db = rh_ref_db(y, c[k].ref);
    printf("  cutoff %.3f, resonance %.0f %%, LFO %.0f %% at %d, %.0f BPM: "
           "%.1f dB off the reference\n",
           (double)c[k].cutoff, 100.0 * c[k].res, 100.0 * c[k].depth,
           c[k].rate, c[k].bpm, db);
    CHECK(db <= -90.0);
    CHECK(memcmp(y, yr, sizeof(float) * (size_t)n) == 0);
    dyn_free(fx);
  }
  free(in);
  free(y);
  free(yr);
}

/* ---- At each rate ---- */

/* The RMS of [y] over frames [a, b). */
static double rh_rms(const float* y, int a, int b) {
  double e = 0.0;
  for (int i = a; i < b; ++i) e += (double)y[i] * y[i];
  return sqrt(e / (double)(b - a));
}

/* At 44.1, 48 and 96 kHz: none of the three adds latency; the Pumper ducks on
 * the grid (1/8 at 120 BPM: from a quarter second, every quarter second; a
 * fresh one skips the grid point it starts on) to -40 dB at 100 % (its attack's
 * floor, 0.9^43.7); the Slicer's AABB at 1/16 replays its first two steps a
 * sixteenth (an eighth of a second) late, through the kernel's quarter-frame
 * read (0.75 of one frame and 0.25 of the next: 2 dB under noise's level); and
 * the LPF's output on a 400 Hz tone, still and swept, is finite and at the
 * level it has at 48 kHz. */
static void test_rhythmic_kinds_at_each_rate(void) {
  printf("test_rhythmic_kinds_at_each_rate\n");
  static const int rates[3] = {44100, 48000, 96000};
  double lpf_rms[3][2];
  for (int ri = 0; ri < 3; ++ri) {
    const int sr = rates[ri];
    const le_fx_tempo t = rh_tempo_at(120.0, sr);
    const int n = 2 * sr;
    float* in = (float*)malloc(sizeof(float) * (size_t)n);
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    static const int32_t kinds[3] = {LE_FX_PUMPER, LE_FX_SLICER, LE_FX_LPF};
    for (int k = 0; k < 3; ++k) {
      le_fx_state* fx = rh_state(kinds[k], &t, sr);
      CHECK(added_latency(fx, 0, kinds[k], sr) == 0);
      dyn_free(fx);
    }
    /* The Pumper: where each duck starts. */
    {
      le_fx_state* fx = rh_state(LE_FX_PUMPER, &t, sr);
      const float p[LE_FX_PARAMS] = {rh_rate(5), 1.0f};
      rh_run_at(fx, LE_FX_PUMPER, p, sr, NULL, y, n, 0);
      int ducks = 0;
      float low = 1.0f;
      for (int i = 1; i < n; ++i) {
        CHECK(isfinite(y[i]));
        if (y[i] < 1.0f && y[i - 1] == 1.0f) { /* the frame after a trigger */
          ++ducks;
          const int want = ducks * sr / 4 + 1;
          if (abs(i - want) > 1) {
            printf("  %d Hz: duck %d at frame %d, the grid's %d\n", sr, ducks,
                   i, want);
          }
          CHECK(abs(i - want) <= 1);
        }
        low = fminf(low, y[i]);
      }
      printf("  %d Hz: the Pumper ducks %d times, to %.4f\n", sr, ducks,
             (double)low);
      CHECK(ducks == 7);
      CHECK(fabsf(low - 0.01f) < 0.0005f);
      dyn_free(fx);
    }
    /* The Slicer: steps 2 and 3 of each cycle (a beat of eight 1/32s) are
     * steps 0 and 1 again, a quarter beat late. */
    {
      uint32_t s = 99u;
      for (int i = 0; i < n; ++i) in[i] = rh_noise(&s, 0.5f);
      le_fx_state* fx = rh_state(LE_FX_SLICER, &t, sr);
      const float p[LE_FX_PARAMS] = {0.0f, 0.5f, 1.0f};
      rh_run_at(fx, LE_FX_SLICER, p, sr, in, y, n, 0);
      const int beat = sr / 2;
      const int lag = beat / 4; /* 44.1 kHz: 5512.5 frames, read at 5513 */
      double corr = 0.0;
      double level = 0.0;
      for (int d = 0; d < 2; ++d) {
        double xy = 0.0, xx = 0.0, yy = 0.0;
        for (int c = 1; c < 4; ++c) {
          for (int i = c * beat + lag + sr / 100;
               i < c * beat + 2 * lag - sr / 100; ++i) {
            CHECK(isfinite(y[i]));
            xy += (double)y[i] * in[i - lag - d];
            xx += (double)in[i - lag - d] * in[i - lag - d];
            yy += (double)y[i] * y[i];
          }
        }
        if (xy / sqrt(xx * yy) > corr) {
          corr = xy / sqrt(xx * yy);
          level = 10.0 * log10(yy / xx);
        }
      }
      printf("  %d Hz: the Slicer's replay against the input a 1/16 back: "
             "%.3f, %.2f dB\n",
             sr, corr, level);
      CHECK(corr > 0.9);
      CHECK(fabs(level - 10.0 * log10(0.625)) < 0.3);
      dyn_free(fx);
    }
    /* The LPF, still and swept. */
    for (int sw = 0; sw < 2; ++sw) {
      for (int i = 0; i < n; ++i) {
        in[i] = 0.25f * (float)sin(2.0 * M_PI * 400.0 * i / sr);
      }
      le_fx_state* fx = rh_state(LE_FX_LPF, &t, sr);
      const float p[LE_FX_PARAMS] = {0.5f, 0.5f, sw ? 0.75f : 0.0f,
                                     6.0f / 15.0f};
      uint32_t clock = 0;
      dyn_run(fx, LE_FX_LPF, p, sr, in, y, NULL, n, &clock);
      for (int i = 0; i < n; ++i) CHECK(isfinite(y[i]));
      lpf_rms[ri][sw] = rh_rms(y, sr / 2, n);
      dyn_free(fx);
    }
    free(in);
    free(y);
  }
  for (int ri = 0; ri < 3; ++ri) {
    for (int sw = 0; sw < 2; ++sw) {
      const double d = 20.0 * log10(lpf_rms[ri][sw] / lpf_rms[1][sw]);
      printf("  %d Hz: the LPF %s %.2f dB from 48 kHz\n", rates[ri],
             sw ? "swept" : "still", d);
      CHECK(fabs(d) < 1.0);
    }
  }
}

/* A slice from further back than the ring holds (AABB at 1/4, 40 BPM:
 * steps of 0.75 s, the replays 1.5 s back) passes the input, frame by
 * frame, while the ring and the steps run on: the live steps after it
 * start on time and play the slice, two cycles on. */
static void test_slicer_past_the_ring_passes(void) {
  printf("test_slicer_past_the_ring_passes\n");
  const le_fx_tempo t = rh_tempo(40.0);
  const int step = 3 * RH_SR / 4;
  const int n = 12 * step;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  uint32_t s = 3u;
  for (int i = 0; i < n; ++i) in[i] = rh_noise(&s, 0.5f);
  le_fx_state* fx = rh_state(LE_FX_SLICER, &t, RH_SR);
  const float p[LE_FX_PARAMS] = {0.0f, 0.0f, 1.0f};
  rh_run_at(fx, LE_FX_SLICER, p, RH_SR, in, y, n, 0);
  /* The cycle is AABB in eight steps: 0, 1, 0, 1, 4, 5, 4, 5. */
  static const int replay[4] = {2, 3, 10, 11};
  static const int live[4] = {4, 5, 8, 9};
  const int edge = RH_SR / 100; /* clear of the step's fade */
  for (int k = 0; k < 4; ++k) {
    int passed = 0;
    int same = 0;
    for (int i = replay[k] * step + edge; i < (replay[k] + 1) * step; ++i) {
      passed += y[i] == in[i];
    }
    for (int i = live[k] * step + edge; i < (live[k] + 1) * step; ++i) {
      same += y[i] == in[i];
    }
    printf("  step %d passes %d of %d frames; step %d %d\n", replay[k],
           passed, step - edge, live[k], same);
    CHECK(passed == step - edge);
    CHECK(same < (step - edge) / 100);
  }
  free(in);
  free(y);
  dyn_free(fx);
}

/* Where the Pumper's ducks start (the frame after each trigger) in [g],
 * [n] frames: their count, the first [max] in [at]. */
static int rh_ducks(const float* g, int n, int* at, int max) {
  int k = 0;
  for (int i = 1; i < n; ++i) {
    if (g[i] < 1.0f && g[i - 1] == 1.0f) {
      if (k < max) at[k] = i;
      ++k;
    }
  }
  return k;
}

/* The beat leaving its line (a loop top that is not a whole number of
 * periods: here from beat 1.6 to 0.3 at 1/4 and 120 BPM) or a tempo change
 * moves the Pumper's next duck onto the new grid at once, not a period
 * later: on the jump's line the next grid point is beat 1, 0.7 beats on;
 * after a change to 90 BPM, the beat after it at the new tempo. */
static void test_pumper_keeps_the_grid_through_a_jump(void) {
  printf("test_pumper_keeps_the_grid_through_a_jump\n");
  const float p[LE_FX_PARAMS] = {rh_rate(3), 1.0f};
  const int n = 2 * RH_SR;
  float* g = (float*)malloc(sizeof(float) * (size_t)n);
  for (int c = 0; c < 2; ++c) {
    le_fx_tempo t = rh_tempo(120.0);
    le_fx_state* fx = rh_state(LE_FX_PUMPER, &t, RH_SR);
    static int32_t types[LE_FX_MAX];
    static float params[LE_FX_MAX][LE_FX_PARAMS];
    for (int k = 0; k < LE_FX_MAX; ++k) types[k] = LE_FX_NONE;
    types[0] = LE_FX_PUMPER;
    memcpy(params[0], p, sizeof(p));
    const int at = 19200; /* beat 1.6, a block's first frame */
    int want;
    for (int i = 0; i < n; ++i) {
      if (i == at) {
        t.anchor_clock = (uint32_t)i;
        if (c == 0) {
          t.anchor_beat = 0.3;
        } else {
          t.anchor_beat = 1.6;
          t.qpf = (float)(90.0 / 60.0 / (double)RH_SR);
        }
      }
      fx->clock = (uint32_t)i;
      float l = 1.0f;
      float r = 1.0f;
      fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
      g[i] = l;
    }
    want = c == 0 ? at + (int)lround(0.7 * RH_SR / 2.0)
                  : at + (int)lround(0.4 / (double)t.qpf);
    int ducks[8];
    const int k = rh_ducks(g, n, ducks, 8);
    int first = -1;
    for (int d = 0; d < k && d < 8; ++d) {
      if (ducks[d] > at) {
        first = ducks[d];
        break;
      }
    }
    printf("  %s: the first duck after it at frame %d, the grid's %d\n",
           c == 0 ? "a jump" : "a tempo change", first, want + 1);
    CHECK(abs(first - (want + 1)) <= 1);
    dyn_free(fx);
  }
  free(g);
}

/* The Slicer's output on [in] (left; the right inverted) from clock 0 on
 * [t], the tempo changing to [bpm] at frame [at] (the beat keeps its line
 * there). */
static void rh_slice_tempo_run(const float* p, const float* in, float* out,
                               int n, int at, double bpm) {
  le_fx_tempo t = rh_tempo(120.0);
  le_fx_state* fx = rh_state(LE_FX_SLICER, &t, RH_SR);
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int k = 0; k < LE_FX_MAX; ++k) types[k] = LE_FX_NONE;
  types[0] = LE_FX_SLICER;
  memset(params[0], 0, sizeof(params[0]));
  memcpy(params[0], p, sizeof(params[0]));
  for (int i = 0; i < n; ++i) {
    if (i == at) {
      const double beat = (double)i * (double)t.qpf;
      t.anchor_clock = (uint32_t)i;
      t.anchor_beat = beat;
      t.qpf = (float)(bpm / 60.0 / (double)RH_SR);
    }
    fx->clock = (uint32_t)i;
    float l = in[i];
    float r = -l;
    fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
    out[i] = l;
  }
  dyn_free(fx);
}

/* A tempo change under a slice (the BPM dragged, or automated) leaves the
 * slice playing: AABB's replay at 1/16 keeps reading its frames a step
 * back across the change, and a reversed slice (<<<<) keeps running
 * backwards (through its pair of steps), then ends where the beat crosses
 * the pair's end at the new tempo, not at the change. */
static void test_slicer_tempo_change_and_cut(void) {
  printf("test_slicer_tempo_change_and_cut\n");
  const int step = 3000; /* a 1/32 at 120 BPM: 1/16's half-letter steps */
  const int n = 6 * step;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* o = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) in[i] = (float)i / (float)RH_SR;
  {
    const float p[LE_FX_PARAMS] = {0.0f, 0.5f, 1.0f};
    const int at = 2 * step + step / 3; /* inside step 2, step 0 again */
    rh_slice_tempo_run(p, in, o, n, at, 121.0);
    float worst = 0.0f;
    for (int i = at - 10; i < at + 10; ++i) {
      /* 0.75 of the frame two steps back and 0.25 of the one before */
      const float want = (float)((i - 2 * step) - 0.25) / (float)RH_SR;
      worst = fmaxf(worst, fabsf(o[i] - want));
    }
    printf("  AABB: %.2e from the replay across the change\n", (double)worst);
    CHECK(worst < 1e-6f);
  }
  {
    const float p[LE_FX_PARAMS] = {16.0f / 19.0f, 0.5f, 1.0f}; /* <<<< */
    const int at = 2 * step + step / 3;
    const double bpm = 125.0;
    rh_slice_tempo_run(p, in, o, n, at, bpm);
    /* Backwards: the output falls a frame's worth each frame. */
    int breaks = 0;
    for (int i = at - 10; i < at + 10; ++i) {
      breaks += fabsf((o[i + 1] - o[i]) + 1.0f / RH_SR) > 1e-6f;
    }
    /* Steps 2 and 3 read back as one; they end at beat 0.5: the frames
     * left at 125 BPM. */
    const double qpf = bpm / 60.0 / RH_SR;
    const int end = at + (int)lround((0.5 - at * (120.0 / 60.0 / RH_SR)) /
                                     qpf);
    int turn = -1;
    for (int i = at + 10; i < n - 1 && turn < 0; ++i) {
      if (fabsf((o[i + 1] - o[i]) + 1.0f / RH_SR) > 1e-6f) turn = i + 1;
    }
    printf("  <<<<: %d breaks across the change; the next step at %d, the "
           "grid's %d\n",
           breaks, turn, end);
    CHECK(breaks == 0);
    CHECK(abs(turn - end) <= 2);
  }
  free(in);
  free(o);
}

/* A new rate takes its own grid at once: from Bar to 1/16 half way through
 * a bar at 120 BPM, the next duck is on the next sixteenth, not the next
 * bar. */
static void test_pumper_new_rate_keeps_the_grid(void) {
  printf("test_pumper_new_rate_keeps_the_grid\n");
  le_fx_tempo t = rh_tempo(120.0);
  le_fx_state* fx = rh_state(LE_FX_PUMPER, &t, RH_SR);
  const int at = RH_SR + 3001; /* beat 2.125, mid-block */
  const int n = at + RH_SR / 2;
  float* g = (float*)malloc(sizeof(float) * (size_t)n);
  const float bar[LE_FX_PARAMS] = {rh_rate(0), 1.0f};
  const float six[LE_FX_PARAMS] = {rh_rate(7), 1.0f};
  rh_run_at(fx, LE_FX_PUMPER, bar, RH_SR, NULL, g, at, 0);
  rh_run_at(fx, LE_FX_PUMPER, six, RH_SR, NULL, g + at, n - at, (uint32_t)at);
  int first = -1;
  for (int i = at; i < n && first < 0; ++i) {
    if (g[i] < 1.0f && g[i - 1] == 1.0f) first = i;
  }
  const int want = 2 * RH_SR / 2 + 3000 + 3000 + 1; /* beat 2.25 */
  printf("  the first duck after the change at %d, the grid's %d\n", first,
         want);
  CHECK(abs(first - want) <= 1);
  free(g);
  dyn_free(fx);
}

/* Far into a song (beat 100000, 14 hours at 120 BPM) the beat comes back by
 * whole periods before the float reads it: the Pumper's 1/16 ducks stay
 * 6000 frames apart, and the Slicer at beat 100000 plays what it plays at
 * beat 4096, which folds to the same place. */
static void test_rhythm_far_into_a_song(void) {
  printf("test_rhythm_far_into_a_song\n");
  const int n = RH_SR;
  float* g = (float*)malloc(sizeof(float) * (size_t)n);
  {
    le_fx_tempo t = rh_tempo(120.0);
    t.anchor_beat = 100000.0;
    le_fx_state* fx = rh_state(LE_FX_PUMPER, &t, RH_SR);
    const float p[LE_FX_PARAMS] = {rh_rate(7), 1.0f};
    rh_pump_run(fx, p, g, n);
    int at[40];
    const int k = rh_ducks(g, n, at, 40);
    int worst = 0;
    for (int d = 1; d < k && d < 40; ++d) {
      worst = abs(at[d] - at[d - 1] - 6000) > worst
                  ? abs(at[d] - at[d - 1] - 6000)
                  : worst;
    }
    printf("  %d ducks, spacing within %d frames of 6000\n", k, worst);
    CHECK(k >= 7);
    CHECK(worst <= 1);
    dyn_free(fx);
  }
  {
    float* in = (float*)malloc(sizeof(float) * (size_t)n);
    float* a = (float*)malloc(sizeof(float) * (size_t)n);
    uint32_t s = 21u;
    for (int i = 0; i < n; ++i) in[i] = rh_noise(&s, 0.5f);
    const float p[LE_FX_PARAMS] = {0.0f, 1.0f, 1.0f}; /* AABB at 1/64 */
    le_fx_tempo t1 = rh_tempo(120.0);
    t1.anchor_beat = 100000.0;
    le_fx_state* far = rh_state(LE_FX_SLICER, &t1, RH_SR);
    rh_run_at(far, LE_FX_SLICER, p, RH_SR, in, a, n, 0);
    le_fx_tempo t2 = rh_tempo(120.0);
    t2.anchor_beat = 4096.0;
    le_fx_state* near = rh_state(LE_FX_SLICER, &t2, RH_SR);
    rh_run_at(near, LE_FX_SLICER, p, RH_SR, in, g, n, 0);
    printf("  the Slicer at 1/64, beat 100000: %s at beat 4096\n",
           memcmp(a, g, sizeof(float) * (size_t)n) == 0 ? "the same as"
                                                         : "not");
    CHECK(memcmp(a, g, sizeof(float) * (size_t)n) == 0);
    free(in);
    free(a);
    dyn_free(far);
    dyn_free(near);
  }
  free(g);
}

/* A loop top that lands mid-block exactly on a grid point (a free loop:
 * beat 1.37 back to 0 on frame 3 of a block, at 1/4) ducks there, on that
 * frame, not a period later. */
static void test_pumper_ducks_on_a_jump_onto_the_grid(void) {
  printf("test_pumper_ducks_on_a_jump_onto_the_grid\n");
  const float p[LE_FX_PARAMS] = {rh_rate(3), 1.0f};
  le_fx_tempo t = rh_tempo(120.0);
  le_fx_state* fx = rh_state(LE_FX_PUMPER, &t, RH_SR);
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int k = 0; k < LE_FX_MAX; ++k) types[k] = LE_FX_NONE;
  types[0] = LE_FX_PUMPER;
  memcpy(params[0], p, sizeof(p));
  const int at = 64 * 257 + 3; /* beat 1.37 */
  const int n = at + RH_SR / 4;
  float* g = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) {
    if (i == at) {
      t.anchor_clock = (uint32_t)i;
      t.anchor_beat = 0.0;
    }
    fx->clock = (uint32_t)i;
    float l = 1.0f;
    float r = 1.0f;
    fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
    g[i] = l;
  }
  int first = -1;
  for (int i = at; i < n && first < 0; ++i) {
    if (g[i] < 1.0f && g[i - 1] == 1.0f) first = i;
  }
  printf("  the jump at frame %d, the duck from frame %d\n", at, first);
  CHECK(first == at + 1);
  free(g);
  dyn_free(fx);
}

/* The Pumper's ducks (1/16 at 120 BPM: every 6000 frames, 100 %) on a
 * constant 1 through [n] frames from clock [from], with a gap of [gap]
 * frames it does not run after frame [at] (0: none); their spacing's worst
 * miss into [*worst] and their count returned. */
static int rh_pump_spacing(uint32_t from, int n, int at, int gap,
                           int* worst) {
  le_fx_tempo t = rh_tempo(120.0);
  t.anchor_clock = from;
  le_fx_state* fx = rh_state(LE_FX_PUMPER, &t, RH_SR);
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int k = 0; k < LE_FX_MAX; ++k) types[k] = LE_FX_NONE;
  types[0] = LE_FX_PUMPER;
  params[0][0] = rh_rate(7);
  params[0][1] = 1.0f;
  float prev = 1.0f;
  int last = -1;
  int ducks = 0;
  *worst = 0;
  for (int i = 0; i < n; ++i) {
    if (gap > 0 && i > at && i <= at + gap) continue;
    fx->clock = from + (uint32_t)i;
    float l = 1.0f;
    float r = 1.0f;
    fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
    if (l < 1.0f && prev == 1.0f) {
      if (last >= 0 && abs(i - last - 6000) > *worst) {
        *worst = abs(i - last - 6000);
      }
      last = i;
      ++ducks;
    }
    prev = l;
  }
  dyn_free(fx);
  return ducks;
}

/* Frames the Pumper misses (a gap shorter than a block, into the next
 * block) and the FX clock wrapping past 2^32 leave its ducks on the grid. */
static void test_pumper_through_gaps_and_the_wrap(void) {
  printf("test_pumper_through_gaps_and_the_wrap\n");
  int worst;
  int k = rh_pump_spacing(1000u, RH_SR, 9000 + 60, 40, &worst);
  printf("  a 40-frame gap: %d ducks, spacing within %d frames\n", k, worst);
  CHECK(k >= 7);
  CHECK(worst <= 1);
  k = rh_pump_spacing(0xFFFFFFFFu - 20000u, RH_SR, 0, 0, &worst);
  printf("  across the clock's wrap: %d ducks, spacing within %d frames\n", k,
         worst);
  CHECK(k >= 7);
  CHECK(worst <= 1);
}

/* A Slicer that lands on a live slot plays from its first step (fading in
 * from the input over its 4 ms), not silence: AABB at 1/16, 100 %. */
static void test_slicer_fresh_is_not_silent(void) {
  printf("test_slicer_fresh_is_not_silent\n");
  const le_fx_tempo t = rh_tempo(120.0);
  const int n = RH_SR / 16; /* the first step: an eighth of a beat */
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  uint32_t s = 11u;
  for (int i = 0; i < n; ++i) in[i] = rh_noise(&s, 0.5f);
  le_fx_state* fx = rh_state(LE_FX_SLICER, &t, RH_SR);
  const float p[LE_FX_PARAMS] = {0.0f, 0.5f, 1.0f};
  rh_run_at(fx, LE_FX_SLICER, p, RH_SR, in, y, n, 1000);
  const double r = rh_rms(y, RH_SR / 100, n);
  printf("  the first step after the fade: RMS %.3f\n", r);
  CHECK(r > 0.1);
  free(in);
  free(y);
  dyn_free(fx);
}

/* A filter set up afresh starts its LFO at the beat's phase: its first
 * block pulls it nowhere. */
static void test_lpf_lfo_starts_on_the_beat(void) {
  printf("test_lpf_lfo_starts_on_the_beat\n");
  float knob[LE_LX_VF_KNOBS];
  for (int k = 0; k < LE_LX_VF_KNOBS; ++k) knob[k] = le_lx_vf_default(k);
  knob[LE_LX_VF_LFO_DEPTH] = 1.0f;
  knob[LE_LX_VF_LFO_RATE] = 6.0f / 15.0f;
  static le_lx_vf q;
  le_lx_vf_init(&q, (float)RH_SR, 1.0 / 24000.0, knob);
  le_lx_vf_lock(&q, 13.37);
  le_lx_vf_block(&q, 13.37);
  printf("  the first block's step %.3g, the LFO's own %.3g\n",
         (double)q.incr, (double)q.lfo_inc);
  CHECK(fabsf(q.incr - q.lfo_inc) <= 1e-6f * fabsf(q.lfo_inc));
  /* Below beat 0 (a host's pre-roll) too, and across 0 the phase runs on
   * forward: a beat on, it has moved a beat's worth, not back. */
  le_lx_vf_lock(&q, -3.37);
  le_lx_vf_block(&q, -3.37);
  CHECK(fabsf(q.incr - q.lfo_inc) <= 1e-6f * fabsf(q.lfo_inc));
  le_lx_vf_lock(&q, -0.25);
  const float before = q.phase;
  le_lx_vf_lock(&q, 0.25);
  float moved = q.phase - before;
  if (moved < 0.0f) moved += 2.0f;
  printf("  from beat -0.25 to 0.25 the phase moves %.3f (a beat's worth "
         "%.3f)\n",
         (double)moved, (double)(0.5f * q.lfo_rate2));
  CHECK(fabsf(moved - 0.5f * q.lfo_rate2) < 1e-5f);
}

/* A render's Pumper starts where the live one is (le_fx_pumper_seed_
 * settled, in closed form: no frame loop, so a host's play start can seed
 * on its audio thread): seeded at beat 0 at Bar, 100 %, it ducks on the
 * downbeat; in 3/4 at 1/2 too (its grid before beat 0 is whole half
 * notes); and seeded mid-line, in a duck and between ducks, it plays what
 * a Pumper that ran the whole line plays, to 1e-3. */
static void test_pumper_seed_matches_a_running_one(void) {
  printf("test_pumper_seed_matches_a_running_one\n");
  const float bar[LE_FX_PARAMS] = {rh_rate(0), 1.0f};
  le_fx_tempo t = rh_tempo(120.0);
  le_fx_state* fx = rh_state(LE_FX_PUMPER, &t, RH_SR);
  le_fx_pumper_seed_settled(fx, 0, bar, RH_SR);
  float g[RH_SR / 10];
  rh_pump_run(fx, bar, g, RH_SR / 10);
  printf("  seeded at beat 0: gain %.4f 50 ms in\n", (double)g[RH_SR / 20]);
  CHECK(g[RH_SR / 20] < 0.1f);
  dyn_free(fx);
  le_fx_tempo t3 = rh_tempo(120.0);
  t3.num = 3;
  const float half[LE_FX_PARAMS] = {rh_rate(1), 1.0f};
  fx = rh_state(LE_FX_PUMPER, &t3, RH_SR);
  le_fx_pumper_seed_settled(fx, 0, half, RH_SR);
  rh_run_at(fx, LE_FX_PUMPER, half, RH_SR, NULL, g, RH_SR / 10, 0);
  printf("  3/4 at 1/2, seeded at beat 0: gain %.4f 50 ms in\n",
         (double)g[RH_SR / 20]);
  CHECK(g[RH_SR / 20] < 0.1f);
  dyn_free(fx);

  /* 1/8, 80 %: ducks every 6000 frames, each about 2300 long. From 100
   * frames into a duck (its attack), 800 (its release), and 4000 (none). */
  const float p[LE_FX_PARAMS] = {rh_rate(5), 0.8f};
  static const int into[3] = {100, 800, 4000};
  const int n = RH_SR;
  const int far = 24 * 6000;
  float* a = (float*)malloc(sizeof(float) * (size_t)(far + 6000 + n));
  float* b = (float*)malloc(sizeof(float) * (size_t)n);
  le_fx_tempo ta = rh_tempo(120.0);
  ta.anchor_beat = -3.0;
  le_fx_state* run = rh_state(LE_FX_PUMPER, &ta, RH_SR);
  rh_run_at(run, LE_FX_PUMPER, p, RH_SR, NULL, a, far + 6000 + n, 0);
  for (int k = 0; k < 3; ++k) {
    const int from = far + into[k];
    le_fx_tempo tb = ta;
    le_fx_state* seed = rh_state(LE_FX_PUMPER, &tb, RH_SR);
    seed->clock = (uint32_t)from;
    le_fx_pumper_seed_settled(seed, 0, p, RH_SR);
    rh_run_at(seed, LE_FX_PUMPER, p, RH_SR, NULL, b, n, (uint32_t)from);
    float worst = 0.0f;
    for (int i = 0; i < n; ++i) worst = fmaxf(worst, fabsf(a[from + i] - b[i]));
    printf("  seeded %d frames after a grid point: %.2e off the running one\n",
           into[k], (double)worst);
    /* The seed multiplies out what the kernel sums a frame at a time;
     * where the sum crosses a release point a frame apart, the two differ
     * by about 2e-4 of the gain (-74 dB). */
    CHECK(worst < 1e-3f);
    dyn_free(seed);
  }
  free(a);
  free(b);
  dyn_free(run);
}

/* A Bar is the time signature's: three quarters in 3/4 (in 4/4 the Looper
 * X's four). */
static void test_pumper_bar_follows_the_signature(void) {
  printf("test_pumper_bar_follows_the_signature\n");
  le_fx_tempo t = rh_tempo(120.0);
  t.num = 3;
  const float p[LE_FX_PARAMS] = {rh_rate(0), 1.0f};
  le_fx_state* fx = rh_state(LE_FX_PUMPER, &t, RH_SR);
  const int n = 4 * RH_SR;
  float* g = (float*)malloc(sizeof(float) * (size_t)n);
  rh_pump_run(fx, p, g, n);
  int at[4];
  const int k = rh_ducks(g, n, at, 4);
  const int bar = 3 * RH_SR / 2;
  printf("  %d ducks, the first at %d and %d (bars at %d)\n", k, at[0], at[1],
         bar);
  CHECK(k == 2);
  CHECK(abs(at[0] - (bar + 1)) <= 1);
  CHECK(abs(at[1] - (2 * bar + 1)) <= 1);
  free(g);
  dyn_free(fx);
}

/* The LPF's resonance: above 90 % it counts as ringing (its lane stays
 * live; from about 93 % it sustains after a click), and at 85 % it dies
 * away (and prints). */
static void test_lpf_rings(void) {
  printf("test_lpf_rings\n");
  const le_fx_tempo t = rh_tempo(120.0);
  const int n = 3 * RH_SR;
  float* in = (float*)calloc((size_t)n, sizeof(float));
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  in[0] = 0.5f;
  static const float res[3] = {0.85f, 0.95f, 1.0f};
  for (int k = 0; k < 3; ++k) {
    le_fx_state* fx = rh_state(LE_FX_LPF, &t, RH_SR);
    const float p[LE_FX_PARAMS] = {0.5f, res[k], 0.0f, 0.4f};
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_LPF, p, RH_SR, in, y, NULL, n, &clock);
    const double tail = rh_rms(y, 2 * RH_SR, n);
    printf("  resonance %.0f %%: %.1f dB RMS two seconds on\n",
           100.0 * res[k], 20.0 * log10(tail + 1e-30));
    CHECK(k == 0 ? tail < 1e-5 : tail > 0.05);
    CHECK(le_fx_entry_free_running(LE_FX_LPF, p, RH_SR) == (k > 0));
    dyn_free(fx);
  }
  free(in);
  free(y);
}

/* At the top of the cutoff's range the LPF is off, as the rack shows it:
 * the identity. */
static void test_lpf_off_at_the_top(void) {
  printf("test_lpf_off_at_the_top\n");
  float p[LE_FX_PARAMS] = {0};
  CHECK(fxd_get(LE_FX_LPF, 0).flags & LE_FX_PARAM_OFF_AT_MAX);
  le_fx_defaults(LE_FX_LPF, p);
  CHECK(p[0] == 1.0f);
  CHECK(!le_fx_entry_free_running(LE_FX_LPF, p, RH_SR));
  const le_fx_tempo t = rh_tempo(120.0);
  const int n = 4096;
  float in[4096];
  float out[4096];
  for (int i = 0; i < n; ++i) in[i] = 0.4f * sinf(0.3f * (float)i);
  le_fx_state* fx = rh_state(LE_FX_LPF, &t, RH_SR);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_LPF, p, RH_SR, in, out, NULL, n, &clock);
  dyn_free(fx);
  for (int i = 0; i < n; ++i) CHECK(out[i] == in[i]);
}

/* ---- The beat line ---- */

/* A live input's Pumper ducks once a beat at the song tempo, and at 120 BPM
 * while no tempo is set. */
static void rh_live_period(float bpm, int expect_frames) {
  le_engine* e = le_engine_create();
  le_engine_configure(e, RH_SR, 1, 1, 512);
  le_engine_set_monitor_input(e, 0, 1);
  le_engine_set_monitor_input_output(e, 0, 0x1);
  if (bpm > 0.0f) CHECK(le_engine_set_tempo(e, bpm) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_PUMPER) == LE_OK);
  le_engine_set_monitor_input_fx_param(e, 0, 0, 0, rh_rate(3));
  le_engine_set_monitor_input_fx_param(e, 0, 0, 1, 1.0f);
  le_engine_set_monitor_input_fx_count(e, 0, 1);
  const int n = 3 * RH_SR;
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  float in[512];
  for (int i = 0; i < 512; ++i) in[i] = 0.5f;
  for (int at = 0; at < n; at += 512) {
    le_engine_process(e, out + at, in, (uint32_t)(n - at < 512 ? n - at : 512));
  }
  /* The ducks: where the output falls through -30 dB of the input. */
  int last = -1;
  int gaps = 0;
  for (int i = RH_SR / 4; i < n; ++i) {
    const int deep = fabsf(out[i]) < 0.5f * 0.0316f;
    const int was = fabsf(out[i - 1]) < 0.5f * 0.0316f;
    if (deep && !was) {
      if (last >= 0) {
        CHECK(abs(i - last - expect_frames) <= 2);
        gaps++;
      }
      last = i;
    }
  }
  CHECK(gaps >= 2);
  free(out);
  le_engine_destroy(e);
}

static void test_pumper_follows_the_song_tempo(void) {
  printf("test_pumper_follows_the_song_tempo\n");
  rh_live_period(90.0f, RH_SR * 60 / 90);
  rh_live_period(0.0f, RH_SR / 2); /* none set: 120 BPM */
}

/* The engine's beat line: anchored where the log says, it is the very sum
 * the live chains read at every block end, through a tempo change. */
static void test_fx_tempo_log_reproduces_the_beat(void) {
  printf("test_fx_tempo_log_reproduces_the_beat\n");
  le_engine* e = make_configured_engine();
  char path[600];
  snprintf(path, sizeof(path), "%s/events.log", perf_test_dir());
  remove(path);
  CHECK(le_engine_set_tempo(e, 100.0f) == LE_OK);
  CHECK(perf_arm_dir(e, perf_test_dir()) == LE_OK);
  drain(e);
  float out[64];
  double live[40];
  uint64_t at_frame[40];
  uint64_t frames = 0;
  for (int b = 0; b < 40; ++b) {
    if (b == 20) CHECK(le_engine_set_tempo(e, 140.0f) == LE_OK);
    process_const(e, 0.0f, 64, out);
    frames += 64;
    /* The beat of the block's last frame, as the chains read it. */
    const le_fx_tempo* t = &e->fx_tempo;
    const uint32_t clock = e->fx_clock_base + 63u;
    live[b] = t->anchor_beat +
              (double)(uint32_t)(clock - t->anchor_clock) * (double)t->qpf;
    at_frame[b] = frames - 1;
  }
  CHECK(le_perf_disarm(e) == LE_OK);
  static unsigned char buf[65536];
  const size_t n = read_binary_file_for_test(path, buf, sizeof(buf));
  const size_t count = log_entry_count(n);
  le_perf_log_entry anchors[16];
  int na = 0;
  le_perf_log_entry entry;
  int from = 0;
  while ((from = find_log_entry(buf, count, from, LE_PLOG_FX_TEMPO,
                                &entry)) >= 0 &&
         na < 16) {
    anchors[na++] = entry;
    from++;
  }
  printf("  %d anchors\n", na);
  CHECK(na == 2); /* the arm, and the tempo change: no more */
  /* The perf frames start at the arm: the block ends are the live frames
   * the arm's block saw first, plus the frames since. */
  const uint64_t base = anchors[0].frame;
  for (int b = 0; b < 40; ++b) {
    const uint64_t f = base + at_frame[b];
    int k = -1;
    for (int i = 0; i < na; ++i)
      if (anchors[i].frame <= f) k = i;
    CHECK(k >= 0);
    if (k < 0) continue;
    const uint64_t bits =
        (uint64_t)anchors[k].cmd.fx_tempo_log.beat_lo |
        ((uint64_t)anchors[k].cmd.fx_tempo_log.beat_hi << 32);
    double beat;
    memcpy(&beat, &bits, sizeof(beat));
    beat += (double)(uint32_t)(f - anchors[k].frame) *
            (double)anchors[k].cmd.fx_tempo_log.qpf;
    CHECK(beat == live[b]);
  }
  le_engine_destroy(e);
}

/* A lane holding a Pumper that ducks is never printed: it is locked to the
 * beat, not the lap. */
static void test_pumper_lane_is_not_printed(void) {
  printf("test_pumper_lane_is_not_printed\n");
  CHECK(le_fx_type_free_running(LE_FX_PUMPER));
  const float on[LE_FX_PARAMS] = {rh_rate(3), 0.5f};
  const float off[LE_FX_PARAMS] = {rh_rate(3), 0.0f};
  CHECK(le_fx_entry_free_running(LE_FX_PUMPER, on, RH_SR));
  CHECK(!le_fx_entry_free_running(LE_FX_PUMPER, off, RH_SR));
}

/* An FX_TEMPO event at [frame]: [beat] from there at [bpm] in 4/4. */
static le_command rh_anchor(double beat, double bpm) {
  uint64_t bits;
  memcpy(&bits, &beat, sizeof(bits));
  le_command c;
  memset(&c, 0, sizeof(c));
  c.code = LE_PLOG_FX_TEMPO;
  c.fx_tempo_log.beat_lo = (uint32_t)bits;
  c.fx_tempo_log.beat_hi = (uint32_t)(bits >> 32);
  c.fx_tempo_log.qpf = (float)(bpm / 60.0 / (double)RH_SR);
  c.fx_tempo_log.num = 4;
  c.fx_tempo_log.den = 4;
  return c;
}

/* The performance render replays the logged anchors: a lane's Pumper over
 * a tempo change renders the gain the anchors give, frame for frame. */
static void rh_pumper_renders(float time) {
  const char* dir = render_test_dir(time > 0.0f ? "pumper-time"
                                                : "pumper-anchors");
  const int32_t frames = RH_SR / 2;
  const int32_t change = RH_SR / 10;
  char loops_dir[700];
  snprintf(loops_dir, sizeof(loops_dir), "%s/loops", dir);
  test_render_mkdir(loops_dir);
  float base[64];
  for (int i = 0; i < 64; ++i) base[i] = 0.5f;
  char wav_path[700];
  snprintf(wav_path, sizeof(wav_path), "%s/track1-lane0.wav", loops_dir);
  test_write_wav_mono(wav_path, base, 64, RH_SR);
  char manifest[4096];
  snprintf(manifest, sizeof(manifest),
           "{\"sample_rate\": %d, \"capture_frames\": %d, "
           "\"armSnapshot\": {\"followOutput\": false, \"captureMask\": 1, "
           "\"masterGain\": 1.0, \"limiterOn\": false, "
           "\"limiterCeiling\": 0.99, \"tracks\": [{\"channel\": 1, "
           "\"volume\": 1.0, \"muted\": false, \"lanes\": [{\"lane\": 0, "
           "\"deferred\": false, \"pcmRef\": \"loops/track1-lane0.wav\", "
           "\"effects\": [{\"type\": %d, \"params\": [%f, 1.0, %f, %f]}]}]}]}, "
           "\"disarmSnapshot\": {\"tracks\": []}, \"layers\": []}",
           RH_SR, frames, LE_FX_PUMPER, (double)rh_rate(5),
           time > 0.0f ? 1.0 : 0.0, (double)time);
  test_write_manifest(dir, manifest);
  char log_path[700];
  snprintf(log_path, sizeof(log_path), "%s/events.log", dir);
  FILE* lf = fopen(log_path, "wb");
  CHECK(lf != NULL);
  if (lf != NULL) {
    test_write_log_header(lf, RH_SR, LE_TEST_EVENTS_VERSION);
    test_write_log_entry(lf, 0, rh_anchor(0.3, 100.0));
    test_write_log_entry(lf, (uint64_t)change, rh_anchor(1.7, 150.0));
    fclose(lf);
  }
  le_engine* e = le_engine_create();
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 5000);
  float* wet = (float*)malloc(sizeof(float) * (size_t)frames);
  CHECK(test_read_wet_stem(dir, 1, wet, frames) == frames);
  le_engine_destroy(e);

  /* The same anchors, by hand. */
  le_fx_tempo t = rh_tempo(100.0);
  t.anchor_beat = 0.3;
  const float p[LE_FX_PARAMS] = {rh_rate(5), 1.0f, time > 0.0f ? 1.0f : 0.0f,
                                 time};
  le_fx_state* fx = rh_pumper(&t, p);
  float* g = (float*)malloc(sizeof(float) * (size_t)frames);
  rh_pump_run(fx, p, g, change);
  t = rh_tempo(150.0);
  t.anchor_clock = (uint32_t)change;
  t.anchor_beat = 1.7;
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int k = 0; k < LE_FX_MAX; ++k) types[k] = LE_FX_NONE;
  types[0] = LE_FX_PUMPER;
  for (int q = 0; q < LE_FX_PARAMS; ++q) params[0][q] = p[q];
  for (int i = change; i < frames; ++i) {
    fx->clock = (uint32_t)i;
    float l = 1.0f;
    float r = 1.0f;
    fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
    g[i] = l;
  }
  float worst = 0.0f;
  for (int i = 0; i < frames; ++i) {
    const float d = fabsf(wet[i] - 0.5f * g[i]);
    if (d > worst) worst = d;
  }
  printf("  render against the anchors%s: %.2e\n",
         time > 0.0f ? ", by time" : "", (double)worst);
  CHECK(worst < 1e-6f);
  free(g);
  free(wet);
  le_fx_state_free_buffers(fx);
  free(fx);
}

static void test_pumper_renders_from_the_logged_anchors(void) {
  printf("test_pumper_renders_from_the_logged_anchors\n");
  rh_pumper_renders(0.0f);
  rh_pumper_renders(0.6f); /* on its own cycle, through the tempo change */
}

/* ---- Set by time (SEG-218) ---- */

/* [type]'s output by time on noise (the Pumper's gain on a constant 1), from
 * clock [from], at [bpm] until frame [at] and at [bpm2] after it, the
 * setting [k] moved to [v] there where [k] >= 0; 0 BPM is no usable tempo.
 * [p] is read whole. */
static void rh_time_run(int32_t type, const float* p, double bpm, double bpm2,
                        int at, int k, float v, float* out, int n,
                        uint32_t from) {
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int s = 0; s < LE_FX_MAX; ++s) types[s] = LE_FX_NONE;
  types[0] = type;
  memcpy(params[0], p, sizeof(params[0]));
  le_fx_tempo t = rh_tempo(bpm);
  le_fx_state* fx = rh_state(type, &t, RH_SR);
  fx->clock = from;
  if (type == LE_FX_PUMPER) le_fx_pumper_seed_settled(fx, 0, p, RH_SR);
  uint32_t s = 4242u;
  for (int i = 0; i < n; ++i) {
    if (i == at) {
      t.anchor_beat += 0.37 + (double)i * (double)t.qpf;
      t.anchor_clock = from + (uint32_t)i;
      t.qpf = (float)(bpm2 / 60.0 / (double)RH_SR);
      if (k >= 0) params[0][k] = v;
    }
    fx->clock = from + (uint32_t)i;
    float l = type == LE_FX_PUMPER ? 1.0f : rh_noise(&s, 0.5f);
    float r = -l;
    fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
    out[i] = l;
  }
  dyn_free(fx);
}

/* [a] off [b], in dB under [b]. */
static double rh_off_db(const float* a, const float* b, int n) {
  double e = 0.0;
  double s = 0.0;
  for (int i = 0; i < n; ++i) {
    const double d = (double)a[i] - (double)b[i];
    e += d * d;
    s += (double)b[i] * b[i];
  }
  return e > 0.0 ? 10.0 * log10(e / s) : -300.0;
}

/* At a note's own length the Slicer is its note on every pattern and step,
 * the Pumper at each rate at 120 BPM, and the LPF's sweep at each of its. */
static void test_rhythmic_time_equals_its_note(void) {
  printf("test_rhythmic_time_equals_its_note\n");
  const int n = RH_SR * 4;
  float* a = (float*)malloc(sizeof(float) * (size_t)n);
  float* b = (float*)malloc(sizeof(float) * (size_t)n);
  /* A letter's ms at 120 BPM. */
  static const double kMs[9] = {500.0,        2000.0 / 3.0, 250.0,
                                1000.0 / 3.0, 125.0,        500.0 / 3.0,
                                62.5,         250.0 / 3.0,  31.25};
  double worst = -300.0;
  for (int patt = 0; patt < 20; ++patt) {
    for (int step = 0; step < 9; ++step) {
      float p[LE_FX_PARAMS] = {(float)patt / 19.0f, (float)step / 8.0f, 0.8f};
      rh_time_run(LE_FX_SLICER, p, 120.0, 120.0, -1, -1, 0, a, n, 0);
      p[3] = 1.0f;
      p[4] = dyn_setting(LE_FX_SLICER, 4, kMs[step]);
      rh_time_run(LE_FX_SLICER, p, 120.0, 120.0, -1, -1, 0, b, n, 0);
      worst = fmax(worst, rh_off_db(b, a, n));
    }
  }
  printf("  Slicer: %.1f dB off its notes\n", worst);
  CHECK(worst < -100.0);
  /* Triggers a beat, then sweeps a beat. */
  static const double kDucks[11] = {0.25, 0.5, 0.75, 1, 1.5, 2,
                                    3,    4,   6,    8, 12};
  worst = -300.0;
  for (int k = 0; k < 11; ++k) {
    float p[LE_FX_PARAMS] = {rh_rate(k), 0.9f};
    rh_time_run(LE_FX_PUMPER, p, 120.0, 120.0, -1, -1, 0, a, n, 0);
    p[2] = 1.0f;
    p[3] = dyn_setting(LE_FX_PUMPER, 3, 2.0 * kDucks[k]);
    rh_time_run(LE_FX_PUMPER, p, 120.0, 120.0, -1, -1, 0, b, n, 0);
    worst = fmax(worst, rh_off_db(b, a, n));
  }
  printf("  Pumper: %.1f dB off its notes\n", worst);
  /* A duck may land a frame aside. */
  CHECK(worst < -40.0);
  static const double kSweeps[16] = {0.125,     1.0 / 6, 0.2,  0.25,
                                     1.0 / 3,   0.375,   0.5,  2.0 / 3,
                                     0.75,      1,       4.0 / 3, 1.5,
                                     2,         8.0 / 3, 3,    4};
  worst = -300.0;
  for (int k = 0; k < 16; ++k) {
    float p[LE_FX_PARAMS] = {0.55f, 0.4f, 0.5f, (float)k / 15.0f};
    rh_time_run(LE_FX_LPF, p, 120.0, 120.0, -1, -1, 0, a, n, 0);
    p[4] = 1.0f;
    p[5] = dyn_setting(LE_FX_LPF, 5, 2.0 * kSweeps[k]);
    rh_time_run(LE_FX_LPF, p, 120.0, 120.0, -1, -1, 0, b, n, 0);
    worst = fmax(worst, rh_off_db(b, a, n));
  }
  printf("  LPF: %.1f dB off its notes\n", worst);
  CHECK(worst < -90.0);
  free(a);
  free(b);
}

/* Set by time, a tempo change, a beat jump and no usable tempo are not
 * heard; and one started later is where the running one is. */
static void test_rhythmic_time_ignores_the_tempo(void) {
  printf("test_rhythmic_time_ignores_the_tempo\n");
  const int n = RH_SR * 2;
  float* a = (float*)malloc(sizeof(float) * (size_t)n);
  float* b = (float*)malloc(sizeof(float) * (size_t)n);
  static const struct {
    int32_t type;
    float p[LE_FX_PARAMS];
  } c[3] = {{LE_FX_SLICER, {0.0f, 0.5f, 1.0f, 1.0f, 0.5f}},
            {LE_FX_PUMPER, {0.3f, 1.0f, 1.0f, 0.65f}},
            {LE_FX_LPF, {0.55f, 0.4f, 0.6f, 0.4f, 1.0f, 0.7f}}};
  for (int k = 0; k < 3; ++k) {
    rh_time_run(c[k].type, c[k].p, 120.0, 120.0, -1, -1, 0, a, n, 0);
    rh_time_run(c[k].type, c[k].p, 93.0, 171.0, n / 3, -1, 0, b, n, 0);
    CHECK(memcmp(a, b, sizeof(float) * (size_t)n) == 0);
    rh_time_run(c[k].type, c[k].p, 0.0, 0.0, -1, -1, 0, b, n, 0);
    CHECK(memcmp(a, b, sizeof(float) * (size_t)n) == 0);
  }
  rh_time_run(LE_FX_PUMPER, c[1].p, 120.0, 120.0, -1, -1, 0, a, n, 0);
  rh_time_run(LE_FX_PUMPER, c[1].p, 120.0, 120.0, -1, -1, 0, b, n / 2,
              (uint32_t)(n / 2));
  float worst = 0.0f;
  for (int i = 0; i < n / 2; ++i) {
    worst = fmaxf(worst, fabsf(a[n / 2 + i] - b[i]));
  }
  printf("  a Pumper started a second in: %.2e off the running one\n",
         (double)worst);
  CHECK(worst < 1e-3f);
  free(a);
  free(b);
}

/* The count a kind's own cycle runs on: a speed moved mid-cycle goes on from
 * where the cycle is, at the speed it says it has, and is back on the clock
 * two seconds later. */
static void test_clock_cycles_speed_move(void) {
  printf("test_clock_cycles_speed_move\n");
  le_fx_state* fx = rh_state(LE_FX_PUMPER, NULL, RH_SR);
  const int at = 70001;
  double last = 0.0;
  double worst = 0.0;
  for (int i = 0; i < RH_SR * 5; ++i) {
    fx->clock = (uint32_t)i;
    double speed;
    const double hz = i < at ? 1.3 : 2.9;
    const double c = le_clock_cycles(fx, 0, hz, RH_SR, LE_SLIDE_SHORT, &speed);
    /* The whole cycles are the new speed's; the phase is not moved. */
    double off = c - (last + speed);
    if (i == at) off -= floor(off + 0.5);
    if (i > 0) worst = fmax(worst, fabs(off));
    last = c;
    if (i > at + 2 * RH_SR) {
      CHECK(fabs(c - 2.9 * (double)i / (double)RH_SR) < 1e-9);
      CHECK(speed == 2.9 / (double)RH_SR);
    }
  }
  printf("  worst step off its speed: %.1e cycles\n", worst);
  CHECK(worst < 6e-5); /* a frame at either speed */
  dyn_free(fx);
}

/* A speed moved while it plays, as a dragged slider moves it: the Pumper's
 * ducks stay apart (none is doubled or dropped). */
static void test_pumper_time_drag_keeps_its_ducks(void) {
  printf("test_pumper_time_drag_keeps_its_ducks\n");
  const int n = RH_SR * 6;
  float* g = (float*)malloc(sizeof(float) * (size_t)n);
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int s = 0; s < LE_FX_MAX; ++s) types[s] = LE_FX_NONE;
  types[0] = LE_FX_PUMPER;
  memset(params[0], 0, sizeof(params[0]));
  params[0][1] = 1.0f;
  params[0][2] = 1.0f;
  le_fx_state* fx = rh_state(LE_FX_PUMPER, NULL, RH_SR);
  for (int i = 0; i < n; ++i) {
    /* 2 to 3 Hz over the middle two seconds, a step every 10 ms. */
    const int m = i < 2 * RH_SR ? 0 : i < 4 * RH_SR ? (i / 480) - 200 : 200;
    params[0][3] = dyn_setting(LE_FX_PUMPER, 3, 2.0 + (double)m / 200.0);
    if (i == 0) le_fx_pumper_seed_settled(fx, 0, params[0], RH_SR);
    fx->clock = (uint32_t)i;
    float l = 1.0f;
    float r = 1.0f;
    fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
    g[i] = l;
  }
  int at[64];
  const int k = rh_ducks(g, n, at, 64);
  int least = n;
  int most = 0;
  for (int j = 1; j < k; ++j) {
    const int d = at[j] - at[j - 1];
    if (d < least) least = d;
    if (d > most) most = d;
  }
  printf("  %d ducks, %d to %d frames apart\n", k, least, most);
  CHECK(k >= 13);
  CHECK(least > RH_SR / 4);      /* 4 Hz */
  CHECK(most < RH_SR * 2 / 3);   /* 1.5 Hz */
  dyn_free(fx);
  free(g);
}

/* [type]'s output at [sr] on a tone (the Pumper's gain on a constant 1) for
 * [n] frames from clock [from], setting [k] of [p] dragged from [a] to [b]
 * over the first [drag] frames, a move every 10 ms: the most it steps in a
 * frame, and in [*dry] the frames that are the input. */
static float rh_drag_step(int32_t type, const float* p, int sr, int k, float a,
                          float b, int drag, int n, uint32_t from, int* dry) {
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int s = 0; s < LE_FX_MAX; ++s) types[s] = LE_FX_NONE;
  types[0] = type;
  memcpy(params[0], p, sizeof(params[0]));
  le_fx_state* fx = rh_state(type, NULL, sr);
  fx->clock = from;
  params[0][k] = a;
  if (type == LE_FX_PUMPER) le_fx_pumper_seed_settled(fx, 0, params[0], sr);
  const int move = sr / 100;
  float last = 0.0f;
  float worst = 0.0f;
  *dry = 0;
  for (int i = 0; i < n; ++i) {
    /* A second as it was set, then the drag. */
    const int at = i - sr;
    if (at >= 0 && at % move == 0) {
      params[0][k] = at >= drag ? b : a + (b - a) * (float)at / (float)drag;
    }
    fx->clock = from + (uint32_t)i;
    const float x =
        type == LE_FX_PUMPER
            ? 1.0f
            : 0.5f * (float)sin(2.0 * 3.14159265358979 * 100.3 * (double)i /
                                (double)sr);
    float l = x;
    float r = -x;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
    if (i > 0) worst = fmaxf(worst, fabsf(l - last));
    if (x != 0.0f && l == x) ++*dry;
    last = l;
  }
  dyn_free(fx);
  return worst;
}

/* The Slicer by time never starts a step again in its fade, which clicks:
 * not where its count folds, nor while its time is dragged an hour into a
 * run; and no drag makes it pass its input. */
static void test_slicer_time_does_not_click(void) {
  printf("test_slicer_time_does_not_click\n");
  static const int kSr[3] = {44100, 48000, 192000};
  float worst = 0.0f;
  int dry;
  for (int r = 0; r < 3; ++r) {
    for (int k = 0; k < 40; ++k) {
      const float v = 0.35f + 0.005f * (float)k;
      const float p[LE_FX_PARAMS] = {0.0f, k % 2 ? 0.5f : 0.625f, 1.0f, 1.0f,
                                     v};
      const double ms = 10.0 * pow(99.0, (double)v);
      const double fold = 1536.0 * floor(ms * kSr[r] / 1000.0 + 0.5);
      /* The scale of the sample rate: a fade's and the tone's steps. */
      const float d = rh_drag_step(LE_FX_SLICER, p, kSr[r], 4, v, v, 1,
                                   kSr[r] * 3 / 2, (uint32_t)(fold - kSr[r]),
                                   &dry);
      worst = fmaxf(worst, d * (float)kSr[r] / 48000.0f);
    }
  }
  printf("  the most it steps over a fold: %.4f\n", (double)worst);
  CHECK(worst < 0.03f);
  static const double kMs[6][2] = {{200, 240}, {400, 480}, {800, 960},
                                   {500, 950}, {900, 700}, {20, 12}};
  worst = 0.0f;
  int most = 0;
  for (int k = 0; k < 6; ++k) {
    for (int c = 0; c < 12; ++c) {
      /* A triplet's AABB reaches two letters back: past the ring from 500
       * ms, as its note does. */
      const int triplet = c % 2 == 0 && kMs[k][0] < 500 && kMs[k][1] < 500;
      const float p[LE_FX_PARAMS] = {0.0f, triplet ? 0.625f : 0.5f, 1.0f, 1.0f};
      const uint32_t from = (uint32_t)(RH_SR * 3600.0 + 7919.0 * c);
      const float d = rh_drag_step(
          LE_FX_SLICER, p, RH_SR, 4, dyn_setting(LE_FX_SLICER, 4, kMs[k][0]),
          dyn_setting(LE_FX_SLICER, 4, kMs[k][1]),
          c < 6 ? RH_SR * 3 : RH_SR / 50, RH_SR * 9, from, &dry);
      worst = fmaxf(worst, d);
      if (dry > most) most = dry;
    }
  }
  printf("  dragged: steps %.4f at most, %d dry frames\n", (double)worst,
         most);
  CHECK(worst < 0.03f);
  CHECK(most <= 4);
}

/* Setting [k] of a Slicer moved from [a] to [b] at frame [at]: the longest
 * step that ends after it, in frames, and in [*click] the most the output
 * steps in a frame. */
static int rh_slicer_move(const float* p, int k, float a, float b, int at,
                          int n, float* click) {
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int s = 0; s < LE_FX_MAX; ++s) types[s] = LE_FX_NONE;
  types[0] = LE_FX_SLICER;
  memcpy(params[0], p, sizeof(params[0]));
  le_fx_state* fx = rh_state(LE_FX_SLICER, NULL, RH_SR);
  const le_lx_slicer* q = &fx->rhythm[0].kind.slice;
  float env = 1.0f;
  float last = 0.0f;
  int began = 0;
  int longest = 0;
  *click = 0.0f;
  for (int i = 0; i < n; ++i) {
    params[0][k] = i < at ? a : b;
    fx->clock = (uint32_t)(RH_SR * 33 + i);
    float l = 0.5f * (float)sin(2.0 * 3.14159265358979 * 100.3 * (double)i /
                                (double)RH_SR);
    float r = -l;
    fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
    if (i > RH_SR) *click = fmaxf(*click, fabsf(l - last));
    last = l;
    if (q->env < env) {
      if (i >= at && i - began > longest) longest = i - began;
      began = i;
    }
    env = q->env;
  }
  dyn_free(fx);
  return longest;
}

/* By time another step note, as a pedal can set it, leaves the step playing
 * as long as it was; and Note or Time pressed in a fade does not click. */
static void test_slicer_time_presses(void) {
  printf("test_slicer_time_presses\n");
  static const float kNotes[6][2] = {{0.0f, 1.0f},  {1.0f, 0.0f},
                                     {0.5f, 0.625f}, {0.625f, 0.5f},
                                     {0.125f, 0.0f}, {0.25f, 0.875f}};
  static const int kMs[3] = {100, 400, 900};
  float click;
  for (int m = 0; m < 3; ++m) {
    for (int j = 0; j < 6; ++j) {
      const float p[LE_FX_PARAMS] = {0.0f, 0.5f, 1.0f, 1.0f,
                                     dyn_setting(LE_FX_SLICER, 4, kMs[m])};
      const int step = kMs[m] * RH_SR / 2000;
      for (int c = 0; c < 4; ++c) {
        const int longest =
            rh_slicer_move(p, 1, kNotes[j][0], kNotes[j][1],
                           RH_SR * 2 + step * (2 * c + 1) / 8, RH_SR * 6,
                           &click);
        if (abs(longest - step) > 2) {
          printf("  %d ms, note %.3f to %.3f: a step of %d frames, not %d\n",
                 kMs[m], (double)kNotes[j][0], (double)kNotes[j][1], longest,
                 step);
        }
        CHECK(abs(longest - step) <= 2);
      }
    }
  }
  float worst = 0.0f;
  for (int d = 0; d < 2; ++d) {
    for (int c = 0; c < 120; ++c) {
      const float p[LE_FX_PARAMS] = {0.0f, 0.5f, 1.0f, 0.0f,
                                     dyn_setting(LE_FX_SLICER, 4, 137)};
      (void)rh_slicer_move(p, 3, (float)d, (float)!d, RH_SR * 2 + c * 97,
                           RH_SR * 3, &click);
      worst = fmaxf(worst, click);
    }
  }
  printf("  pressed: steps %.4f at most\n", (double)worst);
  CHECK(worst < 0.03f);
}

/* A slow Pumper's speed moved: no duck lands on the one before it, which
 * would step its gain. */
static void test_pumper_time_move_does_not_step(void) {
  printf("test_pumper_time_move_does_not_step\n");
  static const double kHz[4][2] = {{0.6, 0.45}, {0.2, 0.3}, {0.45, 0.6},
                                   {2.0, 3.0}};
  const float p[LE_FX_PARAMS] = {0.3f, 1.0f, 1.0f};
  for (int k = 0; k < 4; ++k) {
    const float a = dyn_setting(LE_FX_PUMPER, 3, kHz[k][0]);
    const float b = dyn_setting(LE_FX_PUMPER, 3, kHz[k][1]);
    int dry;
    const float still = fmaxf(
        rh_drag_step(LE_FX_PUMPER, p, RH_SR, 3, a, a, 1, RH_SR * 15, 0, &dry),
        rh_drag_step(LE_FX_PUMPER, p, RH_SR, 3, b, b, 1, RH_SR * 15, 0, &dry));
    float worst = 0.0f;
    for (int c = 0; c < 8; ++c) {
      worst = fmaxf(worst, rh_drag_step(LE_FX_PUMPER, p, RH_SR, 3, a, b, 1,
                                        RH_SR * 15, 30011u * (uint32_t)c,
                                        &dry));
    }
    printf("  %.2f to %.2f Hz: steps %.4f at most (still %.4f)\n", kHz[k][0],
           kHz[k][1], (double)worst, (double)still);
    /* The first compares the gain of the constant with 0. */
    CHECK(worst < 2.0f * still + 1e-3f);
  }
}

/* Set to its note and back to a time at another speed, a kind is on the
 * clock at once, as a render that starts there has it. */
static void test_rhythmic_time_forgets_its_cycle_on_note(void) {
  printf("test_rhythmic_time_forgets_its_cycle_on_note\n");
  le_fx_state* fx = rh_state(LE_FX_PUMPER, NULL, RH_SR);
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int s = 0; s < LE_FX_MAX; ++s) types[s] = LE_FX_NONE;
  for (int k = 0; k < 3; ++k) {
    static const int32_t kinds[3] = {LE_FX_PUMPER, LE_FX_SLICER, LE_FX_LPF};
    static const int mode[3] = {2, 3, 4};
    dyn_free(fx);
    fx = rh_state(kinds[k], NULL, RH_SR);
    types[0] = kinds[k];
    le_fx_defaults(kinds[k], params[0]);
    if (kinds[k] == LE_FX_LPF) params[0][0] = 0.6f;
    for (int i = 0; i < 3000; ++i) {
      params[0][mode[k]] = i < 1000 || i >= 2000 ? 1.0f : 0.0f;
      params[0][mode[k] + 1] = i < 1000 ? 0.5f : 0.63f;
      fx->clock = (uint32_t)(i + 77777);
      float l = 0.1f;
      float r = -l;
      fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
      if (i >= 2000) CHECK(fx->lfo[0][0] == 0.0f);
    }
  }
  dyn_free(fx);
}

/* By time, no slice reaches past the line at 10 ms in any pattern, nor at
 * 990 ms in those that reach back one letter: a frame that did would be the
 * input (the mix is all slices, the input noise). */
static void test_slicer_time_plays_no_dry_slice(void) {
  printf("test_slicer_time_plays_no_dry_slice\n");
  const int n = RH_SR * 8;
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  for (int k = 0; k < 23; ++k) {
    const int patt = k < 20 ? k : k - 20;
    float p[LE_FX_PARAMS] = {(float)patt / 19.0f, 0.5f, 1.0f, 1.0f,
                             k < 20 ? 0.0f : 1.0f};
    rh_time_run(LE_FX_SLICER, p, 120.0, 120.0, -1, -1, 0, y, n, 0);
    uint32_t s = 4242u;
    int dry = 0;
    for (int i = 0; i < n; ++i) {
      const float x = rh_noise(&s, 0.5f);
      dry += x != 0.0f && y[i] == x;
    }
    if (dry > 4) printf("  pattern %d: %d dry frames\n", patt, dry);
    CHECK(dry <= 4); /* a read may equal the input by chance */
  }
  free(y);
}

/* The beat restarts at the loop top: while a loop plays it is the
 * position times the rate, every block, through every wrap; and a held
 * transport (the loop stopped) leaves the beat on its line with no new
 * anchor, frame after frame. */
static void test_fx_beat_follows_the_loop(void) {
  printf("test_fx_beat_follows_the_loop\n");
  le_engine* e = le_engine_create();
  le_engine_configure(e, RH_SR, 1, 1, 1000);
  float out[64];
  float in[64];
  for (int i = 0; i < 64; ++i) in[i] = 0.25f;
  le_engine_record(e, 0);
  for (int f = 0; f < 4800; f += 64) le_engine_process(e, out, in, 64);
  le_engine_record(e, 0);
  drain(e);
  CHECK(e->clock.length > 0);
  int checked = 0;
  for (int b = 0; b < 400; ++b) {
    le_engine_process(e, out, in, 64);
    if (e->clock.length <= 0 || e->transport_held) continue;
    const le_fx_tempo* t = &e->fx_tempo;
    /* The clock of the frame the position stands for: the next one. */
    const uint32_t clock = e->fx_clock_base + 64u;
    const double beat = t->anchor_beat + (double)(uint32_t)(clock -
                                                            t->anchor_clock) *
                                             (double)t->qpf;
    CHECK(fabs(beat - (double)e->clock.position * (double)t->qpf) < 1e-9);
    checked++;
  }
  CHECK(checked > 300);
  /* Stopped: the transport holds at the top; the beat runs on. */
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  for (int b = 0; b < 4; ++b) le_engine_process(e, out, in, 64);
  CHECK(e->transport_held);
  const uint32_t anchored = e->fx_tempo.anchor_clock;
  for (int b = 0; b < 50; ++b) le_engine_process(e, out, in, 64);
  CHECK(e->fx_tempo.anchor_clock == anchored);
  /* Played again: back on the loop's line from the top. */
  CHECK(le_engine_play(e, 0) == LE_OK);
  int resumed = 0;
  for (int b = 0; b < 100; ++b) {
    le_engine_process(e, out, in, 64);
    if (e->transport_held) continue;
    const le_fx_tempo* t = &e->fx_tempo;
    const uint32_t clock = e->fx_clock_base + 64u;
    const double beat = t->anchor_beat + (double)(uint32_t)(clock -
                                                            t->anchor_clock) *
                                             (double)t->qpf;
    CHECK(fabs(beat - (double)e->clock.position * (double)t->qpf) < 1e-9);
    resumed++;
  }
  CHECK(resumed > 50);
  le_engine_destroy(e);
}

/* ---- The LPF on the beat ---- */

/* A swept filter is locked to the beat, so its lane is never printed; one
 * with its LFO at 0, or switched off at the top of the cutoff, still is. */
static void test_lpf_lfo_is_not_printed(void) {
  printf("test_lpf_lfo_is_not_printed\n");
  float p[LE_FX_PARAMS] = {0.5f, 0.2f, 0.5f, 0.4f};
  CHECK(le_fx_entry_free_running(LE_FX_LPF, p, RH_SR));
  p[2] = 0.0f;
  CHECK(!le_fx_entry_free_running(LE_FX_LPF, p, RH_SR));
  p[2] = 0.5f;
  p[0] = 1.0f;
  CHECK(!le_fx_entry_free_running(LE_FX_LPF, p, RH_SR));
}

/* The LPF's output on a 750 Hz sine (64-frame period) at the Sliced
 * Breaker's settings (cutoff 0.64, 25 % resonance, LFO 44 % at 1/8D) on
 * [t], re-anchored at frame [at] to beat [to] (no re-anchor when at < 0). */
static void rh_lfo_run_p(le_fx_tempo* t, int at, double to, float* out, int n,
                         const float* p, uint32_t off) {
  le_fx_state* fx = dyn_state(LE_FX_LPF, RH_SR);
  fx->tempo = t;
  fx->clocked = 1;
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int k = 0; k < LE_FX_MAX; ++k) types[k] = LE_FX_NONE;
  types[0] = LE_FX_LPF;
  for (int q = 0; q < LE_FX_PARAMS; ++q) params[0][q] = p[q];
  for (int i = 0; i < n; ++i) {
    if (i == at) {
      t->anchor_clock = (uint32_t)i + off;
      t->anchor_beat = to;
    }
    fx->clock = (uint32_t)i + off;
    float l = 0.5f * sinf(2.0f * 3.14159265f * (float)(i % 64) / 64.0f);
    float r = l;
    fx_apply_chain(fx, RH_SR, RH_SR, &l, &r, 1, types, params, NULL);
    out[i] = l;
  }
  dyn_free(fx);
}

/* The LFO reads the beat from the tempo, not from its state's clock: the
 * same anchors on a clock 32 x 1000 frames later (the same update phase)
 * give the same output, sample for sample. */
static void test_lpf_lfo_follows_the_tempo_not_the_clock(void) {
  printf("test_lpf_lfo_follows_the_tempo_not_the_clock\n");
  const int n = RH_SR;
  float* a = (float*)malloc(sizeof(float) * (size_t)n);
  float* b = (float*)malloc(sizeof(float) * (size_t)n);
  const float p[LE_FX_PARAMS] = {0.6415f, 0.254f, 0.44f, 10.0f / 15.0f};
  le_fx_tempo t1 = rh_tempo(97.0);
  t1.anchor_beat = 0.3;
  rh_lfo_run_p(&t1, n / 3, 1.75, a, n, p, 0);
  const uint32_t off = 32u * 1000u;
  le_fx_tempo t2 = rh_tempo(97.0);
  t2.anchor_clock = off;
  t2.anchor_beat = 0.3;
  rh_lfo_run_p(&t2, n / 3, 1.75, b, n, p, off);
  for (int i = 0; i < n; ++i) CHECK(a[i] == b[i]);
  free(a);
  free(b);
}

/* A lane holding a swept LPF stays live (it is locked to the beat, not the
 * lap); at depth 0 it prints. */
static void test_lpf_lfo_lane_stays_live(void) {
  printf("test_lpf_lfo_lane_stays_live\n");
  le_engine* a = cache_engine(LE_CACHE_DEFAULT_CAP_BYTES);
  cache_record_loop(a, CACHE_LOOP, 1.0f);
  CHECK(le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_LPF) == LE_OK);
  CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 0, 0.5f) == LE_OK);
  CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 1, 0.2f) == LE_OK);
  CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 2, 0.5f) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(a, 0, 0, 1, 1) == LE_OK);
  drain(a);
  le_lane_cache_info info;
  le_engine_get_lane_cache(a, 0, 0, &info);
  pump_frames(a, 0.0f, CACHE_SETTLE);
  pump_frames(a, 0.0f, CACHE_LOOP);
  le_engine_get_lane_cache(a, 0, 0, &info);
  CHECK(info.state == LE_CACHE_GAVE_UP);
  CHECK(info.reason == LE_CACHE_REASON_FREE_RUNNING);
  CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 2, 0.0f) == LE_OK);
  drain(a);
  le_engine_get_lane_cache(a, 0, 0, &info);
  pump_frames(a, 0.0f, CACHE_SETTLE);
  CHECK(cache_wait_state(a, 0, 0, LE_CACHE_CACHED, 3000));
  le_engine_destroy(a);
}

static void run_rhythmic_tests(void) {
  test_pumper_matches_the_reference();
  test_slicer_matches_the_reference();
  test_lpf_matches_the_reference();
  test_rhythmic_kinds_at_each_rate();
  test_slicer_past_the_ring_passes();
  test_pumper_keeps_the_grid_through_a_jump();
  test_pumper_ducks_on_a_jump_onto_the_grid();
  test_slicer_tempo_change_and_cut();
  test_pumper_new_rate_keeps_the_grid();
  test_rhythm_far_into_a_song();
  test_slicer_fresh_is_not_silent();
  test_pumper_through_gaps_and_the_wrap();
  test_lpf_lfo_starts_on_the_beat();
  test_pumper_seed_matches_a_running_one();
  test_pumper_bar_follows_the_signature();
  test_lpf_rings();
  test_lpf_off_at_the_top();
  test_pumper_follows_the_song_tempo();
  test_fx_tempo_log_reproduces_the_beat();
  test_pumper_lane_is_not_printed();
  test_pumper_renders_from_the_logged_anchors();
  test_fx_beat_follows_the_loop();
  test_lpf_lfo_is_not_printed();
  test_lpf_lfo_follows_the_tempo_not_the_clock();
  test_lpf_lfo_lane_stays_live();
  test_rhythmic_time_equals_its_note();
  test_rhythmic_time_ignores_the_tempo();
  test_clock_cycles_speed_move();
  test_pumper_time_drag_keeps_its_ducks();
  test_slicer_time_plays_no_dry_slice();
  test_slicer_time_does_not_click();
  test_slicer_time_presses();
  test_pumper_time_move_does_not_step();
  test_rhythmic_time_forgets_its_cycle_on_note();
}
