import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart'
    show
        ClickMode,
        EngineReopened,
        FxAddress,
        FxStage,
        LiveSource,
        LooperState,
        MonitorMode,
        ReopenOutcome,
        outputMaskDrivesBus;
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/audio_setup/view/audio_interfaces.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/notices/notices.dart';

/// Raises the console's standing conditions as must-act messages, and clears
/// each the moment it is over (#1562). The top bar of whatever screen is up
/// shows the one that matters most, so a lost interface is on every screen,
/// the performance views and the settings pages included, and the stage
/// itself never moves for it.
///
/// - The pinned audio interface is gone, or the boot waits for it: critical,
///   with Open setup (#453).
/// - It came back and the engine cleared every loop: critical, with Library
///   (#1140).
/// - The engine is stopped with a device present: critical, with Open setup.
///   Never beside the lost interface, which already says it.
/// - Audio is starting (#1533): neutral, no action; it ends by itself.
/// - Effects came up switched off (#1515): warning, with Open effects and
///   Dismiss.
/// - The rig uses inputs or outputs the interface lacks: warning, with Open
///   Sound and Dismiss.
/// - The interface is on the USB port the touch screens share (SEG-302):
///   warning, with Dismiss.
///
/// It also ends the Clear all message (the stage raises it, with Undo) the
/// moment the clear can no longer be undone (#1642): an Undo from any
/// surface brought the rig back, or a new take retired the restore. The
/// message is in every screen's top bar, so this cannot wait for the stage.
class StandingNotices extends StatefulWidget {
  /// Creates a [StandingNotices] over [child].
  const new({required this.child, super.key});

  /// The app.
  final Widget child;

  @override
  State<StandingNotices> createState() => _StandingNoticesState();
}

class _StandingNoticesState extends State<StandingNotices> {
  /// What each raised message last said, so a sync that changes nothing
  /// raises nothing.
  final _raised = <String, Object>{};

  @override
  void initState() {
    super.initState();
    _sync();
  }

  void _sync() {
    if (!mounted) return;
    final audio = context.read<AudioSetupCubit>().state;
    final looper = context.read<LooperBloc>().state;
    final lost = switch (audio.deviceConnectivity) {
      DeviceConnectivity.lost || DeviceConnectivity.waiting => true,
      _ => false,
    };
    _syncDeviceLost(audio);
    _syncMaterialCleared(audio);
    _syncSharedPort(audio);
    _set(
      AppNoticeId.engineStopped,
      !looper.status.isConnected && !lost ? true : null,
      () => Notice(
        id: AppNoticeId.engineStopped,
        tone: NoticeTone.critical,
        title: (l10n) => l10n.engineStoppedBanner,
        action: _openSetup(AppNoticeId.engineStopped),
      ),
    );
    _set(
      AppNoticeId.audioStarting,
      looper.status.isConnected && looper.status.starting && !lost
          ? true
          : null,
      () => Notice(
        id: AppNoticeId.audioStarting,
        icon: NoticeIcon.hourglass,
        title: (l10n) => l10n.audioStartingBanner,
      ),
    );
    _syncFxHeld(looper);
    _syncMissingPorts(looper);
  }

  /// What [_backingMissing] was when the player dismissed the notice.
  _BackingMissing? _backingDismissed;

  /// The outputs the loaded backing file plays through that the open device
  /// lacks. The backing's outputs are the app's, not the repository's
  /// ([LooperState.missingOutputs]).
  _BackingMissing? _backingMissing(LooperState looper) {
    final loaded = context.read<BackingCubit>().state.backing.loaded;
    final buses = looper.outputBusCount;
    if (loaded == null || !looper.status.isConnected || buses <= 0) return null;
    final mask = context.read<BackingMixCubit>().state.mix.outputMask;
    final outputs = [
      for (final bus in soundBuses(mask, buses: buses))
        if (bus >= buses) bus,
    ];
    return outputs.isEmpty
        ? null
        : (
            outputs: outputs,
            on: (loaded.digest, looper.status.deviceName, buses),
          );
  }

  /// Where the outputs of what uses one of these are chosen.
  SoundSpot? _missingPortsSpot(List<int> inputs, List<int> outputs) {
    final looper = context.read<LooperBloc>().state;
    final monitors = context.read<MonitorCubit>().state;
    final tempo = context.read<TempoCubit>().state;
    return missingPortsSpot(
      looper,
      inputs: inputs,
      outputs: outputs,
      liveMasks: {
        for (final input in monitors.inputs.keys)
          if (monitors.forInput(input).mode != MonitorMode.off)
            input: monitors.forInput(input).outputMask,
      },
      clickMask: tempo.clickMode == ClickMode.off ? 0 : tempo.clickOutputMask,
      backingMask: _backingMissing(looper) == null
          ? 0
          : context.read<BackingMixCubit>().state.mix.outputMask,
    );
  }

  /// Opens [where]. The click and the backing choose their outputs in their
  /// own panels.
  static void _openMissingPorts(SoundSpot? where) {
    switch (where) {
      case PlayerSpot(player: SoundPlayer.click):
        openTempoPanel();
      case PlayerSpot(player: SoundPlayer.backing):
        openBackingPanel();
      case ChainSpot(:final destination):
        unawaited(openSound(item: destination));
      case null:
        unawaited(openSound());
    }
  }

  /// Whether what uses the missing ports is no longer where the notice's
  /// button leads, as when a track is taken off one.
  bool _missingPortsMoved() => switch (_raised[AppNoticeId.missingPorts]) {
    _MissingPorts(:final inputs, :final outputs, :final where) =>
      _missingPortsSpot(inputs, outputs) != where,
    _ => false,
  };

  /// Inputs and outputs the rig uses that the open device lacks (#1421): named
  /// once per device and session, logged when named, until the player
  /// dismisses them. What uses them is kept.
  void _syncMissingPorts(LooperState looper) {
    final inputs = looper.missingInputs;
    final backing = _backingMissing(looper);
    final dismissed = _backingDismissed;
    final outputs = {
      ...looper.missingOutputs,
      for (final bus in backing?.outputs ?? const <int>[])
        if (dismissed?.on != backing?.on || !dismissed!.outputs.contains(bus))
          bus,
    }.toList()..sort();
    if (inputs.isEmpty && outputs.isEmpty) {
      _set(AppNoticeId.missingPorts, null);
      return;
    }
    final names = (
      inputs: context.read<InputsCubit>().state.names,
      outputs: context.read<OutputsCubit>().state.names,
    );
    // A stereo pair is one, by its left jack, as Sound shows it.
    final shown = [
      ...{for (final input in inputs) soundInputShown(looper, input)},
    ];
    final paired = looper.inputSetup.pairs.containsKey(shown.firstOrNull);
    final where = _missingPortsSpot(inputs, outputs);
    final was = _raised[AppNoticeId.missingPorts];
    if (was is! _MissingPorts ||
        !listEquals(was.inputs, inputs) ||
        !listEquals(was.outputs, outputs)) {
      AppLog.info(
        'in use but not on this device: inputs '
        '${inputs.map((input) => input + 1).toList()}, outputs '
        '${outputs.map((bus) => '${2 * bus + 1}-${2 * bus + 2}').toList()}',
      );
    }
    _set(
      AppNoticeId.missingPorts,
      _MissingPorts(inputs, outputs, names, shown, where),
      () => Notice(
        id: AppNoticeId.missingPorts,
        tone: NoticeTone.warning,
        title: (l10n) {
          final count = shown.length + outputs.length;
          if (count > 1) return l10n.missingPorts(count);
          if (shown.firstOrNull case final input?) {
            final name = names.inputs[input] ?? '';
            return name.isNotEmpty
                ? l10n.missingPortNamed(name)
                : paired
                ? l10n.missingInputs(input + 1, input + 2)
                : l10n.missingInput(input + 1);
          }
          // A destination the device lacks is a stereo pair.
          final bus = outputs.first;
          final name = names.outputs[bus] ?? '';
          return name.isEmpty
              ? l10n.missingOutputs(2 * bus + 1, 2 * bus + 2)
              : l10n.missingPortNamed(name);
        },
        // Sound names what uses each and changes it; the click's and the
        // backing's outputs are in their panels.
        action: NoticeAction(
          id: AppNoticeId.missingPortsOpen,
          label: (l10n) => switch (where) {
            PlayerSpot(player: SoundPlayer.click) => l10n.missingPortsOpenClick,
            PlayerSpot(player: SoundPlayer.backing) =>
              l10n.missingPortsOpenBacking,
            _ => l10n.missingPortsOpen,
          },
          onPressed: () => _openMissingPorts(where),
        ),
        secondary: NoticeAction(
          id: AppNoticeId.missingPortsDismiss,
          label: (l10n) => l10n.dismiss,
          closes: true,
          onPressed: () {
            _backingDismissed = _backingMissing(
              context.read<LooperBloc>().state,
            );
            context.read<LooperBloc>().add(const LooperMissingPortsDismissed());
            _sync();
          },
        ),
      ),
    );
  }

  void _syncDeviceLost(AudioSetupState audio) {
    final name = audio.connectivityDeviceName;
    final key = switch (audio.deviceConnectivity) {
      DeviceConnectivity.lost => ('lost', name),
      DeviceConnectivity.waiting => ('waiting', name),
      _ => null,
    };
    _set(
      AppNoticeId.deviceLost,
      key,
      () => Notice(
        id: AppNoticeId.deviceLost,
        tone: NoticeTone.critical,
        title: (l10n) => audioLossLine(l10n, audio) ?? '',
        body: audio.deviceConnectivity == DeviceConnectivity.waiting
            ? (l10n) => l10n.audioRecoveryWaitingBody
            : null,
        action: _openSetup(AppNoticeId.deviceLost),
      ),
    );
  }

  /// Says it while playing and recording too, as the other standing messages
  /// do: it stops nothing, and the player moves the interface when they can.
  void _syncSharedPort(AudioSetupState audio) {
    final name = audio.sharedPortDevice;
    _set(
      AppNoticeId.sharedPort,
      name.isEmpty || audio.sharedPortDismissed ? null : name,
      () => Notice(
        id: AppNoticeId.sharedPort,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.sharedPortTitle(name),
        body: (l10n) => l10n.sharedPortBody,
        secondary: NoticeAction(
          id: AppNoticeId.sharedPortDismiss,
          label: (l10n) => l10n.dismiss,
          closes: true,
          onPressed: () => context.read<AudioSetupCubit>().dismissSharedPort(),
        ),
      ),
    );
  }

  void _syncMaterialCleared(AudioSetupState audio) {
    final reopen = audio.engineStatus.reopen;
    _set(
      AppNoticeId.deviceMaterialCleared,
      audio.deviceConnectivity == DeviceConnectivity.restoredCleared
          ? _Reopen(reopen)
          : null,
      () => Notice(
        id: AppNoticeId.deviceMaterialCleared,
        tone: NoticeTone.critical,
        title: (l10n) => l10n.deviceRestoredClearedTitle,
        body: (l10n) => reopen?.outcome == ReopenOutcome.clearedCap
            ? l10n.deviceRestoredClearedCapBanner
            : l10n.deviceRestoredClearedBanner(
                reopen?.sampleRate ?? 0,
                reopen?.previousSampleRate ?? 0,
              ),
        action: NoticeAction(
          id: '${AppNoticeId.deviceMaterialCleared}_library',
          label: (l10n) => l10n.stageLibrary,
          onPressed: () {
            context.read<AudioSetupCubit>().dismissReopenNotice();
            unawaited(openLibrary());
          },
        ),
      ),
    );
  }

  void _syncFxHeld(LooperState looper) {
    // The chain the edit panel is open on goes last: the panel says that one
    // is off, so the message names, and opens, one it does not.
    final edits = context.read<StageEditCubit>().state;
    final held = [
      for (final address in looper.fxHoldNotice)
        if (!edits.showsEffects(address)) address,
      ...looper.fxHoldNotice.where(edits.showsEffects),
    ];
    if (held.isEmpty) {
      _set(AppNoticeId.fxHeld, null);
      return;
    }
    final names = (
      tracks: context.read<TracksCubit>().state.names,
      inputs: context.read<InputsCubit>().state.names,
      outputs: context.read<OutputsCubit>().state.names,
      outputChannels: looper.status.outputChannels,
    );
    final sources = looper.liveSources;
    final takes = _heldTakeInputs(looper, held);
    List<String> chains(AppLocalizations l10n, {required bool namesTakes}) {
      final labels = <String>[];
      for (final (index, address) in held.indexed) {
        final label = fxHeldChainLabel(
          l10n,
          address,
          trackNames: names.tracks,
          inputNames: names.inputs,
          sources: sources,
          outputNames: names.outputs,
          outputChannels: names.outputChannels,
          takeInput: namesTakes ? takes[index] : null,
        );
        if (!labels.contains(label)) labels.add(label);
      }
      return labels;
    }

    _set(
      AppNoticeId.fxHeld,
      _FxHeld(held, takes, names),
      () => Notice(
        id: AppNoticeId.fxHeld,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.fxHeldTitle,
        body: (l10n) => fxHeldList(l10n, chains(l10n, namesTakes: true)),
        shortBody: (l10n) {
          final labels = chains(l10n, namesTakes: false);
          final more = labels.length - 1;
          return more == 0 ? labels.first : '${labels.first} +$more';
        },
        // The fix: the Effects page at the first chain that is off.
        action: NoticeAction(
          id: AppNoticeId.fxHeldOpen,
          label: (l10n) => l10n.fxHeldOpen,
          onPressed: () =>
              unawaited(openFx(destination: fxDestinationOf(held.first))),
        ),
        // The chains stay off; only the message goes.
        secondary: NoticeAction(
          id: AppNoticeId.fxHeldDismiss,
          label: (l10n) => l10n.dismiss,
          closes: true,
          onPressed: () => context.read<LooperBloc>().add(
            const LooperFxHoldNoticeDismissed(),
          ),
        ),
      ),
    );
  }

  NoticeAction _openSetup(String id) => NoticeAction(
    id: '${id}_setup',
    label: (l10n) => l10n.deviceLostBannerAction,
    onPressed: () => unawaited(openDeviceSettings()),
  );

  /// Raises [id] with [notice] while [key] is not null and differs from what
  /// was last raised; clears it when [key] is null.
  void _set(String id, Object? key, [Notice Function()? notice]) {
    final notices = context.read<NoticesCubit>();
    if (key == null) {
      if (_raised.remove(id) != null) notices.clear(id);
      return;
    }
    if (_raised[id] == key) return;
    _raised[id] = key;
    notices.raise(notice!());
  }

  @override
  Widget build(BuildContext context) => MultiBlocListener(
    listeners: [
      BlocListener<AudioSetupCubit, AudioSetupState>(
        listenWhen: (previous, current) =>
            previous.deviceConnectivity != current.deviceConnectivity ||
            previous.connectivityDeviceName != current.connectivityDeviceName ||
            previous.sharedPortDevice != current.sharedPortDevice ||
            previous.sharedPortDismissed != current.sharedPortDismissed ||
            previous.engineStatus.reopen != current.engineStatus.reopen,
        listener: (_, _) => _sync(),
      ),
      // Not every engine tick: only what these conditions read.
      BlocListener<LooperBloc, LooperState>(
        listenWhen: (previous, current) =>
            previous.status.isConnected != current.status.isConnected ||
            previous.status.starting != current.status.starting ||
            previous.status.outputChannels != current.status.outputChannels ||
            previous.status.deviceName != current.status.deviceName ||
            previous.outputBusCount != current.outputBusCount ||
            previous.fxHoldNotice != current.fxHoldNotice ||
            !listEquals(
              _heldTakeInputs(previous, previous.fxHoldNotice),
              _heldTakeInputs(current, current.fxHoldNotice),
            ) ||
            previous.inputSetup.pairs != current.inputSetup.pairs ||
            !listEquals(previous.missingInputs, current.missingInputs) ||
            !listEquals(previous.missingOutputs, current.missingOutputs) ||
            _missingPortsMoved(),
        listener: (_, _) => _sync(),
      ),
      BlocListener<LooperBloc, LooperState>(
        listenWhen: (previous, current) =>
            previous.clearAllUndoable && !current.clearAllUndoable,
        // The Undo on a Save that dropped the audio is the same undo.
        listener: (context, _) => context.read<NoticesCubit>()
          ..clear(AppNoticeId.undoClearAll)
          ..clear(AppNoticeId.sessionAudioDropped),
      ),
      BlocListener<StageEditCubit, StageEditState>(listener: (_, _) => _sync()),
      BlocListener<TracksCubit, TracksState>(
        listenWhen: (previous, current) => previous.names != current.names,
        listener: (_, _) => _sync(),
      ),
      BlocListener<BackingCubit, BackingCubitState>(
        listenWhen: (previous, current) =>
            previous.backing.loaded != current.backing.loaded,
        listener: (_, _) => _sync(),
      ),
      BlocListener<BackingMixCubit, BackingMixState>(
        listenWhen: (previous, current) =>
            previous.mix.outputMask != current.mix.outputMask,
        listener: (_, _) => _sync(),
      ),
      BlocListener<TempoCubit, TempoState>(
        listenWhen: (_, _) => _missingPortsMoved(),
        listener: (_, _) => _sync(),
      ),
      BlocListener<MonitorCubit, MonitorState>(
        listenWhen: (_, _) => _missingPortsMoved(),
        listener: (_, _) => _sync(),
      ),
      BlocListener<InputsCubit, InputsState>(listener: (_, _) => _sync()),
      BlocListener<OutputsCubit, OutputsState>(listener: (_, _) => _sync()),
    ],
    child: widget.child,
  );
}

class _Reopen extends Equatable {
  const new(this.reopen);

  final EngineReopened? reopen;

  @override
  List<Object?> get props => [reopen];
}

class _MissingPorts extends Equatable {
  const new(this.inputs, this.outputs, this.names, this.shown, this.where);

  final List<int> inputs;
  final List<int> outputs;
  final Object names;
  final List<int> shown;
  final SoundSpot? where;

  @override
  List<Object?> get props => [inputs, outputs, names, shown, where];
}

/// The outputs a backing file plays through that a device lacks, and which
/// file and device: on others they are named again after a dismissal.
typedef _BackingMissing = ({List<int> outputs, (String, String, int) on});

class _FxHeld extends Equatable {
  const new(this.held, this.takes, this.names);

  final List<FxAddress> held;
  final List<int?> takes;
  final Object names;

  @override
  List<Object?> get props => [held, takes, names];
}

/// The input each chain in [held] was recorded from, null for one that is not
/// a take's.
List<int?> _heldTakeInputs(LooperState looper, List<FxAddress> held) => [
  for (final address in held)
    if (address.stage == FxStage.loop)
      fxTrackInputs(looper.tracks.elementAtOrNull(address.index))
          .where((each) => each.lane == address.lane)
          .firstOrNull
          ?.input
    else
      null,
];

/// The line the must-act message says for [state]'s interface condition
/// (#1270 Part 5); `null` when it is not about a missing interface.
String? audioLossLine(AppLocalizations l10n, AudioSetupState state) =>
    switch (state.deviceConnectivity) {
      DeviceConnectivity.lost => l10n.deviceLostNamedBanner(
        state.connectivityDeviceName.isEmpty
            ? l10n.audioDeviceFallbackName
            : state.connectivityDeviceName,
      ),
      // With two boxes pinned, the named one may be the one that is there.
      DeviceConnectivity.waiting =>
        state.connectivityDeviceName.isEmpty ||
                !pinsOneInterface(state.playbackDeviceId, state.captureDeviceId)
            ? l10n.audioRecoveryWaitingBanner
            : l10n.audioRecoveryWaitingNamedBanner(
                state.connectivityDeviceName,
              ),
      DeviceConnectivity.none ||
      DeviceConnectivity.restored ||
      DeviceConnectivity.restoredPartial ||
      DeviceConnectivity.restoredCleared => null,
    };

/// What the effects-off message calls the chain at [address]: a live
/// input's chain by the input's name (an instrument's by its own, from
/// [sources]), a track's chain by the track's, a take's by the track's and the
/// input it was recorded from ([takeInput]; the track's alone without it), a
/// destination's by its name (#1515).
String fxHeldChainLabel(
  AppLocalizations l10n,
  FxAddress address, {
  required List<String> trackNames,
  required Map<int, String> inputNames,
  required Map<int, String> outputNames,
  required int outputChannels,
  List<LiveSource> sources = const [],
  int? takeInput,
}) => switch (address.stage) {
  FxStage.input => l10n.fxHeldInputChain(
    l10n.inputName(inputNames, address.index, sources: sources),
  ),
  FxStage.loop when takeInput != null => l10n.fxHeldTake(
    l10n.trackName(trackNames, address.index),
    l10n.inputName(inputNames, takeInput, sources: sources),
  ),
  FxStage.loop || FxStage.track => l10n.trackName(trackNames, address.index),
  FxStage.allTracks => l10n.fxAllTracks,
  FxStage.output => l10n.outputName(
    outputNames,
    address.index,
    channels: outputChannels,
  ),
};

/// [labels] as one list: "A", "A and B", "A, B and C".
String fxHeldList(AppLocalizations l10n, List<String> labels) =>
    labels.length < 2
    ? labels.join()
    : l10n.fxHeldListAnd(
        labels.sublist(0, labels.length - 1).join(', '),
        labels.last,
      );

/// Where to change what uses the missing [inputs] and [outputs]: the first
/// track that uses one of them, one with no recording if any, whose inputs can
/// still change; else the first live input, the click or the backing that
/// plays through one. Null when only what the device lacks uses them, such as
/// a missing input's own effects: it has no board until it is back.
SoundSpot? missingPortsSpot(
  LooperState looper, {
  required List<int> inputs,
  required List<int> outputs,
  Map<int, int> liveMasks = const {},
  int clickMask = 0,
  int backingMask = 0,
}) {
  bool plays(int mask) => outputs.any((bus) => outputMaskDrivesBus(mask, bus));
  for (final track in [
    ...looper.tracks.where((track) => !track.hasContent),
    ...looper.tracks.where((track) => track.hasContent),
  ]) {
    final route = TrackRoute.of(looper, track.channel);
    if (route.inputs.any(inputs.contains) || plays(route.mask)) {
      return ChainSpot(FxDestination.recordedTrack(track.channel));
    }
  }
  final rig = SoundRig.of(looper);
  for (final source in [...rig.inputs, ...rig.instruments]) {
    if (plays(liveMasks[source.input] ?? 0)) {
      return ChainSpot(FxDestination.liveInput(source.input));
    }
  }
  if (plays(clickMask)) return const PlayerSpot(SoundPlayer.click);
  if (plays(backingMask)) return const PlayerSpot(SoundPlayer.backing);
  return null;
}

/// The Effects page's destination for the chain at [address].
FxDestination fxDestinationOf(FxAddress address) => switch (address.stage) {
  FxStage.input => FxDestination.liveInput(address.index),
  FxStage.loop => FxDestination.recordedTrack(
    address.index,
    part: FxTrackPart.part(address.lane ?? 0),
  ),
  FxStage.track => FxDestination.recordedTrack(address.index),
  FxStage.allTracks => const FxDestination.allTracks(),
  FxStage.output => FxDestination.output(address.index),
};
