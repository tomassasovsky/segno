import 'package:material_ui/material_ui.dart';

/// The colours of the Sound page's pedalboard (SEG-248).
@immutable
class const SoundBoardPalette({
  /// The page.
  final Color ground = const Color(0xFF0A0A0C),

  /// The light pool the pedals stand in, from its middle out.
  final List<Color> floor = const [
    Color(0xFF1D1D24),
    Color(0xFF111116),
    Color(0xFF0A0A0C),
  ],

  /// Text and what is chosen.
  final Color ink = const Color(0xFFF3F4F7),

  /// Text on what is chosen.
  final Color onInk = const Color(0xFF111111),

  /// Quiet text.
  final Color muted = const Color(0xFFA0A0AA),

  /// A number or word that is off.
  final Color faint = const Color(0xFF6B6B75),

  /// A button's words.
  final Color label = const Color(0xFFD6D6DE),

  /// The light on a cable, the encoder's mark and a drop target.
  final Color sky = const Color(0xFF38BDF8),

  /// The light that travels along a cable.
  final Color signal = const Color(0xFF5CCBFF),

  /// A drop target's ground.
  final Color target = const Color(0xFF0C2A38),

  /// Words on [sky].
  final Color onSky = const Color(0xFF001722),

  /// A cable's shadow.
  final Color cableShadow = const Color(0x47000000),

  /// A cable's dark edge.
  final Color cableEdge = const Color(0xFF08080A),

  /// A cable.
  final Color cable = const Color(0xFF3E3F4A),

  /// The shine along a cable.
  final Color cableShine = const Color(0x998B8D9B),

  /// The thick cable that carries the other inputs.
  final Color loom = const Color(0xFF2C2D36),

  /// A plug's sleeve, left to right.
  final List<Color> plug = const [
    Color(0xFF8E929C),
    Color(0xFFD9DCE2),
    Color(0xFF6A6E78),
  ],

  /// A plug's end cap, left to right.
  final List<Color> plugCap = const [
    Color(0xFF747883),
    Color(0xFFF2F3F6),
    Color(0xFF585C66),
  ],

  /// A socket's nut, top to bottom.
  final List<Color> nut = const [
    Color(0xFFE9EBEF),
    Color(0xFFA9ADB6),
    Color(0xFFC9CCD3),
    Color(0xFF8D919B),
    Color(0xFF777B85),
    Color(0xFF4A4D55),
  ],

  /// A socket's thread, top to bottom.
  final List<Color> thread = const [
    Color(0xFFD5D8DE),
    Color(0xFF8F939D),
    Color(0xFF3F4249),
  ],

  /// The metal between a plug and its socket.
  final Color pin = const Color(0xFF7C808A),

  /// The rubber where a cable leaves a plug.
  final Color boot = const Color(0xFF17171C),

  /// The ribs on that rubber.
  final Color bootRib = const Color(0xFF3A3A44),

  /// A round button on the board.
  final Color button = const Color(0xFF26262F),

  /// The board that slides in under many pedals, top to bottom.
  final List<Color> deck = const [Color(0xFF26262E), Color(0xFF17171C)],

  /// A rail across that board, top to bottom.
  final List<Color> rail = const [Color(0xFF3A3A44), Color(0xFF202027)],

  /// A hole in that board a cable goes through, and the ring round it.
  final Color hole = const Color(0xFF0B0B0E),

  /// See [hole].
  final Color holeRing = const Color(0xFF4A4A55),

  /// The disc behind an input's picture.
  final Color disc = const Color(0xFF1C1C23),

  /// The line of light on a raised edge.
  final Color rim = const Color(0x14FFFFFF),

  /// The edge of a card on the board.
  final Color outline = const Color(0x14FFFFFF),

  /// A tile's edge: none, but at high contrast.
  final Color tileEdge = const Color(0x00000000),

  /// A shadow under a raised thing.
  final Color shadow = const Color(0x88000000),

  /// A card.
  final Color card = const Color(0xFF17171C),

  /// A tile of the bottom row.
  final Color tile = const Color(0xFF15151A),

  /// What lies over the tile of a track another one's Solo silences.
  final Color silenced = const Color(0xAD0B0B0E),

  /// The track numbers' box, and a number that is off in it.
  final Color pad = const Color(0xFF141418),

  /// See [pad].
  final Color padKey = const Color(0xFF22222A),

  /// A popover.
  final Color popover = const Color(0xFF24242C),

  /// A choice in a popover.
  final Color choice = const Color(0xFF2E2E38),

  /// A button in a popover with an arrow.
  final Color popoverKey = const Color(0xFF32323D),

  /// An empty spot's dashes.
  final Color dashes = const Color(0xFF4A4A55),

  /// The track of a ring or a fader.
  final Color track = const Color(0xFF34343E),

  /// A fader's fill.
  final Color fader = const Color(0xFFD6D6DE),

  /// A live level.
  final Color level = const Color(0xFF34D399),

  /// The speaker's cabinet, cone and dust cap.
  final Color cabinet = const Color(0xFF1B1B21),

  /// See [cabinet].
  final Color coneRing = const Color(0xFF0C0C0F),

  /// See [cabinet].
  final Color cone = const Color(0xFF24242C),

  /// See [cabinet].
  final Color coneEdge = const Color(0xFF33333D),

  /// See [cabinet].
  final Color coneCap = const Color(0xFF111116),

  /// The shelf of pedals.
  final Color shelf = const Color(0xFF0E0E12),

  /// The place to let go of a pedal to remove it, and its words.
  final Color remove = const Color(0xFF3A1518),

  /// See [remove].
  final Color removeInk = const Color(0xFFFF8A8A),

  /// [remove] with a pedal over it.
  final Color removeHot = const Color(0xFFEF4444),

  /// Why nothing more fits.
  final Color warning = const Color(0xFFFFC857),

  /// What a pressed button lays over the ground.
  final Color pressed = const Color(0x1CFFFFFF),

  /// [pressed], for the name under the speaker.
  final Color pressedSoft = const Color(0x18FFFFFF),

  /// [button] with a finger on it.
  final Color buttonPressed = const Color(0xFF3A3A46),

  /// [card] with a finger on it.
  final Color cardPressed = const Color(0xFF222229),

  /// Words and lines on the hottest ground.
  final Color bright = const Color(0xFFFFFFFF),

  /// [ink] gone, for a choice that fades in.
  final Color inkClear = const Color(0x00F3F4F7),

  /// [sky] gone, for a mark that fades in.
  final Color skyClear = const Color(0x0038BDF8),

  /// [rim] gone.
  final Color rimClear = const Color(0x00FFFFFF),

  /// The shadow under the ends of the board.
  final Color deepShadow = const Color(0x99000000),

  /// The shadow under a pedal.
  final Color pedalShadow = const Color(0xAA000000),

  /// The shadow under a popover.
  final Color popoverShadow = const Color(0x77000000),

  /// The dark edge of a plug.
  final Color plugEdge = const Color(0xAA000000),

  /// The dark edge and grooves of a socket's metal.
  final Color softEdge = const Color(0x77000000),

  /// The dark edge of a socket's nut.
  final Color nutEdge = const Color(0x66000000),

  /// The lines between the flats of a socket's nut.
  final Color nutFlat = const Color(0x55000000),

  /// The hole of a socket.
  final Color socketHole = const Color(0xFF0B0B0D),

  /// The track of a dial in the close-up.
  final Color dialTrack = const Color(0xFF2A2A32),

  /// The shelf's chosen kind of pedal.
  final Color shelfTab = const Color(0xFF2A2A34),

  /// [shelfTab] gone.
  final Color shelfTabClear = const Color(0x002A2A34),

  /// A raised box.
  final Color raised = const Color(0xFF1A1A20),

  /// The light on the speaker's edge.
  final Color cabinetEdge = const Color(0x1CFFFFFF),

  /// The lines of the speaker's cloth.
  final Color grille = const Color(0x07FFFFFF),

  /// A round button held down.
  final Color knobCap = const Color(0xFF38383F),

  /// Small words under a picture.
  final Color caption = const Color(0xFFC9CAD3),

  /// What a fade mask hides.
  final Color maskOut = const Color(0x00000000),

  /// What a fade mask keeps.
  final Color maskIn = const Color(0xFF000000),
}) extends ThemeExtension<SoundBoardPalette> {
  /// The boards' colours.
  static const standard = SoundBoardPalette();

  /// The same roles at high contrast: lighter text, edges that show, black
  /// grounds and brighter state colours.
  static const highContrast = SoundBoardPalette(
    ground: Color(0xFF000000),
    floor: [Color(0xFF17171C), Color(0xFF0B0B0D), Color(0xFF000000)],
    ink: Color(0xFFFFFFFF),
    onInk: Color(0xFF0A0A0B),
    muted: Color(0xFFD8D8D8),
    faint: Color(0xFFB4B4B4),
    label: Color(0xFFFFFFFF),
    sky: Color(0xFF7DD8FF),
    onSky: Color(0xFF0A0A0B),
    cable: Color(0xFF83859A),
    holeRing: Color(0xFF8A8A90),
    outline: Color(0xFF8A8A90),
    tileEdge: Color(0xFF8A8A90),
    dashes: Color(0xFF8A8A90),
    fader: Color(0xFFFFFFFF),
    level: Color(0xFF6EE77F),
    shelf: Color(0xFF0A0A0B),
    socketHole: Color(0xFF000000),
    caption: Color(0xFFFFFFFF),
  );

  @override
  SoundBoardPalette copyWith() => this;

  @override
  SoundBoardPalette lerp(SoundBoardPalette? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// The [SoundBoardPalette] of a [BuildContext].
extension SoundBoardPaletteX on BuildContext {
  /// The [SoundBoardPalette] for this context.
  SoundBoardPalette get soundBoardPalette =>
      Theme.of(this).extension<SoundBoardPalette>()!;
}
