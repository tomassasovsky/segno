import 'package:meta/meta.dart';

/// What a Fade time counts in (SEG-192). The console keeps the choice: no
/// session changes it.
enum FadeUnit {
  /// Passes of the track's own loop: 0.25 to 8.
  loops(steps: 6, initial: 1),

  /// Milliseconds: 500 to 30000, by 500.
  seconds(steps: 60, initial: 4000);

  new({required this.steps, required this.initial});

  /// How many times there are to choose from, shortest first.
  final int steps;

  /// The time a fresh Default has.
  final num initial;

  /// The unit that is not this one.
  FadeUnit get other => this == loops ? seconds : loops;

  static const _passes = <double>[0.25, 0.5, 1, 2, 4, 8];

  /// The time at [step], from 0 to [steps] - 1.
  num at(int step) => switch (this) {
    loops => _passes[step],
    seconds => 500 + 500 * RangeError.checkValueInInterval(step, 0, steps - 1),
  };

  /// The step [value] is at. Throws for a time this unit does not have.
  int stepOf(num value) {
    final step = switch (this) {
      loops => _passes.indexOf(value.toDouble()),
      seconds => value % 500 == 0 ? value ~/ 500 - 1 : -1,
    };
    if (step < 0 || step >= steps) {
      throw FormatException('Not a Fade time in $name', value);
    }
    return step;
  }
}

/// Confirmed setup for the next Fade gesture, independent of running envelopes.
///
/// Each unit keeps times of its own, so switching between them loses neither.
@immutable
class FadeDurations {
  /// Validates and detaches exact times and Custom membership.
  factory({
    FadeUnit unit = FadeUnit.loops,
    int defaultMs = 4000,
    Map<int, int> overrides = const {},
    double defaultPasses = 1,
    Map<int, double> passOverrides = const {},
  }) {
    FadeUnit.seconds.stepOf(defaultMs);
    overrides.values.forEach(FadeUnit.seconds.stepOf);
    FadeUnit.loops.stepOf(defaultPasses);
    passOverrides.values.forEach(FadeUnit.loops.stepOf);
    overrides.keys.forEach(_validateChannel);
    passOverrides.keys.forEach(_validateChannel);
    return FadeDurations._(
      unit,
      defaultMs,
      Map.unmodifiable(overrides),
      defaultPasses,
      Map.unmodifiable(passOverrides),
    );
  }

  const new _(
    this.unit,
    this.defaultMs,
    this.overrides,
    this.defaultPasses,
    this.passOverrides,
  );

  /// Decodes a complete record without coercing invalid stored values. A
  /// record from before SEG-192 has times in seconds only: it keeps them, and
  /// the rest is as on a fresh console.
  factory fromJson(Object? value) {
    if (value is! Map<String, dynamic> || value['defaultMs'] is! int) {
      throw const FormatException('Invalid Fade duration record');
    }
    final unit = value['unit'] ?? FadeUnit.loops.name;
    final passes = value['defaultPasses'] ?? 1;
    if (passes is! num || !FadeUnit.values.any((u) => u.name == unit)) {
      throw const FormatException('Invalid Fade duration record');
    }
    return FadeDurations(
      unit: FadeUnit.values.byName(unit as String),
      defaultMs: value['defaultMs'] as int,
      overrides: _decodeOverrides<int>(value['overrides']),
      defaultPasses: passes.toDouble(),
      passOverrides: _decodeOverrides<num>(
        value['passOverrides'] ?? const <String, dynamic>{},
      ).map((channel, passes) => MapEntry(channel, passes.toDouble())),
    );
  }

  static Map<int, T> _decodeOverrides<T extends num>(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Invalid Fade duration record');
    }
    final overrides = <int, T>{};
    for (final MapEntry(:key, :value) in value.entries) {
      final channel = int.tryParse(key);
      if (channel == null || '$channel' != key || value is! T) {
        throw const FormatException('Invalid Fade duration override');
      }
      overrides[channel] = value;
    }
    return overrides;
  }

  /// Declared setup for an absent local record.
  static const defaults = FadeDurations._(FadeUnit.loops, 4000, {}, 1, {});

  /// The unit in use.
  final FadeUnit unit;

  /// Full-travel milliseconds inherited by tracks without an explicit
  /// override, in [FadeUnit.seconds].
  final int defaultMs;

  /// Sparse explicit Custom milliseconds, including choices equal to Default.
  final Map<int, int> overrides;

  /// Full-travel loop passes inherited by tracks without an explicit override,
  /// in [FadeUnit.loops].
  final double defaultPasses;

  /// Sparse explicit Custom loop passes, including choices equal to Default.
  final Map<int, double> passOverrides;

  Map<int, num> get _custom => switch (unit) {
    FadeUnit.loops => passOverrides,
    FadeUnit.seconds => overrides,
  };

  /// The time in [unit] of one physical track slot, or of Default (null).
  num valueOf(int? channel) {
    if (channel != null) _validateChannel(channel);
    return _custom[channel] ??
        switch (unit) {
          FadeUnit.loops => defaultPasses,
          FadeUnit.seconds => defaultMs,
        };
  }

  /// Which of [unit]'s steps [valueOf] is.
  int stepOf(int? channel) => unit.stepOf(valueOf(channel));

  /// The time [channel] has of its own in [unit], or null when it uses
  /// Default.
  num? customOf(int channel) => _custom[channel];

  /// These times counted in [unit].
  FadeDurations withUnit(FadeUnit unit) =>
      FadeDurations._(unit, defaultMs, overrides, defaultPasses, passOverrides);

  /// These times with [value], in [unit], for Default (null [channel]) or one
  /// track; a null value puts the track back on Default.
  FadeDurations withValue(int? channel, num? value) {
    if (channel != null) _validateChannel(channel);
    if (value != null) unit.stepOf(value);
    if (channel == null && value == null) {
      throw const FormatException('Fade Default needs a duration');
    }
    final loops = unit == FadeUnit.loops;
    if (channel == null) {
      return FadeDurations(
        unit: unit,
        defaultMs: loops ? defaultMs : value!.toInt(),
        overrides: overrides,
        defaultPasses: loops ? value!.toDouble() : defaultPasses,
        passOverrides: passOverrides,
      );
    }
    return FadeDurations(
      unit: unit,
      defaultMs: defaultMs,
      overrides: loops ? overrides : _with(overrides, channel, value?.toInt()),
      defaultPasses: defaultPasses,
      passOverrides: loops
          ? _with(passOverrides, channel, value?.toDouble())
          : passOverrides,
    );
  }

  static Map<int, T> _with<T>(Map<int, T> base, int channel, T? value) => {
    for (final entry in base.entries)
      if (entry.key != channel) entry.key: entry.value,
    channel: ?value,
  };

  /// Complete single-record representation.
  Map<String, dynamic> toJson() => {
    'unit': unit.name,
    'defaultMs': defaultMs,
    'overrides': {
      for (final entry in overrides.entries) '${entry.key}': entry.value,
    },
    'defaultPasses': defaultPasses,
    'passOverrides': {
      for (final entry in passOverrides.entries) '${entry.key}': entry.value,
    },
  };

  static void _validateChannel(int channel) {
    if (channel < 0 || channel > 7) {
      throw const FormatException('Fade track must be 0–7');
    }
  }

  @override
  bool operator ==(Object other) =>
      other is FadeDurations &&
      unit == other.unit &&
      defaultMs == other.defaultMs &&
      _mapEquals(overrides, other.overrides) &&
      defaultPasses == other.defaultPasses &&
      _mapEquals(passOverrides, other.passOverrides);

  @override
  int get hashCode => Object.hash(
    unit,
    defaultMs,
    _mapHash(overrides),
    defaultPasses,
    _mapHash(passOverrides),
  );
}

bool _mapEquals<T>(Map<int, T> a, Map<int, T> b) =>
    a.length == b.length &&
    a.entries.every((entry) => b[entry.key] == entry.value);

int _mapHash<T>(Map<int, T> values) => Object.hashAllUnordered(
  values.entries.map((entry) => Object.hash(entry.key, entry.value)),
);
