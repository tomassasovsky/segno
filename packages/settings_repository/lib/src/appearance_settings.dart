import 'package:meta/meta.dart';

/// How each track column draws its loop (Setup › Appearance, SEG-229).
enum TrackView {
  /// A level meter with the loop's bars over it: the default.
  meters,

  /// A ring that fills as the loop goes round.
  rings,

  /// The loop's waveform with the playhead over it.
  waves,
}

/// The colour an overdub draws in on the screen, the pedals and the ring.
enum OverdubColour {
  /// Amber, so layering reads apart from recording: the default.
  amber,

  /// Red, as recording.
  red,
}

/// The stage's text size.
enum StageTextSize {
  /// As the boards draw it: the default.
  normal,

  /// Larger.
  large,
}

/// Whether a row at the stage's foot names what each pedal does next.
enum PedalStripSetting {
  /// No strip: the default.
  off,

  /// The strip shows.
  on,
}

/// What each track shows while the pedals are in Mixer mode.
enum MixerModeShows {
  /// The level.
  level,

  /// The level and the pan: the default.
  levelAndPan,
}

/// Whether the stage moves.
enum StageMotion {
  /// Waiting actions blink and panels slide: the default.
  full,

  /// Blinks become a steady outline and panels fade.
  reduced,
}

/// How Setup opens.
enum SetupOpensAs {
  /// A sheet over the stage, which keeps the tracks in view: the default.
  sheet,

  /// The whole screen.
  fullScreen,
}

/// The colour each pedal's LED and action bar take.
enum PedalColours {
  /// One colour per pedal: the default.
  onePerPedal,

  /// White on every pedal.
  allWhite,

  /// The colours set in Pedals.
  custom,
}

/// What keeps its colour while the pedals run a foot mode.
enum FootModeColours {
  /// The pedals keep their colours: the default.
  pedalColours,

  /// The loops keep their state colours.
  loopColours,
}

/// The display choices Setup › Appearance makes (SEG-229). The contrast
/// choice is the high-contrast setting, kept on its own.
@immutable
class AppearanceSettings {
  /// Creates an [AppearanceSettings]; every choice defaults as the board
  /// draws it.
  const new({
    this.trackView = TrackView.meters,
    this.overdubColour = OverdubColour.amber,
    this.textSize = StageTextSize.normal,
    this.pedalStrip = PedalStripSetting.off,
    this.mixerMode = MixerModeShows.levelAndPan,
    this.motion = StageMotion.full,
    this.setupOpensAs = SetupOpensAs.sheet,
    this.pedalColours = PedalColours.onePerPedal,
    this.footModeColours = FootModeColours.pedalColours,
  });

  /// How the track columns draw their loops.
  final TrackView trackView;

  /// The overdub colour.
  final OverdubColour overdubColour;

  /// The stage's text size.
  final StageTextSize textSize;

  /// Whether the pedal strip shows.
  final PedalStripSetting pedalStrip;

  /// What Mixer mode shows on each track.
  final MixerModeShows mixerMode;

  /// Whether the stage moves.
  final StageMotion motion;

  /// How Setup opens.
  final SetupOpensAs setupOpensAs;

  /// The pedals' colours.
  final PedalColours pedalColours;

  /// What keeps its colour in a foot mode.
  final FootModeColours footModeColours;

  /// Returns a copy with the given choices.
  AppearanceSettings copyWith({
    TrackView? trackView,
    OverdubColour? overdubColour,
    StageTextSize? textSize,
    PedalStripSetting? pedalStrip,
    MixerModeShows? mixerMode,
    StageMotion? motion,
    SetupOpensAs? setupOpensAs,
    PedalColours? pedalColours,
    FootModeColours? footModeColours,
  }) => AppearanceSettings(
    trackView: trackView ?? this.trackView,
    overdubColour: overdubColour ?? this.overdubColour,
    textSize: textSize ?? this.textSize,
    pedalStrip: pedalStrip ?? this.pedalStrip,
    mixerMode: mixerMode ?? this.mixerMode,
    motion: motion ?? this.motion,
    setupOpensAs: setupOpensAs ?? this.setupOpensAs,
    pedalColours: pedalColours ?? this.pedalColours,
    footModeColours: footModeColours ?? this.footModeColours,
  );

  @override
  bool operator ==(Object other) =>
      other is AppearanceSettings &&
      other.trackView == trackView &&
      other.overdubColour == overdubColour &&
      other.textSize == textSize &&
      other.pedalStrip == pedalStrip &&
      other.mixerMode == mixerMode &&
      other.motion == motion &&
      other.setupOpensAs == setupOpensAs &&
      other.pedalColours == pedalColours &&
      other.footModeColours == footModeColours;

  @override
  int get hashCode => Object.hash(
    trackView,
    overdubColour,
    textSize,
    pedalStrip,
    mixerMode,
    motion,
    setupOpensAs,
    pedalColours,
    footModeColours,
  );
}
