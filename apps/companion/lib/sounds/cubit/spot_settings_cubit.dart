import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion/sounds/cubit/switches.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'spot_settings_state.dart';

/// What the player seldom sets for one input, track or output: its name, how
/// long it fades, which way it plays and whether its echoes ring out.
class SpotSettingsCubit extends Cubit<SpotSettingsState> {
  new({required this._console, required this._spot})
    : super(const SpotSettingsState()) {
    _show();
    for (final key in [
      StateKeys.fade,
      StateKeys.directions,
      StateKeys.trails,
    ]) {
      _hearing.add(_console.watchValue<StateValue>(key).listen((_) => _show()));
    }
  }

  final ConsoleRepository _console;
  final BoardPlace _spot;
  final List<StreamSubscription<void>> _hearing = [];
  late final Switches _switches = Switches(console: _console);
  ControlHold? _fading;

  /// The track this is about, or null for an input or an output.
  int? get _channel => _spot.stage == BoardStage.track ? _spot.index : null;

  FadeInfo? get _fade => _console.value<FadeInfo>(StateKeys.fade);

  // Read as a whole each time: all of them are there with the first.
  void _show() {
    if (isClosed) return;
    final channel = _channel;
    emit(
      SpotSettingsState(
        fade: switch ((channel, _fade)) {
          (final channel?, final info?) => (
            unit: info.unit,
            time: info.of(channel),
            rest: info.time,
          ),
          _ => null,
        },
        direction: channel == null
            ? null
            : _console
                  .value<DirectionsInfo>(StateKeys.directions)
                  ?.tracks
                  .elementAtOrNull(channel),
        trails: _console.value<TrailsInfo>(StateKeys.trails)?.spots[_spot.text],
      ),
    );
  }

  /// Calls it [name], or says with [onRefused] that the console did not.
  Future<void> rename(String name, {void Function()? onRefused}) async {
    final answer = await _console.send(
      RenameSpot(spot: _spot.text, name: name),
    );
    if (answer.status != ResultStatus.ok) onRefused?.call();
  }

  /// The finger turns how long the track fades to [time], in the unit that
  /// there is. It is then a time of its own.
  void turnFade(double time) {
    final channel = _channel;
    final fade = _fade;
    if (channel == null || fade == null) return;
    (_fading ??= _console.hold(
      back: SetFadeTime(channel: channel, time: fade.own[channel]),
    )).turn(SetFadeTime(channel: channel, time: time));
  }

  /// The finger leaves it.
  void releaseFade() {
    final hold = _fading;
    _fading = null;
    if (hold != null) unawaited(hold.release());
  }

  /// Lets every track count how long it fades in [unit].
  void setFadeUnit(FadeUnit unit) => unawaited(
    _switches.turn(
      (isSeconds) => SetFadeUnit(isSeconds ? FadeUnit.seconds : FadeUnit.loops),
      now: switch (state.fade) {
        null => null,
        (:final unit, time: _, rest: _) => unit == FadeUnit.seconds,
      },
      to: unit == FadeUnit.seconds,
    ),
  );

  /// Lets the track play backwards when [reversed], or as it was recorded.
  void setReversed({required bool reversed}) {
    final channel = _channel;
    if (channel == null) return;
    unawaited(
      _switches.turn(
        (on) => SetTrackReversed(channel: channel, reversed: on),
        now: state.direction?.reversed,
        to: reversed,
      ),
    );
  }

  /// Lets the echoes of its pedals ring out after Stop when [on].
  void setTrails({required bool on}) =>
      unawaited(_console.send(SetTrails(spot: _spot.text, on: on)));

  @override
  Future<void> close() async {
    releaseFade();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
