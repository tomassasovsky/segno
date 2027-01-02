import 'package:companion_ui/src/theme/companion_scale.dart';
import 'package:material_ui/material_ui.dart';

/// The text styles of the design beside those of the [TextTheme]. A value has
/// digits of one width, so it does not dance while it changes.
class CompanionType extends ThemeExtension<CompanionType> {
  /// The styles at [scale].
  new(CompanionScale scale)
    : page = _style(scale(28), FontWeight.w700, -.8, 1.15),
      dialog = _style(scale(24), FontWeight.w700, -.3, 1.15),
      name = _style(scale(17), FontWeight.w600),
      button = _style(scale(16), FontWeight.w600),
      play = _style(scale(17), FontWeight.w600),
      step = _style(scale(21), FontWeight.w700),
      label = _style(scale(16), FontWeight.w500),
      small = _style(scale(14), FontWeight.w500),
      caption = _style(scale(13), FontWeight.w500),
      field = _style(scale(19), FontWeight.w500),
      stepped = _number(scale(17), FontWeight.w600),
      value = _number(scale(16), FontWeight.w600),
      level = _number(scale(16), FontWeight.w700),
      sliderName = _style(scale(16), FontWeight.w600),
      sliderValue = _number(scale(17), FontWeight.w700),
      faderValue = _number(
        scale(23),
        FontWeight.w700,
      ).copyWith(letterSpacing: scale(-.23)),
      panValue = _number(scale(15), FontWeight.w700);

  static TextStyle _style(
    double size,
    FontWeight weight, [
    double spacing = 0,
    double height = 1.35,
  ]) => TextStyle(
    fontFamily: 'Inter',
    package: 'companion_ui',
    fontSize: size,
    fontWeight: weight,
    letterSpacing: spacing,
    height: height,
  );

  static TextStyle _number(double size, FontWeight weight) => _style(
    size,
    weight,
  ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

  /// The title of a page, such as the track whose pedals it shows.
  final TextStyle page;

  /// The title of a dialog.
  final TextStyle dialog;

  /// The name of a track, a song or a take.
  final TextStyle name;

  /// The words on a button.
  final TextStyle button;

  /// The word on the button that starts and stops the music.
  final TextStyle play;

  /// The signs of a stepper.
  final TextStyle step;

  /// The name of a slider or a knob.
  final TextStyle label;

  /// What a small slider and the line under a title write in.
  final TextStyle small;

  /// Under a name.
  final TextStyle caption;

  /// What is typed.
  final TextStyle field;

  /// The number of a stepper and of a knob.
  final TextStyle stepped;

  /// A number beside a text.
  final TextStyle value;

  /// A number that stands out.
  final TextStyle level;

  /// The name of a slider.
  final TextStyle sliderName;

  /// The value of a slider.
  final TextStyle sliderValue;

  /// The level over a fader.
  final TextStyle faderValue;

  /// The place over a small pan.
  final TextStyle panValue;

  // One look: only the scale differs, and that makes a new set.
  @override
  CompanionType copyWith() => this;

  @override
  CompanionType lerp(CompanionType? other, double t) =>
      other == null || t < .5 ? this : other;
}
