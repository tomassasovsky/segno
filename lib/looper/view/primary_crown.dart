import 'package:material_ui/material_ui.dart';
import 'package:segno/common/pen_icons.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// The primary-track crown, drawn as the pen draws it. A readout: it names
/// the track as primary for a screen reader and takes no tap.
class PrimaryCrown extends StatelessWidget {
  /// Creates a [PrimaryCrown] [size] wide.
  const new({required this.size, super.key});

  /// The glyph's width; the crown is wider than tall.
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: context.l10n.a11yTrackPrimary,
    child: PenIconView(
      icon: PenIcon.crown,
      size: size,
      color: context.surface.textPrimary,
    ),
  );
}
