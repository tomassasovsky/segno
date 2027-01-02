import 'package:audio_values/audio_values.dart';
import 'package:companion_protocol/src/quantize_json.dart';
import 'package:companion_protocol/src/state_keys.dart';
import 'package:companion_protocol/src/wire.dart';
import 'package:equatable/equatable.dart';

part 'state_value_effects.dart';
part 'state_value_library.dart';
part 'state_value_loop.dart';
part 'state_value_loop_modes.dart';
part 'state_value_mix.dart';
part 'state_value_routing.dart';
part 'state_value_spots.dart';

/// What one key of the console's state holds. A key changes as a whole, so
/// nobody merges inside a value.
sealed class StateValue extends WireValue {
  /// Creates a [StateValue].
  const new();

  /// Reads the value of [key], or returns null for a key this side does not
  /// know: a newer console may send more.
  static StateValue? fromJson(
    String key,
    Map<String, Object?> json,
  ) => switch (key) {
    StateKeys.rig => RigInfo.fromJson(json),
    StateKeys.transport => TransportInfo.fromJson(json),
    StateKeys.click => ClickInfo.fromJson(json),
    StateKeys.shelf => ShelfInfo.fromJson(json),
    StateKeys.instruments => InstrumentsInfo.fromJson(json),
    StateKeys.sessions => SessionsInfo.fromJson(json),
    StateKeys.takes => TakesInfo.fromJson(json),
    StateKeys.routing => RoutingInfo.fromJson(json),
    StateKeys.listen => ListenInfo.fromJson(json),
    StateKeys.sharedBoards => SharedBoardsInfo.fromJson(json),
    StateKeys.backing => BackingInfo.fromJson(json),
    StateKeys.clickPan => ClickPanInfo.fromJson(json),
    StateKeys.fade => FadeInfo.fromJson(json),
    StateKeys.directions => DirectionsInfo.fromJson(json),
    StateKeys.trails => TrailsInfo.fromJson(json),
    StateKeys.recording => RecordingInfo.fromJson(json),
    StateKeys.playback => PlaybackInfo.fromJson(json),
    StateKeys.loopModes => LoopModesInfo.fromJson(json),
    StateKeys.footswitches => FootswitchesInfo.fromJson(json),
    _ when StateKeys.channelOf(key) != null => TrackInfo.fromJson(json),
    _ when StateKeys.inputOf(key) != null => InputInfo.fromJson(json),
    _ when StateKeys.outputOf(key) != null => OutputMixInfo.fromJson(json),
    _ when key.startsWith(StateKeys.boardPrefix) => BoardInfo.fromJson(json),
    _ when key.startsWith(StateKeys.knobsPrefix) => KnobsInfo.fromJson(json),
    _ => null,
  };
}

List<Map<String, Object?>> _jsonOf(List<WireValue> values) => [
  for (final value in values) value.toJson(),
];
