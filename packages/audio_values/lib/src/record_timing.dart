/// Musical quantization and click granularity.
///
/// The note values are absolute: a [quarter] is a quarter note regardless of
/// the time signature, since the grid's beat unit is the signature's
/// denominator note.
enum GridDivision {
  /// No quantization grid (default).
  off,

  /// One bar.
  bar,

  /// A half note.
  half,

  /// A quarter note.
  quarter,

  /// An eighth note.
  eighth,

  /// A sixteenth note.
  sixteenth;

  /// The integer persisted for this division.
  int get code => switch (this) {
    GridDivision.off => 0,
    GridDivision.bar => 1,
    GridDivision.half => 2,
    GridDivision.quarter => 3,
    GridDivision.eighth => 4,
    GridDivision.sixteenth => 5,
  };

  /// The division for a persisted [code]. Unknown codes read as [off].
  static GridDivision fromCode(int code) => switch (code) {
    0 => GridDivision.off,
    1 => GridDivision.bar,
    2 => GridDivision.half,
    3 => GridDivision.quarter,
    4 => GridDivision.eighth,
    5 => GridDivision.sixteenth,
    _ => GridDivision.off,
  };
}

/// When a record or overdub request over an existing loop takes effect: the
/// one product setting the engine's quantize gate and musical division pair
/// map to.
///
/// [immediately] is the gate off; every other value is the gate on with the
/// division that names it: [loopStart] waits for the loop top only, the rest
/// wait for the next boundary of that note value on the loop-locked grid.
enum RecordTiming {
  /// The press acts now.
  immediately,

  /// The press waits for the next loop top.
  loopStart,

  /// The next bar boundary.
  bar,

  /// The next half note.
  half,

  /// The next quarter note.
  quarter,

  /// The next eighth note.
  eighth,

  /// The next sixteenth note.
  sixteenth;

  /// The timing a quantize gate and [division] pair mean.
  static RecordTiming of({
    required bool quantize,
    required GridDivision division,
  }) {
    if (!quantize) return RecordTiming.immediately;
    return switch (division) {
      GridDivision.off => RecordTiming.loopStart,
      GridDivision.bar => RecordTiming.bar,
      GridDivision.half => RecordTiming.half,
      GridDivision.quarter => RecordTiming.quarter,
      GridDivision.eighth => RecordTiming.eighth,
      GridDivision.sixteenth => RecordTiming.sixteenth,
    };
  }

  /// Whether the press waits at all (the quantize gate).
  bool get quantize => this != RecordTiming.immediately;

  /// The musical division the press waits for; [GridDivision.off] for the
  /// loop top only, and for [immediately] (where the gate is off anyway).
  GridDivision get division => switch (this) {
    RecordTiming.immediately || RecordTiming.loopStart => GridDivision.off,
    RecordTiming.bar => GridDivision.bar,
    RecordTiming.half => GridDivision.half,
    RecordTiming.quarter => GridDivision.quarter,
    RecordTiming.eighth => GridDivision.eighth,
    RecordTiming.sixteenth => GridDivision.sixteenth,
  };

  /// A stable integer for persistence (declaration order; `0` is
  /// [immediately]).
  int get code => index;

  /// The timing for a persisted [code]; `null` for an unknown or absent one.
  static RecordTiming? fromCode(int? code) =>
      code != null && code >= 0 && code < RecordTiming.values.length
      ? RecordTiming.values[code]
      : null;

  /// The timing for a persisted [name]; `null` for an unknown or absent one.
  static RecordTiming? fromName(String? name) {
    for (final value in RecordTiming.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}
