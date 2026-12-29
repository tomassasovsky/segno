import 'dart:math' as math;

import 'package:equatable/equatable.dart';
import 'package:looper_repository/src/models/looper_values.dart';

/// The per-input capture setup the accepted Audio routing pages edit
/// (Mono input · Pan & trim, Stereo pair · Balance & trim): appliance-wide
/// like the input names. A session carries only the pans: trims and pairs
/// describe what is plugged in and stay as they are when one is opened
/// (SEG-204).
///
/// Inputs are sources, `0`-based. Trim and stereo pairs are physical: they
/// key hardware channels below [kMaxChannels]. Pan keys any source below
/// [kMaxSources], so an instrument source (#1197) has its pan here too, as
/// every live input does. A stereo pair is two adjacent
/// jacks, the even lower one Left and the odd upper one Right (jacks 1/2,
/// 3/4 ... 17/18 in the pen's numbering); [pairs] holds the lower member of
/// every pair with the pair's balance. A paired input has no pan of its own:
/// the pair's balance attenuates one side relative to the other, and each
/// member keeps its own trim. Unlinking restores the members' former pans.
class InputSetup extends Equatable {
  /// Creates an [InputSetup].
  new({
    Map<int, double> trimDb = const {},
    Map<int, double> pan = const {},
    Map<int, double> pairs = const {},
  }) : trimDb = Map.unmodifiable(trimDb),
       pan = Map.unmodifiable(pan),
       pairs = Map.unmodifiable(pairs);

  /// An untouched setup with immutable empty maps.
  const new empty() : trimDb = const {}, pan = const {}, pairs = const {};

  /// Complete structural validation before application or session replacement.
  bool get isValid =>
      trimDb.entries.every(
        (e) =>
            e.key >= 0 &&
            e.key < kMaxChannels &&
            e.value.isFinite &&
            e.value >= kMinInputTrimDb &&
            e.value <= kMaxInputTrimDb,
      ) &&
      pan.entries.every(
        (e) =>
            e.key >= 0 &&
            e.key < kMaxSources &&
            e.value.isFinite &&
            e.value >= -1 &&
            e.value <= 1,
      ) &&
      pairs.entries.every(
        (e) =>
            e.key >= 0 &&
            e.key < kMaxChannels - 1 &&
            e.key.isEven &&
            e.value.isFinite &&
            e.value >= -1 &&
            e.value <= 1,
      );

  /// Capture trim per input, in dB (absent = unity). Clamped to
  /// [kMinInputTrimDb]..[kMaxInputTrimDb] by the repository.
  final Map<int, double> trimDb;

  /// Pan per mono source, an instrument's included, `-1` (left) .. `1`
  /// (right) (absent = centre). Kept
  /// for a paired input too, so unlinking brings it back.
  final Map<int, double> pan;

  /// The balance of every stereo pair, keyed by the pair's lower (Left)
  /// member: `-1` favours Left, `1` favours Right, `0` is even.
  final Map<int, double> pairs;

  /// The lower member of the pair [input] belongs to, or `null` when it is a
  /// mono input.
  int? pairOf(int input) {
    final lower = input.isEven ? input : input - 1;
    return pairs.containsKey(lower) ? lower : null;
  }

  /// [input], or both inputs of the pair it is in, the lower first: a pair is
  /// one input to the player, and its lower one's settings are on show.
  List<int> membersOf(int input) {
    final lower = pairOf(input);
    return lower == null ? [input] : [lower, lower + 1];
  }

  /// Whether [input] is the Left (lower) member of a pair.
  bool isPairLeft(int input) => input.isEven && pairs.containsKey(input);

  /// Whether [input] is the Right (upper) member of a pair.
  bool isPairRight(int input) => input.isOdd && pairs.containsKey(input - 1);

  /// [input]'s trim in dB, unity when unset.
  double trimDbOf(int input) => trimDb[input] ?? 0;

  /// [input]'s pan, centre when unset.
  double panOf(int input) => pan[input] ?? 0;

  /// The balance of the pair [input] belongs to, even when unset or mono.
  double balanceOf(int input) {
    final lower = pairOf(input);
    return lower == null ? 0 : pairs[lower] ?? 0;
  }

  /// Where [input]'s signal sits in the stereo image as the engine is told
  /// it: a pair member is hard on its own side, a mono input follows its pan.
  double effectivePanOf(int input) {
    if (isPairLeft(input)) return -1;
    if (isPairRight(input)) return 1;
    return panOf(input);
  }

  /// The gain the pair's balance gives [input]'s side: the favoured side
  /// stays at unity and the other falls on the same quarter-sine as the
  /// engine's pan law, so a balance of `1` silences Left. `1` for a mono
  /// input.
  double balanceGainOf(int input) {
    final lower = pairOf(input);
    if (lower == null) return 1;
    final balance = (pairs[lower] ?? 0).clamp(-1.0, 1.0);
    final left = input == lower;
    final far = left ? math.max(balance, 0) : math.max(-balance, 0);
    return far >= 1 ? 0 : math.cos(far * math.pi / 2);
  }

  /// A copy with [input]'s trim at [db] (unity drops the entry).
  InputSetup withTrim(int input, double db) {
    final trims = Map<int, double>.of(trimDb);
    if (db == 0) {
      trims.remove(input);
    } else {
      trims[input] = db;
    }
    return copyWith(trimDb: trims);
  }

  /// A copy with mono [input]'s pan at [pan] (centre drops the entry).
  InputSetup withPan(int input, double pan) {
    final pans = Map<int, double>.of(this.pan);
    if (pan == 0) {
      pans.remove(input);
    } else {
      pans[input] = pan;
    }
    return copyWith(pan: pans);
  }

  /// A copy with every instrument source centred: what a session loads.
  /// Nothing on the console sets an instrument's pan by hand, so one a
  /// session saved would play off-centre with no way back.
  InputSetup withInstrumentsCentred() => copyWith(
    pan: {
      for (final MapEntry(:key, :value) in pan.entries)
        if (key < kInstrumentSourceBase) key: value,
    },
  );

  /// A copy whose instruments sit where [live] has them. An instrument
  /// belongs to the console, not to the audio interface this is saved for.
  InputSetup withInstrumentPansOf(InputSetup live) => copyWith(
    pan: {
      ...withInstrumentsCentred().pan,
      for (final MapEntry(:key, :value) in live.pan.entries)
        if (key >= kInstrumentSourceBase) key: value,
    },
  );

  /// A copy with the pair whose lower member is [input] linked (at an even
  /// balance, or the balance it had) or unlinked.
  InputSetup withPair(int input, {required bool paired}) {
    final next = Map<int, double>.of(pairs);
    if (paired) {
      next.putIfAbsent(input, () => 0);
    } else {
      next.remove(input);
    }
    return copyWith(pairs: next);
  }

  /// A copy with the pair whose lower member is [input] at [balance].
  InputSetup withBalance(int input, double balance) =>
      copyWith(pairs: Map<int, double>.of(pairs)..[input] = balance);

  /// Returns a copy with the given overrides.
  InputSetup copyWith({
    Map<int, double>? trimDb,
    Map<int, double>? pan,
    Map<int, double>? pairs,
  }) => InputSetup(
    trimDb: trimDb ?? this.trimDb,
    pan: pan ?? this.pan,
    pairs: pairs ?? this.pairs,
  );

  @override
  List<Object?> get props => [trimDb, pan, pairs];
}
