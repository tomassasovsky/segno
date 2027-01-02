import 'package:audio_values/src/click_mode.dart';

/// How a first loop with a set length ends.
enum FirstLoopEnd {
  /// After its bars.
  byItself,

  /// By a press, for want of a tempo.
  needsTempo,

  /// By a press, for want of the click.
  needsClick,

  /// By a press: loops do not follow the tempo.
  byPress;

  /// What the engine does: it ends the loop itself when loops follow the
  /// tempo ([follows]), there is one ([timed]) and the [click] is not off.
  /// The click is null while the console does not know it.
  static FirstLoopEnd of({
    required bool follows,
    required bool timed,
    required ClickMode? click,
  }) => !follows
      ? byPress
      : !timed
      ? needsTempo
      : click == null || click == ClickMode.off
      ? needsClick
      : byItself;
}
