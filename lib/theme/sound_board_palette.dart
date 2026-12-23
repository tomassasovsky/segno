import 'package:material_ui/material_ui.dart';

/// The colours of the Sound page's pedalboard (SEG-248).
abstract final class SoundBoardPalette {
  /// The page.
  static const Color ground = Color(0xFF0A0A0C);

  /// The light pool the pedals stand in, from its middle out.
  static const List<Color> floor = [
    Color(0xFF1D1D24),
    Color(0xFF111116),
    Color(0xFF0A0A0C),
  ];

  /// Text and what is chosen.
  static const Color ink = Color(0xFFF3F4F7);

  /// Text on what is chosen.
  static const Color onInk = Color(0xFF111111);

  /// Quiet text.
  static const Color muted = Color(0xFFA0A0AA);

  /// A number or word that is off.
  static const Color faint = Color(0xFF6B6B75);

  /// A button's words.
  static const Color label = Color(0xFFD6D6DE);

  /// The light on a cable, the encoder's mark and a drop target.
  static const Color sky = Color(0xFF38BDF8);

  /// The light that travels along a cable.
  static const Color signal = Color(0xFF5CCBFF);

  /// A drop target's ground.
  static const Color target = Color(0xFF0C2A38);

  /// Words on [sky].
  static const Color onSky = Color(0xFF001722);

  /// A cable's shadow.
  static const Color cableShadow = Color(0x47000000);

  /// A cable's dark edge.
  static const Color cableEdge = Color(0xFF08080A);

  /// A cable.
  static const Color cable = Color(0xFF3E3F4A);

  /// The shine along a cable.
  static const Color cableShine = Color(0x998B8D9B);

  /// The thick cable that carries the other inputs.
  static const Color loom = Color(0xFF2C2D36);

  /// A plug's sleeve, left to right.
  static const List<Color> plug = [
    Color(0xFF8E929C),
    Color(0xFFD9DCE2),
    Color(0xFF6A6E78),
  ];

  /// A plug's end cap, left to right.
  static const List<Color> plugCap = [
    Color(0xFF747883),
    Color(0xFFF2F3F6),
    Color(0xFF585C66),
  ];

  /// A socket's nut, top to bottom.
  static const List<Color> nut = [
    Color(0xFFE9EBEF),
    Color(0xFFA9ADB6),
    Color(0xFFC9CCD3),
    Color(0xFF8D919B),
    Color(0xFF777B85),
    Color(0xFF4A4D55),
  ];

  /// A socket's thread, top to bottom.
  static const List<Color> thread = [
    Color(0xFFD5D8DE),
    Color(0xFF8F939D),
    Color(0xFF3F4249),
  ];

  /// The metal between a plug and its socket.
  static const Color pin = Color(0xFF7C808A);

  /// The rubber where a cable leaves a plug.
  static const Color boot = Color(0xFF17171C);

  /// The ribs on that rubber.
  static const Color bootRib = Color(0xFF3A3A44);

  /// A round button on the board.
  static const Color button = Color(0xFF26262F);

  /// The disc behind an input's picture.
  static const Color disc = Color(0xFF1C1C23);

  /// The line of light on a raised edge.
  static const Color rim = Color(0x14FFFFFF);

  /// A shadow under a raised thing.
  static const Color shadow = Color(0x88000000);

  /// A card.
  static const Color card = Color(0xFF17171C);

  /// A tile of the bottom row.
  static const Color tile = Color(0xFF15151A);

  /// The track numbers' box, and a number that is off in it.
  static const Color pad = Color(0xFF141418);

  /// See [pad].
  static const Color padKey = Color(0xFF22222A);

  /// A popover.
  static const Color popover = Color(0xFF24242C);

  /// A choice in a popover.
  static const Color choice = Color(0xFF2E2E38);

  /// An empty spot's dashes.
  static const Color dashes = Color(0xFF4A4A55);

  /// The track of a ring or a fader.
  static const Color track = Color(0xFF34343E);

  /// A fader's fill.
  static const Color fader = Color(0xFFD6D6DE);

  /// A live level.
  static const Color level = Color(0xFF34D399);

  /// The speaker's cabinet, cone and dust cap.
  static const Color cabinet = Color(0xFF1B1B21);

  /// See [cabinet].
  static const Color coneRing = Color(0xFF0C0C0F);

  /// See [cabinet].
  static const Color cone = Color(0xFF24242C);

  /// See [cabinet].
  static const Color coneEdge = Color(0xFF33333D);

  /// See [cabinet].
  static const Color coneCap = Color(0xFF111116);

  /// The shelf of pedals.
  static const Color shelf = Color(0xFF0E0E12);

  /// The place to let go of a pedal to remove it, and its words.
  static const Color remove = Color(0xFF3A1518);

  /// See [remove].
  static const Color removeInk = Color(0xFFFF8A8A);

  /// [remove] with a pedal over it.
  static const Color removeHot = Color(0xFFEF4444);

  /// Why nothing more fits.
  static const Color warning = Color(0xFFFFC857);

  /// What a pressed button lays over the ground.
  static const Color pressed = Color(0x1CFFFFFF);

  /// [pressed], for the name under the speaker.
  static const Color pressedSoft = Color(0x18FFFFFF);

  /// [button] with a finger on it.
  static const Color buttonPressed = Color(0xFF3A3A46);

  /// [card] with a finger on it.
  static const Color cardPressed = Color(0xFF222229);

  /// Words and lines on the hottest ground.
  static const Color bright = Color(0xFFFFFFFF);

  /// [ink] gone, for a choice that fades in.
  static const Color inkClear = Color(0x00F3F4F7);

  /// [sky] gone, for a mark that fades in.
  static const Color skyClear = Color(0x0038BDF8);

  /// [rim] gone.
  static const Color rimClear = Color(0x00FFFFFF);

  /// The shadow under the ends of the board.
  static const Color deepShadow = Color(0x99000000);

  /// The shadow under a pedal.
  static const Color pedalShadow = Color(0xAA000000);

  /// The shadow under a popover.
  static const Color popoverShadow = Color(0x77000000);

  /// The dark edge of a plug.
  static const Color plugEdge = Color(0xAA000000);

  /// The dark edge and grooves of a socket's metal.
  static const Color softEdge = Color(0x77000000);

  /// The dark edge of a socket's nut.
  static const Color nutEdge = Color(0x66000000);

  /// The lines between the flats of a socket's nut.
  static const Color nutFlat = Color(0x55000000);

  /// The hole of a socket.
  static const Color socketHole = Color(0xFF0B0B0D);

  /// The track of a dial in the close-up.
  static const Color dialTrack = Color(0xFF2A2A32);

  /// The shelf's chosen kind of pedal.
  static const Color shelfTab = Color(0xFF2A2A34);

  /// [shelfTab] gone.
  static const Color shelfTabClear = Color(0x002A2A34);

  /// A raised box.
  static const Color raised = Color(0xFF1A1A20);

  /// The light on the speaker's edge.
  static const Color cabinetEdge = Color(0x1CFFFFFF);

  /// The lines of the speaker's cloth.
  static const Color grille = Color(0x07FFFFFF);

  /// A round button held down.
  static const Color knobCap = Color(0xFF38383F);

  /// Small words under a picture.
  static const Color caption = Color(0xFFC9CAD3);

  /// What a fade mask hides.
  static const Color maskOut = Color(0x00000000);

  /// What a fade mask keeps.
  static const Color maskIn = Color(0xFF000000);
}
