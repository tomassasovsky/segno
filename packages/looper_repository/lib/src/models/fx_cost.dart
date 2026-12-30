import 'package:looper_repository/src/models/track_effect.dart';

/// The settings the console's cost tables were measured at, in the order of
/// each table's figures ([kFxSettingCostNs], [kFxPsolaCostNs], [kFxBaseUs]):
/// 44.1, 48, 88.2 and 96 kHz, each at 32- and 64-frame periods. A device is
/// charged at the one it runs at ([fxCostSetting]), not at the worst of the
/// eight (#1724).
const List<({int rate, int period})> kFxCostSettings = [
  (rate: 44100, period: 32),
  (rate: 44100, period: 64),
  (rate: 48000, period: 32),
  (rate: 48000, period: 64),
  (rate: 88200, period: 32),
  (rate: 88200, period: 64),
  (rate: 96000, period: 32),
  (rate: 96000, period: 64),
];

/// What one instance of each kind charges the audio thread's worst block, in
/// nanoseconds per frame: each kind's share of the worst block with eight in
/// one chain (`bench_fx_cpu --table`), the larger of one instance's p99
/// increment over the empty chain and an eighth of eight's.
///
/// Measured on the console (Pi 5, SCHED_FIFO 70, segno.service stopped,
/// `bench_fx_cpu --paced --cpu 3 --table --blocks 2000 --rate R --period P`)
/// at each of [kFxCostSettings] for #1508, and again at 48 kHz / 32 for
/// #1724. Where a kind's heaviest use is not the table's still chain, the
/// charge is the heavier scenario's (`bench_fx_cpu --kind`, its chain and
/// moving runs, measured the same way): the LPF swept by its LFO (`lpflfo`),
/// the Mode delay's Dub voicing gliding (`dubdelay`), the Mod and the Room
/// reverb with their settings moving. The High-pass changed after #1508
/// (#1644) and charges only #1724's runs. The kinds #1755 made cheaper (the
/// Room, Dub, Amb and Freeverb reverbs, the Mode delay, the EQ, the Filter,
/// the Echo, the Tremolo and the Mod, each bit-identical to before) were
/// measured before and after on the same day (the table at 44.1, 48 and
/// 96 kHz, 32 and 64 frames, and the moving runs at 48 kHz / 32): each
/// charges the larger of its largest new reading and its old charge scaled
/// by the median of the after-to-before ratios of the scenario that set it
/// (the Room reverb's moving run, the table for the rest), so a worst case
/// an earlier run caught keeps its margin.
///
/// These kinds do the same work a frame at every setting, so a lower reading
/// at one is the bench's noise (one instance's p99 at 32 frames moves by a
/// few microseconds, a hundred nanoseconds a frame): each charges the largest
/// it measured at a setting the Device page offers (44.1, 48 and 96 kHz,
/// AudioSetupState.sampleRates), the console did run that block. The kinds
/// whose work depends on the setting are in [kFxSettingCostNs].
///
/// The Harmonizer (SEG-85) is not measured on the console yet. On an M4 Pro
/// (`bench_fx_cpu --table --only harmonizer,octaver,distortion,vinyl,reverb`,
/// on a loaded machine, so only the readings that agreed) it costs about
/// 165 ns a frame at 44.1 and 48 kHz and 140 at 88.2 and 96 kHz. The kinds
/// the console did measure charge up to 5.5 and 6.8 times their reading
/// there, which puts it at 910 and 950 at most: it charges the larger.
const Map<TrackEffectType, int> kFxKindCostNs = {
  TrackEffectType.none: 0,
  TrackEffectType.drive: 35,
  TrackEffectType.filter: 99,
  TrackEffectType.delay: 42,
  TrackEffectType.tremolo: 50,
  TrackEffectType.echo: 141,
  TrackEffectType.reverb: 223,
  // SEG-129's Compressor, Transient and HP/Gate match the Looper X's. On
  // an M4 Pro (one instance through fx_apply_chain at 44.1, 48, 88.2 and
  // 96 kHz, still and with a setting moving; each block's fastest of 15
  // runs, the p99 block against the empty chain, averaged over five runs)
  // they cost at most 0.97, 0.88 and 0.94 times the kernels these figures
  // were measured on, so they keep them.
  TrackEffectType.compressor: 76,
  TrackEffectType.transient: 73,
  TrackEffectType.hpGate: 122,
  // SEG-130's Wah, Doubler and Degrade, matched to the Looper X's
  // captures, each charge its old figure times the new to old ratio of one
  // instance's p50 increment on an M4 Pro (`bench_fx_cpu --kind`, the
  // heavier of its chain and moving runs, at 44.1, 48 and 96 kHz), until
  // the console measures them: the Wah 2.91, the Doubler 1.7, the Degrade 1.5.
  // At 96 kHz the Degrade runs at 48 kHz between the oversampler's
  // half-bands and costs as much a frame as at 48 kHz (29 ns).
  TrackEffectType.doubler: 88,
  TrackEffectType.chorus: 78,
  TrackEffectType.wah: 175,
  // SEG-208's Vocal pitch shift costs a little less than the Wah on an M4
  // Pro (`bench_fx_cpu --kind`, the p50 of eight in one chain against the
  // empty chain at 48 kHz: 20 against 23 us a block), so it charges the
  // Wah's figure until the console measures it.
  TrackEffectType.vocalPitch: 175,
  TrackEffectType.degrade: 155,
  // SEG-206's Vinyl, matched to the Looper X's captures, does not oversample,
  // so it does the same work a frame at every rate: the largest charge of the
  // kernel it replaces (179 at 96 kHz) times the new to old ratio there
  // (0.73), until the console measures it.
  TrackEffectType.vinyl: 130,
  TrackEffectType.lpf: 200,
  // SEG-122's Spring, matched to the Looper X's captures, does about 2.2
  // times the old fit's work (601 against 279 ns a frame on an M4 Pro, one
  // instance through the chain): its #1724 charge scaled by that until the
  // console measures it (`bench_fx_cpu --kind spring`). SEG-122's Room
  // reverb does about half the old one's, so its charge stands.
  TrackEffectType.spring: 250,
  // SEG-131's Dub-Verb and Amb-Verb run the Room reverb's kernel at fixed
  // settings. On an M4 Pro (`bench_fx_cpu --kind`, the median of eight in
  // one chain against the empty chain, still and moving) they cost what the
  // Room reverb costs, 1.5 to 2.1 times the old fits' 197 and 225 ns a
  // frame. They charge the Room reverb's figure until the console measures
  // them.
  TrackEffectType.dubVerb: 552,
  TrackEffectType.ambVerb: 552,
  TrackEffectType.pumper: 63,
  TrackEffectType.slicer: 103,
  TrackEffectType.modeDelay: 171,
  TrackEffectType.mod: 110,
  TrackEffectType.roomVerb: 552,
  TrackEffectType.harmonizer: 950,
  // SEG-285's Volume is one multiply a sample a side, less than the Drive's
  // curve: it charges the Drive's figure until the console measures it.
  TrackEffectType.volume: 35,
};

/// What the kinds whose work depends on the setting charge, in nanoseconds
/// per frame at each of [kFxCostSettings], measured as [kFxKindCostNs] is.
/// The Distortion charges #1755's runs, at all eight: `bench_fx_cpu
/// --kind`, its chain and moving scenarios, under an owner-checked lock.
/// The 32-frame settings ran four to eleven times (one instance's p99 there
/// moves by up to 200 ns a frame between runs, #1763), and each charges the
/// largest reading that reproduced: a reading at 48 kHz / 32 that five
/// further runs never came near (1472 against 224 to 322) was interference,
/// not the effect. It does the same work a frame at 44.1 and 48 kHz (2x),
/// so 44.1 kHz charges the larger of the two at each period.
/// The Overdrive and the Amp+Cab still charge the console figures of the
/// kernels they replaced (an 8x and 4x oversampled curve; the Amp's
/// partitioned-convolution cabinet), measured the same way in #1755. The
/// kernels that match the Looper X (SEG-120) do less: the Overdrive runs 2x
/// inside (8 resampler taps a phase at 44.1 and 48 kHz, 6 at 88.2 and
/// 96 kHz, none from 176.4 kHz), the amp at the rate with IIR cabinets, the
/// same work a frame at every rate. `bench_fx_cpu --paced --kind` on an M4
/// Pro put them at about 0.55 and 0.57 of the earlier kernels at 44.1 and
/// 48 kHz (a heavily loaded machine, so only the readings that agreed), so
/// these figures over-charge them until they are measured on the console.
/// The kinds on the hop changed in #1755 and charge its runs at all eight
/// (the larger of two where it ran twice).
///
/// A kind on the hop (the octaver, the Whammy, the Dual Octaver) spreads a
/// frame over thirteen slots of its 48 kHz hop (#1755), so a 32-frame block
/// carries two slots at 48 kHz, one at 96 kHz, and up to three at 44.1 kHz,
/// where its cost a frame is the highest. At 44.1 kHz they charge the larger
/// of their 64- and 32-frame figures (2,000 blocks do not always catch the
/// heaviest one). The Whammy with its pedal moving (`bench_fx_cpu --kind
/// whammy`, its moving run against its chain run) cost 13 ns a frame more,
/// which its figures carry. The Distortion runs fewer times over at
/// 88.2 kHz and up (#1547), so it costs less a frame there.
///
/// The Studio pitch shift (SEG-135) runs the voices the Whammy has run since
/// SEG-132 and charges its figures. On an M4 Pro (`bench_fx_cpu --table
/// --only whammy,studiopitch,octaver`, on a loaded machine) the two cost the
/// same within the runs' spread, about a third of the octaver's phase
/// vocoder. The Whammy's figures are its earlier kernel's, on that vocoder,
/// so both are over-charged until the console measures them. The Dual
/// Octaver (SEG-207) runs two of those voices a side on one line: 87 ns a
/// frame there against the Whammy's 72 and the octaver's 189, and it too
/// still charges its earlier kernel's figures.
const Map<TrackEffectType, List<int>> kFxSettingCostNs = {
  TrackEffectType.octaver: [1118, 1118, 617, 641, 788, 685, 590, 533],
  TrackEffectType.whammy: [968, 968, 686, 546, 710, 618, 653, 548],
  TrackEffectType.studioPitch: [968, 968, 686, 546, 710, 618, 653, 548],
  TrackEffectType.dualOctaver: [1286, 1286, 702, 759, 872, 738, 681, 632],
  TrackEffectType.overdrive: [488, 449, 476, 443, 326, 291, 379, 336],
  TrackEffectType.distortion: [322, 257, 322, 249, 244, 197, 307, 206],
  TrackEffectType.ampCab: [451, 361, 438, 361, 400, 322, 454, 355],
};

/// What the EQ charges at each of [kFxCostSettings], in nanoseconds per
/// frame, by how many of its six sections can run ([fxEqSectionsRunning]):
/// `base` with one at most, `section` more for each further one, and below
/// 48 kHz `match` more once any runs, for refining each moved section's
/// design toward its 48 kHz response a bounded share a block
/// (engine_fx_lx_eq.h).
///
/// SEG-129's EQ matches the Looper X's, which rounds every section's output
/// to float before the next takes it: each running section costs a fixed
/// step more a frame, and a section that does not run costs nothing. On an
/// M4 Pro (one instance through fx_apply_chain at 44.1, 48, 88.2 and
/// 96 kHz, from none to six sections running, still and with every running
/// section moving; each block's fastest of 15 runs, the p99 block against
/// the empty chain, averaged over eight runs) each count costs at most what
/// these figures charge, as a share of the earlier EQ, whose console figure
/// was 71 ns a frame with all six running: at 48 kHz and up 0.74 of it with
/// one section running and about 0.17 more for each further one (1.56 to
/// 1.64 with six); at 44.1 kHz 0.58 with none, 1.46 with one and about 0.12
/// more for each further one (2.07 with six). Each charges 71 scaled by
/// that, rounded up at every count, until the console measures it
/// (`bench_fx_cpu --kind eq`). Both periods charge the same: the EQ's work
/// is a share per 32 frames.
const List<({int base, int section, int match})> kFxEqCostNs = [
  (base: 42, section: 11, match: 62),
  (base: 42, section: 11, match: 62),
  (base: 52, section: 13, match: 0),
  (base: 52, section: 13, match: 0),
  (base: 53, section: 14, match: 0),
  (base: 53, section: 14, match: 0),
  (base: 53, section: 12, match: 0),
  (base: 53, section: 12, match: 0),
];

/// How many of the EQ [fx]'s six sections can run, with the rows [bound]
/// moved by a control: a cut runs in the layout with cuts (row 14), and a
/// band runs while its gain (rows 1, 4, 7 and 10) is 0.1 dB or more from
/// 0 dB, as the kernel switches them (engine_fx_lx_eq.c). A bound layout
/// row runs both cuts, and a bound gain its band. A gain is weighed on the
/// bells' ±18 dB, which a shelf's ±12 dB never passes, and a little inside
/// 0.1 dB, so a band the kernel might run is charged.
int fxEqSectionsRunning(BuiltInEffect fx, {Set<int> bound = const {}}) {
  final p = fx.params;
  double row(int i) => i < p.length ? p[i].clamp(0.0, 1.0) : 0.5;
  final layout = (row(14) * 2 + 0.5).floor();
  var n = layout == 1 || bound.contains(14) ? 2 : 0;
  for (final i in const [1, 4, 7, 10]) {
    if (bound.contains(i) || (-18 + 36 * row(i)).abs() >= 0.099) n++;
  }
  return n;
}

/// What the PSOLA kinds charge, in nanoseconds per frame at each of
/// [kFxCostSettings]: the octaver in PSOLA mode (its mode setting at 1) and
/// the Smart Tune, the larger of the two, measured as [kFxKindCostNs] is.
/// Their kernel runs at 48 kHz at every rate (#1547), so a frame at 88.2 kHz
/// and up carries about half a kernel sample. Measured again for #1755 (the
/// larger of two runs where it ran twice).
const List<int> kFxPsolaCostNs = [
  1811,
  1517,
  1324,
  1106,
  1321,
  1034,
  1228,
  850,
];

/// The engine with eight tracks playing, one input monitored and no effects:
/// the console's worst block (the table's base p99), in microseconds, at
/// each of [kFxCostSettings], measured as [kFxKindCostNs] is. Between and
/// below the two block lengths a rate was measured at, the base is the line
/// through them: a fixed part and a part for each frame ([fxBaseNs]).
const List<double> kFxBaseUs = [42.3, 74.8, 45.4, 73.5, 43.1, 74.4, 43.8, 75.9];

/// The kinds that keep running after they are switched off, until their tail
/// has drained (engine_fx.c, `le_fx_type_drains`: the delay, the echo, the
/// Mode delay and the reverbs). Switching one off frees nothing until then,
/// so the budget charges one an alternation turns off as if it ran (#1723).
const Set<TrackEffectType> kFxDrainingKinds = {
  TrackEffectType.delay,
  TrackEffectType.echo,
  TrackEffectType.modeDelay,
  TrackEffectType.reverb,
  TrackEffectType.spring,
  TrackEffectType.dubVerb,
  TrackEffectType.ambVerb,
  TrackEffectType.roomVerb,
};

/// Whether [fx] keeps running after it is switched off ([kFxDrainingKinds]).
bool fxDrains(TrackEffect fx) =>
    fx is BuiltInEffect && kFxDrainingKinds.contains(fx.type);

/// The block a per-block cost is spread over at most ([_perBlock]), and the
/// block the charges default to.
const int kFxBenchPeriod = 64;

/// The share of each block the worst block may fill (#1724): 77 %.
///
/// Set from the console's measured p99.9 with a safety margin of a tenth of
/// the block. In the app at 48 kHz / 32 (build 236, four of Ed's Racks on
/// two inputs, four takes playing, the screens drawing), the audio thread's
/// p99.9 service was 1.16 times what this file charges for the same rig,
/// its own base included: the app's ALSA I/O, its playback and the screens'
/// memory traffic cost the callback more than the bench's engine does. A
/// share s puts the p99.9 at 1.16 s of the block at the limit; 0.9 / 1.16
/// is 0.773, so 0.77. The engine counts the services past it
/// (`over_share_periods`, LE_CB_OVER_SHARE_NUM / DEN).
///
/// The 1.16 came from a run whose sampling script read the sound card's
/// status from /proc once a second, which delays the callback (see
/// [kFxTrackJobNs]), and with every core's context switches traced, which
/// delays it too. The app's own limits are now set from runs with neither
/// (#1724, build 279): ten minutes on the stage with four takes playing, a
/// take recorded and a screen change, against the bar of no dropout. Those
/// runs set [kFxTrackJobNs] and [kFxSerialFactor]; the share is unchanged.
/// Without either, one factor does not describe the app (SEG-341, build 340,
/// 48 kHz / 32, three rigs of Ed's Racks): the p99.9 was 158 us and 0.72 of
/// what this file charges, its own base included, within 5 us.
const double kFxBudgetShare = 0.77;

/// The rate the charges default to.
const int kFxBenchRate = 96000;

/// Which of [kFxCostSettings] a device at [sampleRate] and [period]-frame
/// blocks is charged at: the measured rate nearest to [sampleRate] on the
/// same side of 88.2 kHz, where the oversampled kinds and the pitch kernel
/// change how much they run (engine_fx.c, le_os_stages), at 32 frames below
/// 64 and at 64 from there ([_perBlock]: a longer block costs no more per
/// frame).
int fxCostSetting(int sampleRate, int period) {
  final rate = sampleRate > 0 ? sampleRate : kFxBenchRate;
  final frames = _perBlock(period) < kFxBenchPeriod ? 32 : kFxBenchPeriod;
  int distance(int i) => (kFxCostSettings[i].rate - rate).abs();
  var best = -1;
  for (var i = 0; i < kFxCostSettings.length; i++) {
    final s = kFxCostSettings[i];
    if (s.period != frames || (s.rate < 88200) != (rate < 88200)) continue;
    if (best < 0 || distance(i) < distance(best)) best = i;
  }
  return best;
}

/// What [fx] charges, in nanoseconds per frame at [sampleRate] and
/// [period]-frame blocks while it runs: its kind's figure ([kFxKindCostNs]),
/// or at the setting ([fxCostSetting]) for a kind whose work depends on it
/// ([kFxSettingCostNs], [kFxPsolaCostNs]), and for the EQ by the sections
/// that can run with the rows [bound] moved by a control ([kFxEqCostNs]).
/// Outside what was measured the figure only grows: a block under 32 frames
/// charges the 32-frame figure
/// times 32 over its length (a hop quarter or a block's own work lands in
/// every block), and a rate under 44.1 kHz charges a setting kind's 44.1 kHz
/// figure times 44.1 kHz over the rate (its 48 kHz kernel runs more samples
/// a frame). Which instances the rig is charged for, those on and those a
/// control can turn on, is the repository's (`LooperRepository.fxCostNs`,
/// #1723). A hosted plugin charges nothing here; its cost is its own.
int fxEntryCostNs(
  TrackEffect fx, {
  int period = kFxBenchPeriod,
  int sampleRate = kFxBenchRate,
  Set<int> bound = const {},
}) {
  if (fx is! BuiltInEffect) return 0;
  final frames = _perBlock(period);
  final short = frames < 32 ? 32 / frames : 1.0;
  final rate = sampleRate > 0 ? sampleRate : kFxBenchRate;
  final slow = rate < 44100 ? 44100 / rate : 1.0;
  final at = fxCostSetting(sampleRate, period);
  final psola =
      fx.type == TrackEffectType.smartTune ||
      (fx.type == TrackEffectType.octaver && fx.params[3] >= 0.5);
  if (psola) return (kFxPsolaCostNs[at] * short * slow).ceil();
  if (fx.type == TrackEffectType.eq) {
    // Below 48 kHz the kernel refines every design (engine_fx_lx_eq.h), at
    // a rate between the measured ones too: the 44.1 kHz figures.
    final (:base, :section, :match) =
        kFxEqCostNs[rate < 48000 ? fxCostSetting(44100, period) : at];
    final n = fxEqSectionsRunning(fx, bound: bound);
    final ns = n == 0 ? base : base + match + section * (n - 1);
    return (ns * short * slow).ceil();
  }
  final bySetting = kFxSettingCostNs[fx.type];
  if (bySetting != null) return (bySetting[at] * short * slow).ceil();
  return ((kFxKindCostNs[fx.type] ?? 0) * short).ceil();
}

/// What [chain] charges with every entry in it running ([fxEntryCostNs]),
/// in nanoseconds per frame, each with the rows [bound] gives it moved by a
/// control.
int fxChainCostNs(
  Iterable<TrackEffect> chain, {
  int period = kFxBenchPeriod,
  int sampleRate = kFxBenchRate,
  Set<int> Function(TrackEffect fx)? bound,
}) => chain.fold(
  0,
  (sum, fx) =>
      sum +
      fxEntryCostNs(
        fx,
        period: period,
        sampleRate: sampleRate,
        bound: bound?.call(fx) ?? const {},
      ),
);

/// The time set aside for the notes of the instruments (SEG-341), in
/// microseconds of a 667 us block, 32 frames at 48 kHz: 6 % of every block.
/// The effects may never take it, so a rig that fills their budget still
/// plays notes. It is set aside with or without an instrument, so adding one
/// never changes which effects fit.
const int kNotesReserveUs = 40;

/// [kNotesReserveUs] in nanoseconds per frame at [sampleRate].
double _notesReserveNs(int sampleRate) =>
    kNotesReserveUs * 1000 / 32 * 48000 / sampleRate;

/// What the effects and the notes may charge together, in nanoseconds per
/// frame at [sampleRate] and [period]-frame blocks: the budget's share of a
/// frame less the engine's own cost.
int _sharedBudgetNs(int sampleRate, int period) =>
    (kFxBudgetShare * 1e9 / sampleRate).floor() -
    fxBaseNs(sampleRate, period: period);

/// What the effects may charge in all, in nanoseconds per frame, at
/// [sampleRate] and [period]-frame blocks: what they share with the notes
/// less the time set aside for these ([kNotesReserveUs]). The notes run on
/// the callback, so that time counts [kFxSerialFactor] times.
int fxBudgetNs(int sampleRate, {int period = kFxBenchPeriod}) =>
    _sharedBudgetNs(sampleRate, period) -
    (_notesReserveNs(sampleRate) * kFxSerialFactor).ceil();

/// The time the notes of all instruments have, with the instruments' own
/// effects, in nanoseconds per frame, while the rig's effects charge
/// [fxLoad]: what those leave, which counts [kFxSerialFactor] times because
/// the notes run on the callback. Never less than [kNotesReserveUs], also
/// while the effects are over their budget.
int notesRoomNs(
  int fxLoad, {
  required int sampleRate,
  int period = kFxBenchPeriod,
}) {
  final left = (_sharedBudgetNs(sampleRate, period) - fxLoad) / kFxSerialFactor;
  final reserve = _notesReserveNs(sampleRate);
  return (left > reserve ? left : reserve).floor();
}

/// What the engine itself charges the worst block, in nanoseconds per frame
/// at [sampleRate] and [period]-frame blocks: the line through the rate's
/// two measured blocks ([kFxBaseUs]), a fixed part and a part for each
/// frame, at the block up to 64 frames ([_perBlock]).
int fxBaseNs(int sampleRate, {int period = kFxBenchPeriod}) {
  final at32 = fxCostSetting(sampleRate, 32);
  final at64 = fxCostSetting(sampleRate, kFxBenchPeriod);
  final perFrame = (kFxBaseUs[at64] - kFxBaseUs[at32]) / 32;
  final fixed = kFxBaseUs[at32] - 32 * perFrame;
  final frames = _perBlock(period);
  return ((fixed + perFrame * frames) * 1000 / frames).ceil();
}

/// What handing the monitor chains to the effects workers costs the
/// callback's block, in microseconds, by the number of workers (#1515): the
/// wake, the claims and the join (2.5 us a block in the spike), plus the time
/// the workers lose to their late start, shared by every core
/// (docs/plan/2026-10-29-feat-multicore-effects-plan.md, section 7: 70, 81
/// and 97 ns a frame at 64-frame blocks).
const Map<int, double> kFxHandoffUs = {1: 4.48, 2: 5.184, 3: 6.208};

/// What each track's job adds to the callback's own share, in nanoseconds
/// per frame, when the track chains run as jobs (#1729): the mixer records
/// every lane's frame for its track's job, and after the join the callback
/// sums every track onto the outputs, work the monitor jobs' handoff
/// ([kFxHandoffUs]) does not have.
///
/// Set from the app on the console (#1724, build 279, master 29cf36f6d,
/// 48 kHz / 32, two workers), with the rule that what the budget admits
/// must run with no dropout and that it admits one rig fewer than the
/// heaviest that does. Each run was ten minutes on the stage with four
/// takes playing, a take recorded at two minutes and another at seven and
/// a half, and a screen change (Settings, the Device page, back) at five,
/// with nothing traced; the engine's own counters were read from the app's
/// memory. With Ed's Rack on the four inputs, racks on 7 tracks ran with
/// no dropout (40 late periods) and on 8 with none either (144 late
/// periods). So 7 is admitted and 8 refused: a charge from 277 to 441 ns
/// does that, and 300 sits near the low end, the 8 refused by 1.3 %. The
/// work it pays for is per frame, so a longer block spends no more a frame
/// on it; it was run only at 48 kHz / 32.
///
/// The 200 ns it replaces came from `bench_rt_faults` (build 278), which
/// has none of the app's own work on the callback, and the 500 ns before it
/// from #1729's runs on build 238, whose late periods were partly the
/// measurement's (a sampling script that read the sound card's status from
/// /proc once a second).
const int kFxTrackJobNs = 300;

/// What a chain that runs on the callback itself (All tracks and the
/// outputs: [fxLoadNs]'s `serial`) charges for each nanosecond of its own
/// cost, against a chain the workers share, which charges its cost.
///
/// In the app the callback also carries its own work and the transients of
/// recording a take and changing the screen, which the workers do not, so
/// effects that wait their turn on it end a period later than the same
/// effects on a worker. Set from the same runs as [kFxTrackJobNs] (#1724,
/// build 279, 48 kHz / 32, ten minutes each, nothing traced), with Ed's
/// Rack on the four inputs and racks in series on output pair 0's chain:
/// three racks there dropped out once, at the screen change (318 late
/// periods), though the rule before this charged them at 91 %, under the
/// eight tracks' 96 % that ran clean; two ran with no dropout. So one is
/// admitted and two refused: a factor from 1.76 to 3.51 does that, and 2.5
/// sits near the middle. Beside the four input racks and one on the
/// output's chain, racks then fit on two tracks and not on three (98 % and
/// 106 %).
///
/// It was measured only at 48 kHz / 32 and applies at every setting, and
/// with no workers too: there the jobs run on the callback beside the
/// serial chains and charge their cost, as the no-worker runs of #1746
/// measured, while a chain on the callback in the app was only measured
/// with the workers running, so it keeps the factor rather than lose it
/// unmeasured. #1914 is removing the callback's own extra work in the app,
/// after which this is measured again.
const double kFxSerialFactor = 2.5;

/// What the effects charge the audio thread's worst block, in nanoseconds
/// per frame, at [period]-frame blocks with [workers] effects workers
/// beside the callback (#1515): the chains that stay on the callback
/// ([serial], charged [kFxSerialFactor] times their cost) plus the critical
/// path of the [jobs], the chains the workers
/// share: one monitor input's non-empty chain each (#1515), and one track's
/// lanes' and own chains each, when one of them is non-empty (#1729).
///
/// With C cores (the callback and the workers) any greedy claiming finishes
/// the jobs within J/C + (1 - 1/C) p of their release (Graham's bound for
/// list scheduling, in any order), J their sum and p the largest, plus the
/// handoff ([kFxHandoffUs]) and, for each of the jobs that is a track's
/// ([trackJobs] of them), [kFxTrackJobNs]. One job's work never splits
/// across cores, which the second term pays for. With no workers, or fewer
/// than two jobs (the engine then runs them on the callback), it is every
/// chain summed: the rule before #1515. Track chains then run in the
/// mixer's frame loop, and need no charge of their own: on the console
/// (build 274, 48 kHz / 32, no workers) Ed's Racks on 3 and 4 tracks ran
/// as the same racks on the inputs did, and on 5, at 90 % of the budget,
/// with 6 to 9 late periods in 120 s and no xrun (#1746). That is a little
/// heavier than five racks on the inputs and output (none): a share or a
/// rack charge cut reaches the track racks first.
///
/// [throughPath] is set while a track's effects can be heard on the inputs it
/// records (SEG-125): the longest such track's job plus the largest job among
/// its inputs. The track's job then waits for the inputs' jobs, so p is that
/// path when it is longer than the largest job. With no workers the tracks'
/// chains then run as jobs too, and charge [kFxTrackJobNs] each. This follows
/// from the bound and has not been measured on the console.
int fxLoadNs({
  required int serial,
  required Iterable<int> jobs,
  int workers = 0,
  int period = kFxBenchPeriod,
  int trackJobs = 0,
  int? throughPath,
}) {
  // Every chain is a job, a free one too (a hosted plugin, a rack of
  // passthroughs): the engine releases a round for it all the same.
  final costs = jobs.toList();
  final sum = costs.fold(0, (a, b) => a + b);
  final onCallback = (serial * kFxSerialFactor).ceil();
  final handoffUs = kFxHandoffUs[workers > 3 ? 3 : workers];
  if (handoffUs == null) {
    final waiting = throughPath == null ? 0 : trackJobs * kFxTrackJobNs;
    return onCallback + waiting + sum;
  }
  if (costs.length < 2) return onCallback + sum;
  final cores = workers + 1;
  final largest = [...costs, ?throughPath].reduce((a, b) => a > b ? a : b);
  final handoff = (handoffUs * 1000 / _perBlock(period)).ceil();
  final path = (sum + (cores - 1) * largest + cores - 1) ~/ cores;
  return onCallback + handoff + trackJobs * kFxTrackJobNs + path;
}

/// The frames a per-block cost spreads over: the block below the bench's
/// 64, where a hop quarter and the engine's fixed work land in every
/// block; the bench's 64 above it, where a longer block runs several hop
/// stages and mixes proportionally more (engine_fx.h, LE_PV_HOP).
int _perBlock(int period) =>
    period > 0 && period < kFxBenchPeriod ? period : kFxBenchPeriod;
