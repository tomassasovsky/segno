import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/waiting_edits.dart';
import 'package:segno/looper/application/backing_settings.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:segno/looper/model/sound_rig.dart';

/// How each output, the backing track and the click sound, for the companion
/// app.
class OutputMixArea extends BridgeArea {
  /// Creates an [OutputMixArea].
  new({
    required this._looper,
    required this._mix,
    required this._fxPersistence,
    required this._backing,
    required bool Function() shutsDown,
  }) : _edits = WaitingEdits(
         mix: _mix,
         looper: _looper,
         fxPersistence: _fxPersistence,
         shutsDown: shutsDown,
       );

  /// The most gain the backing track takes. An output takes no more than 1.
  static const _loudestBacking = 2.0;

  final LooperRepository _looper;
  final MixSettingsCoordinator _mix;
  final FxChainPersistence _fxPersistence;
  final BackingSettings _backing;

  final WaitingEdits _edits;

  @override
  Iterable<Stream<Object?>> get wakes => [
    _looper.looperState,
    _looper.mixChanges,
    _backing.mixOwner.changes,
    _backing.clickPanOwner.changes,
  ];

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    final state = _looper.lastState;
    for (var output = 0; output < SoundRig.of(state).buses; output++) {
      final OutputBus(:level, :balance, :muted, :mono) = state.outputSetup.of(
        output,
      );
      view[StateKeys.output(output)] = OutputMixInfo(
        gain: level,
        pan: balance,
        muted: muted,
        mono: mono,
      );
    }
    final backing = _backing.mixOwner.live;
    view[StateKeys.backing] = BackingInfo(
      gain: backing.level,
      pan: backing.pan,
    );
    view[StateKeys.clickPan] = ClickPanInfo(pan: _backing.clickPanOwner.live);
  }

  /// Sets how loud an output is.
  Future<CommandAnswer> setOutputLevel(SetOutputLevel command) => _setOutput(
    command,
    command.output,
    refusal: refusalOutside(command.gain),
    write: () => _mix.setOutputLevel(bus: command.output, level: command.gain),
  );

  /// Sets the balance between the jacks of an output.
  Future<CommandAnswer> setOutputPan(SetOutputPan command) => _setOutput(
    command,
    command.output,
    refusal: refusalOutside(command.pan, from: -1),
    write: () =>
        _mix.setOutputBalance(bus: command.output, balance: command.pan),
  );

  /// Silences an output or lets it be heard.
  Future<CommandAnswer> setOutputMute(SetOutputMute command) => _setOutput(
    command,
    command.output,
    write: () => _mix.setOutputMute(bus: command.output, muted: command.muted),
  );

  /// Sets whether both jacks of an output play the same.
  Future<CommandAnswer> setOutputMono(SetOutputMono command) => _setOutput(
    command,
    command.output,
    write: () => _mix.setOutputMono(bus: command.output, mono: command.mono),
  );

  Future<CommandAnswer> _setOutput(
    Command command,
    int output, {
    required Future<MixSettingsOutcome> Function() write,
    CommandReason? refusal,
  }) => _edits.run(
    command.control,
    refusal: () {
      final state = _looper.lastState;
      return output < 0 || output >= SoundRig.of(state).buses
          ? CommandReason.notFound
          : refusal ?? refusalOfInterface(state);
    },
    write: () async => answerOfMix(await write()),
  );

  /// Sets how loud the backing track is.
  Future<CommandAnswer> setBackingLevel(SetBackingLevel command) => _set(
    _backing.mixOwner,
    refusal: refusalOutside(command.gain, to: _loudestBacking),
    write: () => _backing.setLevel(command.gain),
  );

  /// Sets the balance of the backing track.
  Future<CommandAnswer> setBackingPan(SetBackingPan command) => _set(
    _backing.mixOwner,
    refusal: refusalOutside(command.pan, from: -1),
    write: () => _backing.setPan(command.pan),
  );

  /// Sets where the click is between left and right.
  Future<CommandAnswer> setClickPan(SetClickPan command) => _set(
    _backing.clickPanOwner,
    refusal: refusalOutside(command.pan, from: -1),
    write: () => _backing.setClickPan(command.pan),
  );

  Future<CommandAnswer> _set(
    SettingsOwner<Object, Object?> owner, {
    required CommandReason? refusal,
    required Future<SettingOutcome> Function() write,
  }) async {
    final refused =
        refusal ??
        (_fxPersistence.sessionTransitionActive
            ? CommandReason.sessionBusy
            : refusalOfSetting(owner));
    return refused == null
        ? answerOfSetting(await write())
        : CommandAnswer.refused(refused);
  }

  @override
  Future<void> close() => _edits.close();
}
