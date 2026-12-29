import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// The stage chrome's colours as the redesign boards draw them (SEG-227,
/// `STAGE / Top band`, `STAGE / Menu open`, `STAGE / Menu and Lock`). The
/// band, its buttons, the menu sheet and the lock use these values exactly.
@immutable
class const StagePalette({
  /// The band's ground.
  final Color band = const Color(0xFF050506),

  /// The rule under the band.
  final Color bandRule = const Color(0xFF1A1A1F),

  /// Primary text.
  final Color ink = const Color(0xFFF3F4F7),

  /// Secondary text.
  final Color muted = const Color(0xFFA0A0AA),

  /// A band button's fill.
  final Color button = const Color(0xFF111115),

  /// A band button's edge, and the menu's sheet and tile edges.
  final Color edge = const Color(0xFF2E2E36),

  /// A band button's fill while pressed.
  final Color buttonPressed = const Color(0xFF26262C),

  /// A band button's edge while pressed.
  final Color edgePressed = const Color(0xFF4A4A55),

  /// The menu sheet.
  final Color sheet = const Color(0xFF0D0D10),

  /// A menu tile.
  final Color tile = const Color(0xFF15151A),

  /// The dot on Record performance.
  final Color record = const Color(0xFFFF3B4E),

  /// A band message's action edge.
  final Color noticeEdge = const Color(0xFF3A3A44),

  /// The band under a critical message: [record] at 16%.
  final Color criticalTint = const Color(0x29FF3B4E),

  /// A critical message's action edge: [record] at 70%.
  final Color criticalEdge = const Color(0xB3FF3B4E),

  /// The sheet's shadow.
  final Color shadow = const Color(0x99000000),

  /// The lock's hint.
  final Color toast = const Color(0xFF17171C),

  /// The blue that marks what sounds: the Listening tag and a played
  /// range's cells.
  final Color accent = const Color(0xFF38BDF8),

  /// The stage under the menu, dimmed to 40%.
  final Color scrim = const Color(0x99050506),

  // The Sound view and the edit panel (SEG-233, `Sound`, `PanelFx`,
  // `PanelMix` and the Effects boards).

  /// Labels and captions a step quieter than [muted].
  final Color dim = const Color(0xFF8C8C96),

  /// The faintest text in the edit panel and Sound: an off track chip, a
  /// family's count.
  final Color faintText = const Color(0xFF6B6B75),

  /// Light grey text on dark controls.
  final Color soft = const Color(0xFFD4D4DA),

  /// A row or a tile's ground.
  final Color surface = const Color(0xFF0D0D10),

  /// A row or a tile's edge.
  final Color rowEdge = const Color(0xFF1A1A1F),

  /// A tile's edge in the edit panel.
  final Color tileEdge = const Color(0xFF26262C),

  /// The well a segmented choice sits in.
  final Color well = const Color(0xFF08080A),

  /// A meter or a value bar's empty track.
  final Color meterTrack = const Color(0xFF1C1C22),

  /// A value bar's fill away from the encoder.
  final Color bar = const Color(0xFF5A5A64),

  /// The dashed edge of an Add cell.
  final Color dashed = const Color(0xFF3A3A42),

  /// The encoder's focus and the selected block.
  final Color sky = const Color(0xFF38BDF8),

  /// The ground under the encoder's focus.
  final Color skyGround = const Color(0xFF08131A),

  /// The encoder ring's empty track.
  final Color skyTrack = const Color(0xFF1E3A4A),

  /// A live level, and the playing state.
  final Color green = const Color(0xFF4CDA4A),

  /// The quiet end of a level bar.
  final Color greenLow = const Color(0xFF2E7D2D),

  /// Overdub, and the loud end of a level bar.
  final Color amber = const Color(0xFFFFB020),

  /// A stage column's ground (`FOOT / *`).
  final Color column = const Color(0xFF0B0B0E),

  /// A bar tile a length change keeps (Multiply, Divide).
  final Color tileOn = const Color(0xFF2A2A30),

  /// A bar tile a length change would add.
  final Color tileOff = const Color(0xFF101014),

  /// The beat ticks inside a kept bar tile.
  final Color tickOn = const Color(0xFF3A3A42),

  /// A loop bar's fill in a foot mode, where the loops go grey.
  final Color segmentGrey = const Color(0xFF6A6A74),

  /// A muted or empty loop's bar fill in a foot mode.
  final Color segmentMuted = const Color(0xFF34343C),

  /// A column's number and other faint text.
  final Color faint = const Color(0xFF5A5A64),

  /// Text on a lit pedal card.
  final Color onCard = const Color(0xFF050506),

  /// The dark row a held action sits on, under its card.
  final Color holdRow = const Color(0xFF17171C),

  /// A pedal cell that is not lit.
  final Color cellDark = const Color(0xFF0D0D10),

  /// The outline of a pedal cell that does nothing.
  final Color cellInert = const Color(0xFF2A2A30),

  /// A grey loop's meter, top and foot (Foot mode colours = Pedal colours).
  final List<Color> meterGrey = const [Color(0xFF4A4A52), Color(0xFF222228)],

  /// A muted loop's grey meter, top and foot.
  final List<Color> meterGreyMuted = const [
    Color(0xFF34343C),
    Color(0xFF1A1A1F),
  ],

  /// A playing loop's meter, top and foot.
  final List<Color> meterPlay = const [Color(0xFF5BE85A), Color(0xFF1F7A1E)],

  /// A recording loop's meter, top and foot: an overdub's too when
  /// Appearance › Overdub colour is Red.
  final List<Color> meterRec = const [Color(0xFFFF4D5E), Color(0xFF8A0E1D)],

  /// An overdubbing loop's meter, top and foot.
  final List<Color> meterDub = const [Color(0xFFFFC24D), Color(0xFF8A5A05)],

  /// A muted loop's meter, top and foot.
  final List<Color> meterMute = const [Color(0xFF6B6B75), Color(0xFF2E2E36)],

  /// Playing green: a playing loop's bar, and Mute mode's colour.
  final Color play = const Color(0xFF4CDA4A),

  /// Overdub amber.
  final Color dub = const Color(0xFFFFB020),

  /// Recording red.
  final Color rec = const Color(0xFFFF3B4E),

  /// A muted loop's bar.
  final Color mute = const Color(0xFF6B6B75),

  /// The Mixer foot mode's colour.
  final Color mixerMode = const Color(0xFF2DD4BF),

  /// The FX foot mode's colour.
  final Color fxMode = const Color(0xFFA78BFA),

  /// The Custom foot mode's colour.
  final Color customMode = const Color(0xFFF472B6),

  /// The colour Fade, Reverse, Speed, Peel, Multiply, Divide, Sessions and
  /// Tuner share; the band's chip names which.
  final Color toolMode = const Color(0xFF93C5FD),

  // The track states (`LOOK AND FEEL / Tokens`): one code on the screen, the
  // pedal LEDs and the encoder ring.

  /// Recording.
  final Color recording = const Color(0xFFFF3B4E),

  /// Overdub: amber, so recording and layering read apart at a glance.
  final Color overdub = const Color(0xFFFFB020),

  /// Playing.
  final Color playing = const Color(0xFF4CDA4A),

  /// Stopped.
  final Color stopped = const Color(0xFFF3F4F7),

  /// Muted.
  final Color mutedState = const Color(0xFF6B6B75),

  /// The edit panel's ground.
  final Color panel = const Color(0xFF121216),

  /// A popover over the panel.
  final Color popover = const Color(0xFF1A1A20),

  /// A popover's edge.
  final Color popoverEdge = const Color(0xFF33333C),

  /// A divider inside a sheet or a popover.
  final Color divider = const Color(0xFF1E1E24),

  /// A sheet's edge.
  final Color sheetEdge = const Color(0xFF2A2A32),

  /// A list row's edge in the add sheet.
  final Color listEdge = const Color(0xFF22222A),

  /// The stage under a sheet, dimmed.
  final Color sheetScrim = const Color(0x9E050506),

  /// Nothing: a fill or border that is off.
  final Color clear = const Color(0x00000000),

  /// The edit panel's fade over the loops, at its top (clear) and where it
  /// meets the panel.
  final Color panelFadeTop = const Color(0x00050506),

  /// See [panelFadeTop].
  final Color panelFadeBottom = const Color(0xB3050506),

  /// The panel's, the sheet's and the lifted block's drop shadow.
  final Color panelShadow = const Color(0xB3000000),

  /// The options popover's drop shadow.
  final Color popoverShadow = const Color(0xBF000000),

  /// A chain block while it is chosen.
  final Color skyBlock = const Color(0xFF13232E),

  /// A saved sound's ⋯ while the sound is not chosen (`FxMySounds`).
  final Color soundMore = const Color(0xFF17171C),

  /// A question over the add sheet: its card (`FxMySoundsDelete`).
  final Color ask = const Color(0xFF16161B),

  /// The shade under a question over the add sheet.
  final Color askScrim = const Color(0x8C050506),

  /// The soft shadow under the rack menu, a saved sound's menu and the
  /// delete question (`FxRackOptions`, `FxMySounds`, `FxMySoundsDelete`):
  /// black at 35%, so it lifts them without a dark band.
  final Color softShadow = const Color(0x59000000),

  /// The empty slot a moving block will drop into.
  final Color skyWash = const Color(0x0F38BDF8),

  /// The glow round a focused tile.
  final Color skyGlow = const Color(0x4038BDF8),

  /// The grey a list row shows while it is pressed.
  final Color rowPressed = const Color(0x1FFFFFFF),

  /// An empty track's dashed edge and ring.
  final Color empty = const Color(0xFF3A3A42),

  /// The encoder's focus: sky, since amber now reads as overdub.
  final Color focus = const Color(0xFF38BDF8),

  // Surfaces (`LOOK AND FEEL / Tokens`).

  /// The stage's ground.
  final Color ground = const Color(0xFF050506),

  /// A raised surface.
  final Color raised = const Color(0xFF15151A),

  /// A line.
  final Color line = const Color(0xFF26262C),

  // The track column (`LOOK AND FEEL / TrackMeter`, `TrackCol`, `TrackRing`).

  /// A column's edge when nothing colours it.
  final Color columnEdge = const Color(0xFF222228),

  /// The pedal number's box edge.
  final Color numberEdge = const Color(0xFF3A3A42),

  /// Light text: the pedal number, a chip's word, the queued cue's boundary.
  final Color inkSoft = const Color(0xFFD4D4DA),

  /// A muted track's name, and an empty column's hint.
  final Color inkDim = const Color(0xFF8C8C96),

  /// The FX chip's edge.
  final Color chipEdge = const Color(0xFF5A5A64),

  /// A bar segment's ground.
  final Color segment = const Color(0xFF24242B),

  /// A bar segment's ground on an empty track.
  final Color segmentEmpty = const Color(0xFF1C1C22),

  /// A stopped track's filled bar segments.
  final Color segmentStopped = const Color(0xFF5A5A64),

  /// The meter's dB marks and their figures.
  final Color meterMark = const Color(0x8C050506),

  /// The figures on the meter's dB marks.
  final Color meterMarkText = const Color(0xBF050506),

  /// The card behind a queued action, and the clearing bar.
  final Color cueCard = const Color(0xEB050506),

  /// The clearing bar's track.
  final Color clearTrack = const Color(0xFF2A2A31),

  /// The bar lines behind a wave.
  final Color waveLine = const Color(0xFF2A2A31),

  /// The ring's track.
  final Color ringTrack = const Color(0xFF1C1C22),

  /// The ring's dashed track on an empty column.
  final Color ringTrackEmpty = const Color(0xFF2A2A31),

  /// The top of a recording column's tint.
  final Color recordingTint = const Color(0xFF2B0A0F),

  /// The top of an overdubbing column's tint.
  final Color overdubTint = const Color(0xFF2A1D05),

  /// The playhead: the Waves line and the Rings dot (`TrackCol`,
  /// `TrackRing`).
  final Color playhead = const Color(0xFFFFFFFF),

  /// A Setup section's edge (`SETUP / Appearance`).
  final Color sectionEdge = const Color(0xFF1A1A1F),

  /// A chosen row's ground on Setup › Pedal lights.
  final Color rowChosen = const Color(0xFF111A22),

  /// An unchosen option's edge, and the Reset button's.
  final Color optionEdge = const Color(0xFF2E2E36),

  /// A chosen option's ground.
  final Color optionChosen = const Color(0xFF17171C),

  /// A preview tile's ground in an option.
  final Color previewTile = const Color(0xFF0B0B0E),

  /// The neutral meter a foot-mode preview draws: top, then foot.
  final List<Color> previewNeutral = const [
    Color(0xFF4A4A52),
    Color(0xFF222228),
  ],

  /// The pedal colours an Appearance preview shows, one per pedal.
  final List<Color> previewPedals = const [
    Color(0xFF3B82F6),
    Color(0xFFE879F9),
    Color(0xFFFACC15),
    Color(0xFF22D3EE),
    Color(0xFFFB7185),
    Color(0xFFF3F4F7),
    Color(0xFFA3E635),
    Color(0xFFFB923C),
    Color(0xFF818CF8),
  ],

  // The Setup-style pages of the redesign (SEG-238: Instruments, Choose a
  // sound, Played by), drawn with the boards' shared page parts.

  /// A page block's ground.
  final Color block = const Color(0xFF08080A),

  /// An outlined button's label.
  final Color buttonInk = const Color(0xFFD4D4DA),

  /// A slider's filled part.
  final Color sliderFill = const Color(0xFF3A3A44),

  /// Sounding: the dot beside what is playing.
  final Color live = const Color(0xFF4CDA4A),

  /// A focused block's glow: the sky at 25%.
  final Color focusGlow = const Color(0x4038BDF8),

  /// A white key.
  final Color keyWhite = const Color(0xFFE8E8EC),

  /// A white key's C label.
  final Color keyLabel = const Color(0xFF6B6B75),

  /// A C label on the notes editor's keys (`InstrKeyEdit`).
  final Color keyLabelDark = const Color(0xFF4A4A52),

  /// The words of a button that removes something (`InstrKeyEdit`).
  final Color remove = const Color(0xFFE5484D),

  /// The page under an instrument popup, dimmed to 72% (`InstrMidiInput`).
  final Color popupPageScrim = const Color(0xB8050506),

  /// An instrument popup's shadow: black at 45%.
  final Color popupPageShadow = const Color(0x73000000),

  /// A small tag's ground (`IN USE`, `MIDI`).
  final Color tag = const Color(0xFF1C1C22),

  /// An off switch's ground.
  final Color toggleOff = const Color(0xFF26262C),

  /// An off switch's knob.
  final Color knobOff = const Color(0xFF6B6B75),

  /// A note-range cell outside the range.
  final Color rangeOff = const Color(0xFF2A2A32),

  /// Choose a sound's picked-sound panel.
  final Color detail = const Color(0xFF0B0B0E),

  /// The picked-sound panel's edge.
  final Color detailEdge = const Color(0xFF1E1E24),

  /// A sheet over the editor (InstrModulate).
  final Color popup = const Color(0xFF16161B),

  /// That sheet's edge.
  final Color popupEdge = const Color(0xFF33333C),

  /// The page under that sheet, dimmed to 45%.
  final Color popupScrim = const Color(0x73050506),

  /// That sheet's shadow.
  final Color popupShadow = const Color(0xBF000000),

  /// How far modulation sweeps a control, on its bar: the sky at 28%.
  final Color modBand = const Color(0x4738BDF8),

  /// A full page keyboard's black keys.
  final Color pageKeyBlack = const Color(0xFF141418),

  /// The instrument editor's page under its header.
  final Color editor = const Color(0xFF0E0E12),

  /// The fill of the control the encoder turns.
  final Color focusFill = const Color(0xFF08131A),

  /// The encoder ring's track.
  final Color focusTrack = const Color(0xFF1E3A4A),

  /// A control's bar while another control is turned.
  final Color barIdle = const Color(0xFF5A5A64),

  /// A drawing's base line.
  final Color drawRule = const Color(0xFF22222A),

  /// The area under an envelope's line.
  final Color drawFill = const Color(0x1A38BDF8),

  /// A dashed add row's edge.
  final Color addEdge = const Color(0xFF3A3A42),
}) extends ThemeExtension<StagePalette> {
  /// The boards' colours.
  static const standard = StagePalette();

  /// The same roles at high contrast: lighter text, edges that show, black
  /// grounds and brighter state colours.
  static const highContrast = StagePalette(
    band: Color(0xFF000000),
    bandRule: Color(0xFF6E6E74),
    ink: Color(0xFFFFFFFF),
    muted: Color(0xFFD8D8D8),
    button: Color(0xFF0A0A0B),
    edge: Color(0xFF8A8A90),
    edgePressed: Color(0xFF8A8A90),
    sheet: Color(0xFF0A0A0B),
    record: Color(0xFFFF5470),
    noticeEdge: Color(0xFF8A8A90),
    accent: Color(0xFF7DD8FF),
    dim: Color(0xFFC4C4C8),
    faintText: Color(0xFFB4B4B4),
    soft: Color(0xFFFFFFFF),
    surface: Color(0xFF0A0A0B),
    rowEdge: Color(0xFF6E6E74),
    tileEdge: Color(0xFF6E6E74),
    well: Color(0xFF000000),
    bar: Color(0xFFA8A8AC),
    dashed: Color(0xFF8A8A90),
    sky: Color(0xFF7DD8FF),
    skyGround: Color(0xFF0A0A0B),
    green: Color(0xFF6EE77F),
    amber: Color(0xFFFFC24D),
    column: Color(0xFF000000),
    tileOff: Color(0xFF0A0A0B),
    tickOn: Color(0xFF8A8A90),
    faint: Color(0xFFA8A8AC),
    onCard: Color(0xFF000000),
    cellDark: Color(0xFF0A0A0B),
    cellInert: Color(0xFF8A8A90),
    play: Color(0xFF6EE77F),
    dub: Color(0xFFFFC24D),
    rec: Color(0xFFFF5470),
    mute: Color(0xFFB4B4B4),
    mixerMode: Color(0xFF5EEAD4),
    fxMode: Color(0xFFC9B4FF),
    customMode: Color(0xFFFFA3D1),
    toolMode: Color(0xFFB8DAFF),
    recording: Color(0xFFFF5470),
    overdub: Color(0xFFFFC24D),
    playing: Color(0xFF6EE77F),
    stopped: Color(0xFFFFFFFF),
    mutedState: Color(0xFFB4B4B4),
    panel: Color(0xFF0A0A0B),
    popoverEdge: Color(0xFF8A8A90),
    divider: Color(0xFF6E6E74),
    sheetEdge: Color(0xFF8A8A90),
    listEdge: Color(0xFF6E6E74),
    empty: Color(0xFF8A8A90),
    focus: Color(0xFF7DD8FF),
    ground: Color(0xFF000000),
    line: Color(0xFF6E6E74),
    columnEdge: Color(0xFF6E6E74),
    numberEdge: Color(0xFF8A8A90),
    inkSoft: Color(0xFFFFFFFF),
    inkDim: Color(0xFFC4C4C8),
    chipEdge: Color(0xFFA8A8AC),
    waveLine: Color(0xFF8A8A90),
    ringTrackEmpty: Color(0xFF8A8A90),
    sectionEdge: Color(0xFF6E6E74),
    optionEdge: Color(0xFF8A8A90),
    block: Color(0xFF000000),
    buttonInk: Color(0xFFFFFFFF),
    sliderFill: Color(0xFF6E6E74),
    live: Color(0xFF6EE77F),
    keyLabel: Color(0xFF4A4A52),
    remove: Color(0xFFFF7A7E),
    knobOff: Color(0xFFB4B4B4),
    detail: Color(0xFF000000),
    detailEdge: Color(0xFF6E6E74),
    popupEdge: Color(0xFF8A8A90),
    editor: Color(0xFF0A0A0B),
    focusFill: Color(0xFF0A0A0B),
    barIdle: Color(0xFFA8A8AC),
    drawRule: Color(0xFF6E6E74),
    addEdge: Color(0xFF8A8A90),
  );

  /// [mode]'s colour (`Foot modes: the rules`), shown only on the band's
  /// chip, the Mode pedal's cell and its LED. Tracks is white.
  Color footMode(InteractionMode mode) => switch (mode) {
    InteractionMode.record => ink,
    InteractionMode.mute => play,
    InteractionMode.mixer => mixerMode,
    InteractionMode.fx => fxMode,
    InteractionMode.custom => customMode,
    InteractionMode.fade ||
    InteractionMode.reverse ||
    InteractionMode.speed ||
    InteractionMode.transpose ||
    InteractionMode.quantize ||
    InteractionMode.tempo ||
    InteractionMode.bounce ||
    InteractionMode.backing ||
    InteractionMode.peel ||
    InteractionMode.multiply ||
    InteractionMode.divide ||
    InteractionMode.sessions ||
    InteractionMode.tuner => toolMode,
  };

  @override
  StagePalette copyWith() => this;

  @override
  StagePalette lerp(StagePalette? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// The [StagePalette] of a [BuildContext].
extension StagePaletteX on BuildContext {
  /// The [StagePalette] for this context.
  StagePalette get stagePalette => Theme.of(this).extension<StagePalette>()!;
}
