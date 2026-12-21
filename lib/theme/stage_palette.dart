import 'package:material_ui/material_ui.dart';

/// The stage chrome's colours as the redesign boards draw them (SEG-227,
/// `STAGE / Top band`, `STAGE / Menu open`, `STAGE / Menu and Lock`). The
/// band, its buttons, the menu sheet and the lock use these values exactly.
abstract final class StagePalette {
  /// The band's ground.
  static const Color band = Color(0xFF050506);

  /// The rule under the band.
  static const Color bandRule = Color(0xFF1A1A1F);

  /// Primary text.
  static const Color ink = Color(0xFFF3F4F7);

  /// Secondary text.
  static const Color muted = Color(0xFFA0A0AA);

  /// A band button's fill.
  static const Color button = Color(0xFF111115);

  /// A band button's edge, and the menu's sheet and tile edges.
  static const Color edge = Color(0xFF2E2E36);

  /// A band button's fill while pressed.
  static const Color buttonPressed = Color(0xFF26262C);

  /// A band button's edge while pressed.
  static const Color edgePressed = Color(0xFF4A4A55);

  /// The menu sheet.
  static const Color sheet = Color(0xFF0D0D10);

  /// A menu tile.
  static const Color tile = Color(0xFF15151A);

  /// The dot on Record performance.
  static const Color record = Color(0xFFFF3B4E);

  /// The sheet's shadow.
  static const Color shadow = Color(0x99000000);

  /// The lock's hint.
  static const Color toast = Color(0xFF17171C);

  /// The fill of the hold that unlocks.
  static const Color hold = Color(0xFF38BDF8);

  /// The stage under the menu, dimmed to 40%.
  static const Color scrim = Color(0x99050506);

  // The track states (`LOOK AND FEEL / Tokens`): one code on the screen, the
  // pedal LEDs and the encoder ring.

  /// Recording.
  static const Color recording = Color(0xFFFF3B4E);

  /// Overdub: amber, so recording and layering read apart at a glance.
  static const Color overdub = Color(0xFFFFB020);

  /// Playing.
  static const Color playing = Color(0xFF4CDA4A);

  /// Stopped.
  static const Color stopped = Color(0xFFF3F4F7);

  /// Muted.
  static const Color mutedState = Color(0xFF6B6B75);

  /// An empty track's dashed edge and ring.
  static const Color empty = Color(0xFF3A3A42);

  /// The encoder's focus: sky, since amber now reads as overdub.
  static const Color focus = Color(0xFF38BDF8);

  // Surfaces (`LOOK AND FEEL / Tokens`).

  /// The stage's ground.
  static const Color ground = Color(0xFF050506);

  /// A column's surface.
  static const Color surface = Color(0xFF0D0D10);

  /// A raised surface.
  static const Color raised = Color(0xFF15151A);

  /// A line.
  static const Color line = Color(0xFF26262C);

  // The track column (`LOOK AND FEEL / TrackMeter`, `TrackCol`, `TrackRing`).

  /// A column's edge when nothing colours it.
  static const Color columnEdge = Color(0xFF222228);

  /// The well a meter, a wave or a ring sits in.
  static const Color well = Color(0xFF08080A);

  /// The pedal number's box edge.
  static const Color numberEdge = Color(0xFF3A3A42);

  /// Light text: the pedal number, a chip's word, the queued cue's boundary.
  static const Color inkSoft = Color(0xFFD4D4DA);

  /// A muted track's name, and an empty column's hint.
  static const Color inkDim = Color(0xFF8C8C96);

  /// The FX chip's edge.
  static const Color chipEdge = Color(0xFF5A5A64);

  /// A bar segment's ground.
  static const Color segment = Color(0xFF24242B);

  /// A bar segment's ground on an empty track.
  static const Color segmentEmpty = Color(0xFF1C1C22);

  /// A stopped track's filled bar segments.
  static const Color segmentStopped = Color(0xFF5A5A64);

  /// The meter's dB marks and their figures.
  static const Color meterMark = Color(0x8C050506);

  /// The figures on the meter's dB marks.
  static const Color meterMarkText = Color(0xBF050506);

  /// The card behind a queued action, and the clearing bar.
  static const Color cueCard = Color(0xEB050506);

  /// The clearing bar's track.
  static const Color clearTrack = Color(0xFF2A2A31);

  /// The bar lines behind a wave.
  static const Color waveLine = Color(0xFF2A2A31);

  /// The ring's track.
  static const Color ringTrack = Color(0xFF1C1C22);

  /// The ring's dashed track on an empty column.
  static const Color ringTrackEmpty = Color(0xFF2A2A31);

  /// The top of a recording column's tint.
  static const Color recordingTint = Color(0xFF2B0A0F);

  /// The top of an overdubbing column's tint.
  static const Color overdubTint = Color(0xFF2A1D05);

  /// The playhead: the Waves line and the Rings dot (`TrackCol`,
  /// `TrackRing`).
  static const Color playhead = Color(0xFFFFFFFF);

  /// A Setup section's edge (`SETUP / Appearance`).
  static const Color sectionEdge = Color(0xFF1A1A1F);

  /// An unchosen option's edge, and the Reset button's.
  static const Color optionEdge = Color(0xFF2E2E36);

  /// A chosen option's ground.
  static const Color optionChosen = Color(0xFF17171C);

  /// A preview tile's ground in an option.
  static const Color previewTile = Color(0xFF0B0B0E);

  /// The neutral meter a foot-mode preview draws: top, then foot.
  static const List<Color> previewNeutral = [
    Color(0xFF4A4A52),
    Color(0xFF222228),
  ];

  /// The pedal colours an Appearance preview shows, one per pedal.
  static const List<Color> previewPedals = [
    Color(0xFF3B82F6),
    Color(0xFFE879F9),
    Color(0xFFFACC15),
    Color(0xFF22D3EE),
    Color(0xFFFB7185),
    Color(0xFFF3F4F7),
    Color(0xFFA3E635),
    Color(0xFFFB923C),
    Color(0xFF818CF8),
  ];
}
