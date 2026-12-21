import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// The SetupPedals board's drawing of the console's ten pedals: the front row
/// of eight, CLEAR and BANK raised behind UNDO and MODE, each with its light
/// over it as the pedal board lights it now, and the selected one ringed.
class PedalBoardDrawing extends StatelessWidget {
  /// Creates a [PedalBoardDrawing].
  const new({
    required this.frame,
    required this.selected,
    required this.bank,
    required this.onSelect,
    super.key,
  });

  /// The frame the pedal board was last sent; null before the first.
  final PedalStateFrame? frame;

  /// The ringed pedal, or null while a CTRL jack is being edited.
  final PedalButton? selected;

  /// The bank the track pedals are named and edited in.
  final int bank;

  /// Selects a pedal.
  final ValueChanged<PedalButton> onSelect;

  /// The drawing's size on the board.
  static const Size size = Size(1060, 440);

  /// Where the first pedal starts, and how far apart two pedals start.
  static const double _left = 30;
  static const double _step = 128;

  /// The tops of the raised row and of the front row.
  static const double _rearTop = 50;
  static const double _frontTop = 270;

  static const List<PedalButton> _front = [
    PedalButton.recPlay,
    PedalButton.stop,
    PedalButton.undo,
    PedalButton.mode,
    PedalButton.track1,
    PedalButton.track2,
    PedalButton.track3,
    PedalButton.track4,
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // CLEAR stands behind UNDO and BANK behind MODE.
    final rear = [
      (PedalButton.clear, 2, l10n.setupPedalsBehindUndo),
      (PedalButton.bank, 3, l10n.setupPedalsBehindMode),
    ];
    return SizedBox.fromSize(
      size: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (button, column, _) in rear)
            Positioned(
              left: _left + column * _step - _BoardPedal.ringOut,
              top: _rearTop - _BoardPedal.ledRise,
              child: _BoardPedal(drawing: this, button: button),
            ),
          for (final (column, button) in _front.indexed)
            Positioned(
              left: _left + column * _step - _BoardPedal.ringOut,
              top: _frontTop - _BoardPedal.ledRise,
              child: _BoardPedal(drawing: this, button: button),
            ),
          for (final (_, column, caption) in rear)
            Positioned(
              left: _left + column * _step,
              width: _BoardPedal.width,
              // The caption's baseline is 232 down the drawing.
              top: 232 - 16,
              child: Text(
                caption,
                textAlign: TextAlign.center,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
                style: const TextStyle(
                  fontSize: 16,
                  height: 1.25,
                  color: SetupPalette.dim,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One pedal on the drawing: its light, its body and the label on its cap,
/// with the ring while it is selected. A finger on it dims it at once.
class _BoardPedal extends StatelessWidget {
  const new({required this.drawing, required this.button});

  final PedalBoardDrawing drawing;
  final PedalButton button;

  static const double width = 104;
  static const double height = 150;

  /// How far the ring sits outside the body: 6 to its middle, plus half of
  /// its 4 px stroke.
  static const double ringOut = 8;

  /// How far over the body the light starts.
  static const double ledRise = 26;

  /// The light's size, centred over the body.
  static const Size _led = Size(60, 10);

  /// The cap's ground, under the label.
  static const Color _capGround = Color(0xFF0B0B0E);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final PedalBoardDrawing(:frame, :selected, :bank, :onSelect) = drawing;
    final channel = pedalTrackChannel(button, bank);
    final isSelected = button == selected;
    // A draft bank is not a performance bank change: a track pedal shows its
    // light only while the board shows the bank being edited.
    final lit =
        (frame?.isLit(button) ?? false) &&
        (channel == null || frame?.activeBank == bank);
    final ledColor = lit ? frame!.colorFor(button) : null;
    return Semantics(
      button: true,
      selected: isSelected,
      label: pedalSwitchLabel(l10n, button, bank),
      excludeSemantics: true,
      child: SetupFocusable(
        key: Key('pedal_setup_cap_${button.name}'),
        onActivate: () => onSelect(button),
        child: SizedBox(
          width: width + 2 * ringOut,
          height: ledRise + height + ringOut,
          child: Stack(
            children: [
              Positioned(
                left: ringOut + (width - _led.width) / 2,
                top: 0,
                width: _led.width,
                height: _led.height,
                child: DecoratedBox(
                  key: Key('pedal_setup_led_${button.name}'),
                  decoration: BoxDecoration(
                    color: ledColor == null
                        ? SetupPalette.switchOff
                        : Color.fromARGB(
                            255,
                            ledColor.r,
                            ledColor.g,
                            ledColor.b,
                          ),
                    borderRadius: BorderRadius.circular(5),
                  ),
                ),
              ),
              if (isSelected)
                Positioned(
                  left: 0,
                  top: ledRise - ringOut,
                  width: width + 2 * ringOut,
                  height: height + 2 * ringOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: SetupPalette.focus, width: 4),
                    ),
                  ),
                ),
              Positioned(
                left: ringOut,
                top: ledRise,
                width: width,
                height: height,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: SetupPalette.track,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: SetupPalette.trackFill,
                      width: 2,
                      strokeAlign: BorderSide.strokeAlignCenter,
                    ),
                  ),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: Container(
                      margin: const EdgeInsets.only(top: 12),
                      width: width - 24,
                      height: 34,
                      decoration: BoxDecoration(
                        color: _capGround,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        _label(channel),
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.visible,
                        style: const TextStyle(
                          fontFamily: SurfaceTheme.displayFont,
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: SetupPalette.ink,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// What the cap says: the plate's own words, or the track the pedal
  /// drives in the bank shown (5 to 8 in bank B).
  String _label(int? channel) {
    if (channel != null) return '${channel + 1}';
    return switch (button) {
      PedalButton.recPlay => 'REC/PLAY',
      _ => pedalButtonLegend(button),
    };
  }
}
