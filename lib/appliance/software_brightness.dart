import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/display_brightness_levels.dart';

/// Multiplies RGB by [brightness] (`kMinShownBrightness..1`). Identity at
/// `1.0`.
ColorFilter softwareBrightnessFilter(double brightness) {
  final b = brightness.clamp(kMinShownBrightness, 1.0);
  return ColorFilter.matrix(<double>[
    b,
    0,
    0,
    0,
    0,
    0,
    b,
    0,
    0,
    0,
    0,
    0,
    b,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ]);
}

/// Applies [softwareBrightnessFilter] when [brightness] is below full.
///
/// The filter comes and goes as the level crosses full (a panel set to 100%
/// that idle-dims, then wakes), and [child] keeps its state through it: it is
/// reparented under a global key rather than rebuilt, so the app below (the
/// navigator and every open page) is never remounted by a brightness change.
class SoftwareBrightness extends StatefulWidget {
  /// Creates a [SoftwareBrightness] wrapper.
  const new({required this.brightness, required this.child, super.key});

  /// Dim level in `kMinShownBrightness..1` (`1` = no filter).
  final double brightness;

  /// Subtree to dim.
  final Widget child;

  @override
  State<SoftwareBrightness> createState() => _SoftwareBrightnessState();
}

class _SoftwareBrightnessState extends State<SoftwareBrightness> {
  final GlobalKey _child = GlobalKey(debugLabel: 'SoftwareBrightness');

  @override
  Widget build(BuildContext context) {
    final child = KeyedSubtree(key: _child, child: widget.child);
    if (widget.brightness >= 1.0) return child;
    return ColorFiltered(
      colorFilter: softwareBrightnessFilter(widget.brightness),
      child: child,
    );
  }
}
