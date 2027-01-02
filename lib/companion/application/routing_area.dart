import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/monitor_routing.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/companion/application/waiting_edits.dart';
import 'package:segno/l10n/localized.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/backing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:settings_repository/settings_repository.dart';

/// Which outputs everything plays in, for the companion app.
class RoutingArea extends BridgeArea {
  /// Creates a [RoutingArea].
  new({
    required this._looper,
    required this._mix,
    required this._settings,
    required this._fxPersistence,
    required this._tempo,
    required this._backing,
    required this._outputs,
    required this._undo,
    required bool Function() shutsDown,
    required this._log,
  }) : _edits = WaitingEdits(
         mix: _mix,
         looper: _looper,
         fxPersistence: _fxPersistence,
         shutsDown: shutsDown,
       );

  final LooperRepository _looper;
  final MixSettingsCoordinator _mix;
  final SettingsRepository _settings;
  final FxChainPersistence _fxPersistence;
  final TempoSettings _tempo;
  final BackingSettings _backing;
  final OutputsCubit _outputs;
  final EditUndo _undo;
  final LogSink _log;

  final WaitingEdits _edits;
  Future<void> _last = Future.value();

  @override
  Iterable<Stream<Object?>> get wakes => [
    _looper.looperState,
    _looper.mixChanges,
    _looper.monitorChanges,
    _looper.rigReplaced,
    _tempo.stream,
    _backing.mixOwner.changes,
    _outputs.stream,
  ];

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    final state = _looper.lastState;
    final rig = SoundRig.of(state);
    final SoundRig(:buses, outputChannels: channels) = rig;
    view[StateKeys.routing] = RoutingInfo(
      outputs: [
        for (var bus = 0; bus < buses; bus++)
          OutputInfo(
            id: bus,
            name: ask.l10n.outputName(
              _outputs.state.names,
              bus,
              channels: channels,
            ),
            jacks: ask.l10n.outputBusLabel(bus, channels: channels),
          ),
      ],
      plays: {
        for (final source in [
          for (final (:input, paired: _) in [...rig.inputs, ...rig.instruments])
            PlaySource.input(input),
          for (final channel in rig.channels) PlaySource.track(channel),
          const PlaySource.backing(),
          const PlaySource.click(),
        ])
          source.text: [
            for (var bus = 0; bus < buses; bus++)
              if (outputMaskDrivesBus(_maskOf(source, state), bus)) bus,
          ],
      },
    );
  }

  /// The jacks [source] is heard in. An input that is off is heard in none,
  /// whatever it was sent to before.
  int _maskOf(PlaySource source, LooperState state) => switch (source) {
    PlaySource(kind: .input, :final index!) =>
      _looper.monitorMode(index) == MonitorMode.off
          ? 0
          : _looper.monitorOutput(index),
    PlaySource(kind: .track, :final index!) => TrackRoute.of(state, index).mask,
    PlaySource(kind: .backing) => _backing.mixOwner.live.outputMask,
    PlaySource() => _tempo.state.clickOutputMask,
  };

  /// Sets whether a source plays in an output.
  Future<CommandAnswer> setPlaysIn(
    SetPlaysIn command, {
    required String deviceId,
  }) async {
    final source = PlaySource.tryParse(command.source);
    if (source == null) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    return await _edit(
      command.control,
      refusal: () => _refusal(source, output: command.output),
      write: () => _write(source, command, deviceId),
    );
  }

  /// Sets when an input is heard while it is played, or both of a pair.
  Future<CommandAnswer> setHeard(
    SetInputHeard command, {
    required String deviceId,
  }) {
    final source = PlaySource.input(command.input);
    final mode = switch (command.heard) {
      InputHeard.off => MonitorMode.off,
      InputHeard.auto => MonitorMode.auto,
      InputHeard.on => MonitorMode.on,
    };
    return _edit(
      command.control,
      refusal: () => _refusal(source),
      write: () async {
        final modes = {
          for (final MapEntry(key: member, value: heard) in _heardOf(
            source,
          ).entries)
            if (heard != mode) member: mode,
        };
        return modes.isEmpty
            ? const CommandAnswer.ok()
            : await _changeInputs(source, (
                masks: const {},
                modes: modes,
              ), deviceId);
      },
    );
  }

  /// Why [source] cannot be changed now, or not to play in [output].
  CommandReason? _refusal(PlaySource source, {int? output}) {
    final rig = SoundRig.of(_looper.lastState);
    if (output != null && (output < 0 || output >= rig.buses)) {
      return CommandReason.notFound;
    }
    return switch (source) {
      PlaySource(kind: .input, :final index!)
          when [
            ...rig.inputs,
            ...rig.instruments,
          ].any((each) => each.input == index) =>
        // Its saved routes are not on the rig, so nothing may be saved over
        // them.
        _fxPersistence.inputRestoreFailed ? CommandReason.sessionBusy : null,
      PlaySource(kind: .track, :final index!)
          when rig.channels.contains(index) =>
        null,
      PlaySource(kind: .backing) => refusalOfSetting(_backing.mixOwner),
      PlaySource(kind: .click) => null,
      _ => CommandReason.notFound,
    };
  }

  /// Runs [write] after the ones before it: each adds to or takes from the
  /// outputs that the last one left. [refusal] is asked once it has its turn.
  Future<CommandAnswer> _edit(
    Object control, {
    required CommandReason? Function() refusal,
    required Future<CommandAnswer> Function() write,
  }) {
    final revision = _looper.sessionRevision;
    final done = _last.then((_) async {
      // The route of a track that a Bounce holds goes in once that ended, so
      // the next edit would still find the outputs from before it.
      await _looper.settleBounce();
      return revision == _looper.sessionRevision
          ? await _edits.run(control, refusal: refusal, write: write)
          : const CommandAnswer.refused(CommandReason.sessionBusy);
    });
    _last = done.then((_) {}, onError: (_) {});
    return done;
  }

  /// Keeps the step [back] of a change to [source], or to whether it plays in
  /// [output], made in the session [revision], and answers its key. It is
  /// refused once the change no longer [stands], also when that happens while
  /// it waits for its turn.
  String _keep(
    PlaySource source,
    String deviceId, {
    required int? output,
    required int revision,
    required bool Function() stands,
    required Future<CommandAnswer> Function() back,
  }) => _undo.keep(
    deviceId,
    EditStep(
      revision: revision,
      stands: stands,
      back: () => _edit(
        (source, 'back'),
        refusal: () => stands()
            ? _refusal(source, output: output)
            : CommandReason.notFound,
        write: back,
      ),
    ),
  );

  Future<CommandAnswer> _write(
    PlaySource source,
    SetPlaysIn command,
    String deviceId,
  ) async {
    final SetPlaysIn(:output, :on) = command;
    final state = _looper.state;
    final revision = _looper.sessionRevision;
    final before = _maskOf(source, state);
    if (outputMaskDrivesBus(before, output) == on) {
      return const CommandAnswer.ok();
    }
    final after = toggledBusMask(
      before,
      output,
      channels: state.status.outputChannels,
    );
    return source.kind == PlaySourceKind.input
        ? await _changeInputs(
            source,
            monitorRoutes(_heardOf(source), after, hear: on),
            deviceId,
            output: output,
          )
        : await _route(
            source,
            after,
            undo: () => _keep(
              source,
              deviceId,
              output: output,
              revision: revision,
              stands: () => _maskOf(source, _looper.state) == after,
              back: () => _route(source, before),
            ),
          );
  }

  /// Plays a track, the backing track or the click through the jacks of
  /// [mask]. [undo] keeps the step back, once it is done.
  Future<CommandAnswer> _route(
    PlaySource source,
    int mask, {
    String Function()? undo,
  }) async {
    final answer = switch (source) {
      PlaySource(kind: .track, :final index!) => answerOfMix(
        await _mix.setTrackOutput(channel: index, mask: mask),
      ),
      PlaySource(kind: .backing) => answerOfSetting(
        await _backing.setOutput(mask),
      ),
      _ => await _routeClick(mask),
    };
    return answer.status == ResultStatus.ok
        ? CommandAnswer.ok(reason: answer.reason, undo: undo?.call())
        : answer;
  }

  Future<CommandAnswer> _routeClick(int mask) async {
    try {
      return answerOf(await _tempo.setClickOutput(mask));
    } on Object catch (error, stack) {
      // It saves last, so the click is heard there all the same.
      _log.error('companion click route save', error: error, stack: stack);
      return const CommandAnswer.ok(reason: CommandReason.notSaved);
    }
  }

  /// Puts [after] into the inputs of [source], and keeps the step back. It is
  /// refused once one of them is heard at another time or plays elsewhere.
  Future<CommandAnswer> _changeInputs(
    PlaySource source,
    MonitorRoutes after,
    String deviceId, {
    int? output,
  }) async {
    final heard = _heardOf(source);
    final before = (
      masks: {
        for (final member in after.masks.keys)
          member: _looper.monitorOutput(member),
      },
      modes: {for (final member in after.modes.keys) member: heard[member]!},
    );
    final revision = _looper.sessionRevision;
    final saved = await _applyInputs(after);
    return CommandAnswer.ok(
      reason: saved.reason,
      undo: _keep(
        source,
        deviceId,
        output: output,
        revision: revision,
        stands: () =>
            after.masks.entries.every(
              (each) => _looper.monitorOutput(each.key) == each.value,
            ) &&
            {...heard, ...after.modes}.entries.every(
              (each) => _looper.monitorMode(each.key) == each.value,
            ),
        back: () => _applyInputs(before),
      ),
    );
  }

  /// When the input of [source] is heard, or both of a pair, the left first.
  Map<int, MonitorMode> _heardOf(PlaySource source) => {
    for (final member in _looper.lastState.inputSetup.membersOf(source.index!))
      member: _looper.monitorMode(member),
  };

  Future<CommandAnswer> _applyInputs(MonitorRoutes routes) async {
    try {
      await applyMonitorRoutes(
        repository: _looper,
        settings: _settings,
        persistence: _fxPersistence,
        routes: routes,
      );
      return const CommandAnswer.ok();
    } on Object catch (error, stack) {
      _log.error('companion input route save', error: error, stack: stack);
      return const CommandAnswer.ok(reason: CommandReason.notSaved);
    }
  }

  @override
  Future<void> close() => _edits.close();
}
