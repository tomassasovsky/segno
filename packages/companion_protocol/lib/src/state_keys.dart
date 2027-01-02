import 'package:companion_protocol/src/wire.dart';

/// The keys of the console's state.
abstract final class StateKeys {
  /// The key of a `RigInfo`.
  static const String rig = 'rig';

  /// The key of a `TransportInfo`.
  static const String transport = 'transport';

  /// The key of a `ClickInfo`.
  static const String click = 'click';

  /// The key of a `ShelfInfo`.
  static const String shelf = 'shelf';

  /// The key of an `InstrumentsInfo`.
  static const String instruments = 'instruments';

  /// The key of a `SessionsInfo`.
  static const String sessions = 'sessions';

  /// The key of a `TakesInfo`.
  static const String takes = 'takes';

  /// The key of a `RoutingInfo`.
  static const String routing = 'routing';

  /// The key of a `ListenInfo`.
  static const String listen = 'listen';

  /// The key of a `SharedBoardsInfo`.
  static const String sharedBoards = 'sharedBoards';

  /// The key of a `BackingInfo`.
  static const String backing = 'backing';

  /// The key of a `ClickPanInfo`.
  static const String clickPan = 'clickPan';

  /// The key of a `FadeInfo`.
  static const String fade = 'fade';

  /// The key of a `DirectionsInfo`.
  static const String directions = 'directions';

  /// The key of a `TrailsInfo`.
  static const String trails = 'trails';

  /// The key of a `FootswitchesInfo`.
  static const String footswitches = 'footswitches';

  /// The key of a `RecordingInfo`.
  static const String recording = 'recording';

  /// The key of a `PlaybackInfo`.
  static const String playback = 'playback';

  /// The key of a `LoopModesInfo`.
  static const String loopModes = 'loopModes';

  /// What the key of every [board] starts with.
  static const String boardPrefix = 'board/';

  /// What the key of every [knobs] starts with.
  static const String knobsPrefix = 'knobs/';

  static const String _trackPrefix = 'track/';
  static const String _inputPrefix = 'input/';
  static const String _outputPrefix = 'output/';

  /// The key of the `TrackInfo` of track [channel], from 0.
  static String track(int channel) => '$_trackPrefix$channel';

  /// The key of the `InputInfo` of input [id], from 0. An instrument is input
  /// 32 plus its slot, and a stereo pair is its left input.
  static String input(int id) => '$_inputPrefix$id';

  /// The key of the `OutputMixInfo` of output [id], an `OutputInfo.id`.
  static String output(int id) => '$_outputPrefix$id';

  /// The key of the `BoardInfo` of [spot], a `BoardPlace.text`.
  static String board(String spot) => '$boardPrefix$spot';

  /// The key of the `KnobsInfo` of [spot], a `BoardPlace.text`.
  static String knobs(String spot) => '$knobsPrefix$spot';

  /// The track that [key] is about, or null when it is no track's.
  static int? channelOf(String key) => _numberAfter(_trackPrefix, key);

  /// The input that [key] is about, or null when it is no input's.
  static int? inputOf(String key) => _numberAfter(_inputPrefix, key);

  /// The output that [key] is about, or null when it is no output's.
  static int? outputOf(String key) => _numberAfter(_outputPrefix, key);

  static int? _numberAfter(String prefix, String key) => key.startsWith(prefix)
      ? parseWireInt(key.substring(prefix.length))
      : null;
}
