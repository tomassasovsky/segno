import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/view/pedal_setup/expression_position_panel.dart';

/// A picture of the kind of pedal plugged into a CTRL jack, fitted into the
/// space it is given.
///
/// The artwork is generated and unbranded: it depicts a CATEGORY of pedal, not
/// a product anyone can buy and not the Segno faceplate.
class ExternalPedalArt extends StatelessWidget {
  /// Creates an [ExternalPedalArt].
  const new({required this.type, super.key});

  /// Which pedal to draw.
  final ExternalJackType type;

  /// Each switch artwork, and where its switches and indicators are,
  /// measured in the source raster and expressed in its own pixels.
  static const Map<ExternalJackType, ExternalPedalArtwork> artwork = {
    ExternalJackType.singleSwitch: ExternalPedalArtwork(
      asset: 'assets/hardware/external_single.webp',
      size: Size(1024, 1536),
      switches: [Offset(511.5, 775.5)],
      indicators: [Offset(512, 468)],
    ),
    ExternalJackType.dualSwitch: ExternalPedalArtwork(
      asset: 'assets/hardware/external_dual.webp',
      size: Size(1672, 941),
      switches: [Offset(402.5, 485.5), Offset(1265.5, 485.5)],
      indicators: [Offset(405, 285), Offset(1265, 285)],
    ),
  };

  @override
  Widget build(BuildContext context) => Image.asset(
    artwork[type]?.asset ?? ExpressionPositionPanel.asset,
    fit: BoxFit.contain,
    excludeFromSemantics: true,
  );
}

/// One artwork and the geometry measured in it.
class ExternalPedalArtwork {
  /// Creates an [ExternalPedalArtwork].
  const new({
    required this.asset,
    required this.size,
    required this.switches,
    required this.indicators,
  });

  /// The bundled picture.
  final String asset;

  /// The source raster's own size; every offset below is in its pixels.
  final Size size;

  /// The centre of each switch, left to right.
  final List<Offset> switches;

  /// The centre of each contact indicator.
  final List<Offset> indicators;
}
