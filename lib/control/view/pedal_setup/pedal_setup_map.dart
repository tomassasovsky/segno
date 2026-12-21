import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/view/console_pedal_layout.dart';
import 'package:segno/control/view/pedal_setup/pedal_hardware_face.dart';
import 'package:segno/control/view/pedal_setup/pedal_jack_tile.dart';
import 'package:segno/theme/theme.dart';

/// The plate, to scale, with the switch being edited marked on it.
///
/// The map stays on screen the whole time the setup is open, which is the
/// whole point of the accepted layout: the question a performer is answering
/// is "what should THAT switch do", and that switch is a position under a
/// foot, not a row in a list.
///
/// The hit-test bounds include the raised rear row and LEDs. The pedal
/// positions match the pen's map; no tappable area hangs outside this box.
class PedalSetupMap extends StatelessWidget {
  /// Creates a [PedalSetupMap].
  const new({
    required this.frame,
    required this.selected,
    required this.editable,
    required this.onSelect,
    required this.bank,
    this.preview,
    this.physicalLabels = false,
    this.compact = false,
    this.jacks = const [],
    super.key,
  });

  /// The actual frame sent to the board; selection never lights an indicator.
  final PedalStateFrame? frame;

  /// The LED colors editor's draft: each pedal the previewed mode lights,
  /// shown lit in that colour in place of the published frame. Pedals absent
  /// from it are drawn dark.
  final Map<PedalButton, PedalColor>? preview;

  /// Names physical switches when editing their bank-independent colors.
  final bool physicalLabels;

  /// The switches drawn as a group with the selected one — the four track
  /// caps, when LED colors is editing them as one.
  final Set<PedalButton> selected;

  /// The switches that can be edited in this context; everything else is
  /// drawn dimmed and refuses the tap.
  final Set<PedalButton> editable;

  /// Selects a switch.
  final ValueChanged<PedalButton> onSelect;

  /// The bank the track caps are showing.
  final int bank;

  /// Whether the map is drawn at three quarters with its rows closer
  /// together. The Pedals tab draws it so, to leave room for the editor and
  /// the control tiles under it (SEG-197). LED colors keeps the full size.
  final bool compact;

  /// The CTRL jacks' tiles, left to right. The [compact] map puts them on the
  /// rear row, right of its pedals.
  final List<PedalJackTile> jacks;

  /// The pen's map with its raised row included in the hit-test bounds.
  static const Size penSize = Size(1720, 566);

  /// The [compact] map's size.
  static const Size compactSize = Size(1290, 390);

  /// How much smaller than the pen's the [compact] map draws each pedal.
  static const double _compactScale = 0.75;

  /// The pen's front-row cap slot.
  static const Size _frontSlot = Size(201, 216);

  /// The pen's rear-row cap slot — narrower, because the rear row has only
  /// two caps and the plate spaces them by the screens between them.
  static const Size _rearSlot = Size(168, 216);

  /// The raised row, including space for its LED above the cap.
  static const double _rearTop = 30;

  /// Where the front row sits.
  static const double _frontTop = 350;

  /// The same two offsets on the [compact] map. Its rows are 206 apart, not
  /// three quarters of the pen's 320.
  static const double _compactRearTop = 22;
  static const double _compactFrontTop = 228;

  /// Where the first jack tile starts on the [compact] map, and how far apart
  /// two of them start.
  static const double _jacksLeft = 665;
  static const double _jackPitch = 314;

  /// The map's size as drawn.
  Size get size => compact ? compactSize : penSize;

  double get _scale => compact ? _compactScale : 1;

  @override
  Widget build(BuildContext context) => SizedBox.fromSize(
    size: size,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        // Where the foot views draw them too (#1590 FT-4).
        for (final button in ConsolePedalLayout.rearRow)
          _MapCap(map: this, button: button, rear: true),
        for (final button in ConsolePedalLayout.frontRow)
          _MapCap(map: this, button: button, rear: false),
        for (final (index, jack) in jacks.indexed)
          Positioned(
            left: _jacksLeft + index * _jackPitch,
            top: _compactRearTop,
            child: jack,
          ),
      ],
    ),
  );

  String get _bankLetter => String.fromCharCode(65 + bank);
}

/// [button]'s cap on [map], centred where [ConsolePedalLayout] puts it.
class _MapCap extends StatelessWidget {
  const new({required this.map, required this.button, required this.rear});

  /// The map the cap is drawn on, which holds what every cap shows.
  final PedalSetupMap map;

  final PedalButton button;

  /// Whether [button] is on the raised rear row.
  final bool rear;

  @override
  Widget build(BuildContext context) {
    final slot = rear ? PedalSetupMap._rearSlot : PedalSetupMap._frontSlot;
    final PedalSetupMap(
      :frame,
      :preview,
      :physicalLabels,
      :selected,
      :editable,
      :bank,
      :compact,
      :onSelect,
    ) = map;
    final channel = pedalTrackChannel(button, physicalLabels ? 0 : bank);
    final live = editable.contains(button);
    final scale = map._scale;
    return Positioned(
      // Rounded to a whole pixel, so the pedal art's hairlines stay sharp.
      left:
          (map.size.width / 2 +
                  (ConsolePedalLayout.centreOffset(button) - slot.width / 2) *
                      scale)
              .roundToDouble(),
      top: switch ((compact, rear)) {
        (false, true) => PedalSetupMap._rearTop,
        (false, false) => PedalSetupMap._frontTop,
        (true, true) => PedalSetupMap._compactRearTop,
        (true, false) => PedalSetupMap._compactFrontTop,
      },
      child: PedalSetupCap(
        key: Key('pedal_setup_cap_${button.name}'),
        // The cap's own silkscreen. A track cap prints the channel its bank
        // drives, so the map says 5 6 7 8 while bank B is being edited — the
        // same thing the plate under the foot says.
        legend: channel == null
            ? pedalButtonLegend(button)
            : 'TRACK ${channel + 1}',
        badge: button == PedalButton.bank && !physicalLabels
            ? map._bankLetter
            : null,
        slot: slot,
        scale: scale,
        selected: selected.contains(button),
        ledColor:
            preview?[button] ??
            frame?.colorFor(button) ??
            PedalColor.defaultColor,
        // A draft bank is not a performance bank change. Do not show another
        // track's live state beside a different assignment's label.
        ledActive: preview != null
            ? preview.containsKey(button)
            : (frame?.isLit(button) ?? false) &&
                  (physicalLabels ||
                      channel == null ||
                      frame?.activeBank == bank),
        enabled: live,
        onTap: live ? () => onSelect(button) : null,
      ),
    );
  }
}

/// One hardware pedal and its LED, with one touch and encoder target.
class PedalSetupCap extends StatelessWidget {
  /// Creates a selectable hardware pedal.
  const new({
    required this.ledColor,
    required this.ledActive,
    required this.legend,
    required this.slot,
    required this.selected,
    required this.enabled,
    required this.onTap,
    this.badge,
    this.scale = 1,
    super.key,
  });

  /// The published hue, independent of selection and editability.
  final PedalColor ledColor;

  /// Whether this physical indicator is currently lit.
  final bool ledActive;

  /// The physical pedal's label and accessible name.
  final String legend;

  /// The current bank, when this is the Bank pedal.
  final String? badge;

  /// The accepted layout's allocation for this pedal, before [scale].
  final Size slot;

  /// How large the pedal is drawn against the pen's drawing.
  final double scale;

  /// Whether this pedal belongs to the group being edited.
  final bool selected;

  /// Whether the pedal can be selected here.
  final bool enabled;

  /// Selects the pedal; null for fixed controls.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final slot = this.slot * scale;
    return SizedBox.fromSize(
      size: slot,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: (slot.width - 114 * scale) / 2,
            top: -30 * scale,
            width: 114 * scale,
            height: 12 * scale,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: ledActive
                    ? Color.fromARGB(255, ledColor.r, ledColor.g, ledColor.b)
                    : surface.cardHigh,
                borderRadius: BorderRadius.circular(6 * scale),
              ),
            ),
          ),
          Positioned.fill(
            child: Opacity(
              opacity: enabled ? 1 : surface.disabledOpacity,
              child: FocusableTapTarget(
                onTap: enabled ? onTap : null,
                selected: selected,
                semanticLabel: legend,
                focusColor: surface.warning,
                borderRadius: 8,
                child: Center(
                  child: SizedBox(
                    width: 159.16 * scale,
                    height: 216 * scale,
                    child: PedalHardwareFace(
                      label: legend.startsWith('TRACK ')
                          ? legend.substring(6)
                          : legend,
                      selected: selected,
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Beside the pedal, clear of its art (#1590 PED-1).
          if (badge != null)
            Positioned(
              left: slot.width + context.spacing.sm,
              top: 4,
              child: IgnorePointer(
                child: AppText(
                  badge!,
                  style: TextStyle(
                    color: surface.textPrimary,
                    // 20 at full size, 18 on the three-quarter map.
                    fontSize: 12 + 8 * scale,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
