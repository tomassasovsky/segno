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

  /// Whether [value] is one of its times.
  bool has(num value) => _stepOf(value) != null;

  /// The step [value] is at. Throws for a time this unit does not have.
  int stepOf(num value) =>
      _stepOf(value) ??
      (throw FormatException('Not a Fade time in $name', value));

  int? _stepOf(num value) {
    final step = switch (this) {
      loops => _passes.indexOf(value.toDouble()),
      seconds => value % 500 == 0 ? value ~/ 500 - 1 : -1,
    };
    return step < 0 || step >= steps ? null : step;
  }
}
