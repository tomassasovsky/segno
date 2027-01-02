import 'package:companion_ui/src/theme/companion_colors.dart';
import 'package:companion_ui/src/theme/companion_layout.dart';
import 'package:companion_ui/src/theme/companion_scale.dart';
import 'package:companion_ui/src/theme/companion_slider_look.dart';
import 'package:companion_ui/src/theme/companion_spacing.dart';
import 'package:companion_ui/src/theme/companion_theme.dart';
import 'package:companion_ui/src/theme/companion_type.dart';
import 'package:material_ui/material_ui.dart';

/// The design's tokens, from the theme.
extension CompanionLook on BuildContext {
  /// The colours.
  CompanionColors get colors => Theme.of(this).extension<CompanionColors>()!;

  /// The text styles beside those of the [TextTheme].
  CompanionType get type => Theme.of(this).extension<CompanionType>()!;

  /// The distances and the corners.
  CompanionSpacing get spacing => Theme.of(this).extension<CompanionSpacing>()!;

  /// How the sliders are drawn and how they move.
  CompanionSliderLook get sliderLook =>
      Theme.of(this).extension<CompanionSliderLook>()!;

  /// Makes a size of the design larger on a large screen.
  CompanionScale get scale => Theme.of(this).extension<CompanionScale>()!;

  /// Whether pages show two things side by side ([kWideWidth],
  /// [kWideHeight]).
  bool get isWide {
    final size = MediaQuery.sizeOf(this);
    return size.width >= kWideWidth && size.height >= kWideHeight;
  }

  /// Whether this device asks for less motion.
  bool get isStill =>
      MediaQuery.disableAnimationsOf(this) || MediaQuery.reduceMotionOf(this);
}

/// Gives [child] the theme at the scale of the screen. It goes above the
/// navigator, so dialogs have it too.
class CompanionScaled extends StatefulWidget {
  /// Creates a [CompanionScaled].
  const new({required this.child, super.key});

  /// What is in it.
  final Widget child;

  @override
  State<CompanionScaled> createState() => _CompanionScaledState();
}

class _CompanionScaledState extends State<CompanionScaled> {
  double _factor = 1;
  ThemeData _theme = companionTheme;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scale = CompanionScale.forWidth(MediaQuery.widthOf(context));
    // Kept while the scale is the same: a new theme rebuilds every page.
    if (scale.factor == _factor) return;
    _factor = scale.factor;
    _theme = companionThemeAt(scale);
  }

  @override
  Widget build(BuildContext context) =>
      Theme(data: _theme, child: widget.child);
}
