import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/interaction_mode.dart';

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

  /// A band message's action edge.
  static const Color noticeEdge = Color(0xFF3A3A44);

  /// The band under a critical message: [record] at 16%.
  static const Color criticalTint = Color(0x29FF3B4E);

  /// A critical message's action edge: [record] at 70%.
  static const Color criticalEdge = Color(0xB3FF3B4E);

  /// The sheet's shadow.
  static const Color shadow = Color(0x99000000);

  /// The lock's hint.
  static const Color toast = Color(0xFF17171C);

  /// The blue that marks what sounds: the Listening tag and a played
  /// range's cells.
  static const Color accent = Color(0xFF38BDF8);

  /// The stage under the menu, dimmed to 40%.
  static const Color scrim = Color(0x99050506);

  // The Sound view and the edit panel (SEG-233, `Sound`, `PanelFx`,
  // `PanelMix` and the Effects boards).

  /// Labels and captions a step quieter than [muted].
  static const Color dim = Color(0xFF8C8C96);

  /// The faintest text in the edit panel and Sound: an off track chip, a
  /// family's count.
  static const Color faintText = Color(0xFF6B6B75);

  /// Light grey text on dark controls.
  static const Color soft = Color(0xFFD4D4DA);

  /// A row or a tile's ground.
  static const Color surface = Color(0xFF0D0D10);

  /// A row or a tile's edge.
  static const Color rowEdge = Color(0xFF1A1A1F);

  /// A tile's edge in the edit panel.
  static const Color tileEdge = Color(0xFF26262C);

  /// The well a segmented choice sits in.
  static const Color well = Color(0xFF08080A);

  /// A meter or a value bar's empty track.
  static const Color meterTrack = Color(0xFF1C1C22);

  /// A value bar's fill away from the encoder.
  static const Color bar = Color(0xFF5A5A64);

  /// The dashed edge of an Add cell.
  static const Color dashed = Color(0xFF3A3A42);

  /// The encoder's focus and the selected block.
  static const Color sky = Color(0xFF38BDF8);

  /// The ground under the encoder's focus.
  static const Color skyGround = Color(0xFF08131A);

  /// The encoder ring's empty track.
  static const Color skyTrack = Color(0xFF1E3A4A);

  /// A live level, and the playing state.
  static const Color green = Color(0xFF4CDA4A);

  /// The quiet end of a level bar.
  static const Color greenLow = Color(0xFF2E7D2D);

  /// Overdub, and the loud end of a level bar.
  static const Color amber = Color(0xFFFFB020);

  /// A stage column's ground (`FOOT / *`).
  static const Color column = Color(0xFF0B0B0E);

  /// A bar tile a length change keeps (Multiply, Divide).
  static const Color tileOn = Color(0xFF2A2A30);

  /// A bar tile a length change would add.
  static const Color tileOff = Color(0xFF101014);

  /// The beat ticks inside a kept bar tile.
  static const Color tickOn = Color(0xFF3A3A42);

  /// A loop bar's fill in a foot mode, where the loops go grey.
  static const Color segmentGrey = Color(0xFF6A6A74);

  /// A muted or empty loop's bar fill in a foot mode.
  static const Color segmentMuted = Color(0xFF34343C);

  /// A column's number and other faint text.
  static const Color faint = Color(0xFF5A5A64);

  /// Text on a lit pedal card.
  static const Color onCard = Color(0xFF050506);

  /// The dark row a held action sits on, under its card.
  static const Color holdRow = Color(0xFF17171C);

  /// A pedal cell that is not lit.
  static const Color cellDark = Color(0xFF0D0D10);

  /// The outline of a pedal cell that does nothing.
  static const Color cellInert = Color(0xFF2A2A30);

  /// A grey loop's meter, top and foot (Foot mode colours = Pedal colours).
  static const List<Color> meterGrey = [Color(0xFF4A4A52), Color(0xFF222228)];

  /// A muted loop's grey meter, top and foot.
  static const List<Color> meterGreyMuted = [
    Color(0xFF34343C),
    Color(0xFF1A1A1F),
  ];

  /// A playing loop's meter, top and foot.
  static const List<Color> meterPlay = [Color(0xFF5BE85A), Color(0xFF1F7A1E)];

  /// A recording loop's meter, top and foot: an overdub's too when
  /// Appearance › Overdub colour is Red.
  static const List<Color> meterRec = [Color(0xFFFF4D5E), Color(0xFF8A0E1D)];

  /// An overdubbing loop's meter, top and foot.
  static const List<Color> meterDub = [Color(0xFFFFC24D), Color(0xFF8A5A05)];

  /// A muted loop's meter, top and foot.
  static const List<Color> meterMute = [Color(0xFF6B6B75), Color(0xFF2E2E36)];

  /// Playing green: a playing loop's bar, and Mute mode's colour.
  static const Color play = Color(0xFF4CDA4A);

  /// Overdub amber.
  static const Color dub = Color(0xFFFFB020);

  /// Recording red.
  static const Color rec = Color(0xFFFF3B4E);

  /// A muted loop's bar.
  static const Color mute = Color(0xFF6B6B75);

  /// The Mixer foot mode's colour.
  static const Color mixerMode = Color(0xFF2DD4BF);

  /// The FX foot mode's colour.
  static const Color fxMode = Color(0xFFA78BFA);

  /// The Custom foot mode's colour.
  static const Color customMode = Color(0xFFF472B6);

  /// The colour Fade, Reverse, Speed, Peel, Multiply, Divide, Sessions and
  /// Tuner share; the band's chip names which.
  static const Color toolMode = Color(0xFF93C5FD);

  /// [mode]'s colour (`Foot modes: the rules`), shown only on the band's
  /// chip, the Mode pedal's cell and its LED. Tracks is white.
  static Color footMode(InteractionMode mode) => switch (mode) {
    InteractionMode.record => ink,
    InteractionMode.mute => play,
    InteractionMode.mixer => mixerMode,
    InteractionMode.fx => fxMode,
    InteractionMode.custom => customMode,
    InteractionMode.fade ||
    InteractionMode.reverse ||
    InteractionMode.speed ||
    InteractionMode.peel ||
    InteractionMode.multiply ||
    InteractionMode.divide ||
    InteractionMode.sessions ||
    InteractionMode.tuner => toolMode,
  };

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

  /// The edit panel's ground.
  static const Color panel = Color(0xFF121216);

  /// A popover over the panel.
  static const Color popover = Color(0xFF1A1A20);

  /// A popover's edge.
  static const Color popoverEdge = Color(0xFF33333C);

  /// A divider inside a sheet or a popover.
  static const Color divider = Color(0xFF1E1E24);

  /// A sheet's edge.
  static const Color sheetEdge = Color(0xFF2A2A32);

  /// A list row's edge in the add sheet.
  static const Color listEdge = Color(0xFF22222A);

  /// The stage under a sheet, dimmed.
  static const Color sheetScrim = Color(0x9E050506);

  /// Nothing: a fill or border that is off.
  static const Color clear = Color(0x00000000);

  /// The edit panel's fade over the loops, at its top (clear) and where it
  /// meets the panel.
  static const Color panelFadeTop = Color(0x00050506);

  /// See [panelFadeTop].
  static const Color panelFadeBottom = Color(0xB3050506);

  /// The panel's, the sheet's and the lifted block's drop shadow.
  static const Color panelShadow = Color(0xB3000000);

  /// The options popover's drop shadow.
  static const Color popoverShadow = Color(0xBF000000);

  /// A chain block while it is chosen.
  static const Color skyBlock = Color(0xFF13232E);

  /// A saved sound's ⋯ while the sound is not chosen (`FxMySounds`).
  static const Color soundMore = Color(0xFF17171C);

  /// A question over the add sheet: its card (`FxMySoundsDelete`).
  static const Color ask = Color(0xFF16161B);

  /// The shade under a question over the add sheet.
  static const Color askScrim = Color(0x8C050506);

  /// The soft shadow under the rack menu, a saved sound's menu and the
  /// delete question (`FxRackOptions`, `FxMySounds`, `FxMySoundsDelete`):
  /// black at 35%, so it lifts them without a dark band.
  static const Color softShadow = Color(0x59000000);

  /// The empty slot a moving block will drop into.
  static const Color skyWash = Color(0x0F38BDF8);

  /// The glow round a focused tile.
  static const Color skyGlow = Color(0x4038BDF8);

  /// The grey a list row shows while it is pressed.
  static const Color rowPressed = Color(0x1FFFFFFF);

  /// An empty track's dashed edge and ring.
  static const Color empty = Color(0xFF3A3A42);

  /// The encoder's focus: sky, since amber now reads as overdub.
  static const Color focus = Color(0xFF38BDF8);

  // Surfaces (`LOOK AND FEEL / Tokens`).

  /// The stage's ground.
  static const Color ground = Color(0xFF050506);

  /// A raised surface.
  static const Color raised = Color(0xFF15151A);

  /// A line.
  static const Color line = Color(0xFF26262C);

  // The track column (`LOOK AND FEEL / TrackMeter`, `TrackCol`, `TrackRing`).

  /// A column's edge when nothing colours it.
  static const Color columnEdge = Color(0xFF222228);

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

  /// A chosen row's ground on Setup › Pedal lights.
  static const Color rowChosen = Color(0xFF111A22);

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

  // The Setup-style pages of the redesign (SEG-238: Instruments, Choose a
  // sound, Played by), drawn with the boards' shared page parts.

  /// A page block's ground.
  static const Color block = Color(0xFF08080A);

  /// An outlined button's label.
  static const Color buttonInk = Color(0xFFD4D4DA);

  /// A slider's filled part.
  static const Color sliderFill = Color(0xFF3A3A44);

  /// Sounding: the dot beside what is playing.
  static const Color live = Color(0xFF4CDA4A);

  /// A focused block's glow: the sky at 25%.
  static const Color focusGlow = Color(0x4038BDF8);

  /// A white key.
  static const Color keyWhite = Color(0xFFE8E8EC);

  /// A key's C label.
  static const Color keyLabel = Color(0xFF6B6B75);

  /// A C label on the notes editor's keys (`InstrKeyEdit`).
  static const Color keyLabelDark = Color(0xFF4A4A52);

  /// The words of a button that removes something (`InstrKeyEdit`).
  static const Color remove = Color(0xFFE5484D);

  /// The page under an instrument popup, dimmed to 72% (`InstrMidiInput`).
  static const Color popupPageScrim = Color(0xB8050506);

  /// An instrument popup's shadow: black at 45%.
  static const Color popupPageShadow = Color(0x73000000);

  /// A small tag's ground (`IN USE`, `MIDI`).
  static const Color tag = Color(0xFF1C1C22);

  /// An off switch's ground.
  static const Color toggleOff = Color(0xFF26262C);

  /// A note-range cell outside the range.
  static const Color rangeOff = Color(0xFF2A2A32);

  /// Choose a sound's picked-sound panel.
  static const Color detail = Color(0xFF0B0B0E);

  /// The picked-sound panel's edge.
  static const Color detailEdge = Color(0xFF1E1E24);

  /// A sheet over the editor (InstrModulate).
  static const Color popup = Color(0xFF16161B);

  /// That sheet's edge.
  static const Color popupEdge = Color(0xFF33333C);

  /// The page under that sheet, dimmed to 45%.
  static const Color popupScrim = Color(0x73050506);

  /// That sheet's shadow.
  static const Color popupShadow = Color(0xBF000000);

  /// How far modulation sweeps a control, on its bar: the sky at 28%.
  static const Color modBand = Color(0x4738BDF8);

  /// A full page keyboard's black keys.
  static const Color pageKeyBlack = Color(0xFF141418);

  /// The instrument editor's page under its header.
  static const Color editor = Color(0xFF0E0E12);

  /// The fill of the control the encoder turns.
  static const Color focusFill = Color(0xFF08131A);

  /// The encoder ring's track.
  static const Color focusTrack = Color(0xFF1E3A4A);

  /// A control's bar while another control is turned.
  static const Color barIdle = Color(0xFF5A5A64);

  /// A drawing's base line.
  static const Color drawRule = Color(0xFF22222A);

  /// The area under an envelope's line.
  static const Color drawFill = Color(0x1A38BDF8);

  /// A dashed add row's edge.
  static const Color addEdge = Color(0xFF3A3A42);
}
