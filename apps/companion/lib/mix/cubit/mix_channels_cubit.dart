import 'dart:async';

import 'package:audio_values/audio_values.dart';
import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'mix_channels_state.dart';

/// The levels, the pans and the mutes of the console's inputs and outputs, and
/// of what it plays itself.
class MixChannelsCubit extends Cubit<MixChannelsState> {
  new({required this._console}) : super(const MixChannelsState()) {
    _hearing.addAll([
      _console.inputs.listen((ids) {
        _inputs = ids;
        _hearValues();
        _show();
      }),
      _console.watchValue<RoutingInfo>(StateKeys.routing).listen((_) {
        _hearValues();
        _show();
      }),
      _console
          .watchValue<BackingInfo>(StateKeys.backing)
          .listen((_) => _show()),
      _console.watchValue<ClickInfo>(StateKeys.click).listen((_) => _show()),
    ]);
    _show();
  }

  final ConsoleRepository _console;
  final List<StreamSubscription<void>> _hearing = [];

  /// The values of the inputs and the outputs, by their keys.
  final Map<String, StreamSubscription<void>> _values = {};
  List<int> _inputs = const [];

  /// The fingers that are down, by the control they hold.
  final Map<Object, ControlHold> _holds = {};

  List<OutputInfo> get _outputs =>
      _console.value<RoutingInfo>(StateKeys.routing)?.outputs ?? const [];

  void _hearValues() {
    final keys = {
      for (final id in _inputs) StateKeys.input(id),
      for (final output in _outputs) StateKeys.output(output.id),
    };
    for (final key in _values.keys.toSet().difference(keys)) {
      unawaited(_values.remove(key)?.cancel());
    }
    for (final key in keys) {
      _values[key] ??= _console
          .watchValue<StateValue>(key)
          .listen((_) => _show());
    }
  }

  // Read as a whole each time: the values of one patch are told one by one,
  // and all of them are there with the first.
  void _show() {
    if (isClosed) return;
    emit(
      MixChannelsState(
        channels: [
          for (final id in _inputs)
            if (_console.value<InputInfo>(StateKeys.input(id))
                case final input?)
              MixChannel(
                kind: MixChannelKind.input,
                index: id,
                name: input.name,
                gain: input.gain,
                pan: input.pan,
                isMuted: input.muted,
              ),
          if (_console.value<BackingInfo>(StateKeys.backing) case BackingInfo(
            :final gain,
          ))
            MixChannel(kind: MixChannelKind.backing, gain: gain),
          if (_console.value<ClickInfo>(StateKeys.click) case ClickInfo(
            :final gain,
          ))
            MixChannel(kind: MixChannelKind.click, gain: gain),
          for (final OutputInfo(:id, :name) in _outputs)
            if (_console.value<OutputMixInfo>(StateKeys.output(id))
                case final output?)
              MixChannel(
                kind: MixChannelKind.output,
                index: id,
                name: name,
                gain: output.gain,
                pan: output.pan,
                isMuted: output.muted,
              ),
        ],
      ),
    );
  }

  /// A finger touches the fader of [channel].
  void holdLevel(MixChannel channel) =>
      _hold(channel.levelCommand(channel.gain));

  /// The finger has the fader of [channel] at [travel], 0 to 1.
  void turnLevel(MixChannel channel, double travel) =>
      _turn(channel.levelCommand(channel.gainAt(travel)));

  void releaseLevel(MixChannel channel) => _release(channel.levelCommand(0));

  /// A finger touches the pan of [channel].
  void holdPan(MixChannel channel) {
    if (channel.pan case final pan?) _hold(channel.panCommand(pan));
  }

  /// The finger has the pan of [channel] at [pan], -1 to 1.
  void turnPan(MixChannel channel, double pan) =>
      _turn(channel.panCommand(pan));

  void releasePan(MixChannel channel) => _release(channel.panCommand(0));

  void _hold(Command back) =>
      _holds[back.control] ??= _console.hold(back: back);

  void _turn(Command command) => _holds[command.control]?.turn(command);

  void _release(Command command) =>
      unawaited(_holds.remove(command.control)?.release());

  /// Mutes [channel], or brings it in.
  void toggleMute(MixChannel channel) {
    final muted = channel.isMuted;
    final id = channel.index;
    if (muted == null) return;
    Command mute({required bool on}) => channel.kind == MixChannelKind.input
        ? SetInputMute(input: id, muted: on)
        : SetOutputMute(output: id, muted: on);
    unawaited(
      _console.edit(
        mute(on: !muted),
        back: mute(on: muted),
      ),
    );
  }

  @override
  Future<void> close() async {
    // A finger may still be down when the page goes away.
    for (final hold in _holds.values) {
      unawaited(hold.release());
    }
    await Future.wait([
      for (final heard in [..._hearing, ..._values.values]) heard.cancel(),
    ]);
    await super.close();
  }
}
