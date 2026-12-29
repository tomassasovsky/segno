import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/cubit/power_inputs_cubit.dart';
import 'package:segno/appliance/power_off/power_dialog.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/update/cubit/update_cubit.dart';

/// What the power gate needs to know about the rig right now, read from the
/// app-wide owners above [context]. A transfer in flight is not here:
/// [PowerCubit] reads the storage leases itself, at the press.
PowerSnapshot currentPowerSnapshot(BuildContext context) => powerSnapshotOf(
  looper: context.read<LooperBloc>().state,
  recorder: context.read<PerformanceRecorderCubit>().state,
  session: context.read<SessionCubit>().state,
  take: _maybeRead<PerformanceRepository>(context)?.lastTake,
  backing: _maybeRead<BackingCubit>(context)?.state.backing,
  updateInFlight:
      _maybeRead<UpdateCubit>(context)?.state.installInFlight ?? false,
);

/// Projects live feature state onto a [PowerSnapshot].
///
/// [backing] is null when no backing player is mounted; the session then
/// counts as having content.
///
/// Count-in is the looper transport's own flag, not the transport
/// running — that flag is also true while loops play, which is not in-flight.
PowerSnapshot powerSnapshotOf({
  required LooperState looper,
  required PerformanceRecorderState recorder,
  required SessionState session,
  required BackingState? backing,
  String? take,
  bool updateInFlight = false,
}) {
  // An unknown backing (no player mounted) counts as content: the save is
  // kept rather than a setup dropped unseen.
  final hasContent =
      looper.hasContent ||
      backing == null ||
      backing.prepared.isNotEmpty ||
      backing.loaded != null;
  return PowerSnapshot(
    recording: recorder is PerformanceRecorderArmed,
    recordingEnding:
        recorder is PerformanceRecorderFinalizing ||
        recorder is PerformanceRecorderRendering,
    take: take,
    takeInFlight:
        looper.tracks.any(
          (track) => track.isCapturing || track.pending || track.layerInFlight,
        ) ||
        looper.transport.countingIn ||
        (recorder is PerformanceRecorderIdle && recorder.recovering),
    updateInFlight: updateInFlight,
    currentSessionName: session.currentSessionName,
    automaticName: session.nextAutomaticName,
    sessionHasContent: hasContent,
    // A named session is written even when it is empty, so one that is not on
    // disk yet is unsaved whatever it holds.
    unsaved: session.currentSessionSaved
        ? session.unsavedChanges
        : hasContent || session.currentSessionName != null,
    savedBefore: session.currentSessionSaved,
  );
}

/// Saves the open session through [SessionCubit], an unnamed one under the
/// next automatic name, throwing when the save did not land so the power
/// flow stays on. A rig that no longer holds all the open session's audio is
/// saved as a session of its own (SEG-138). The power flow is told the name
/// it was written under.
Future<void> Function() saveOpenSession(BuildContext context) {
  final session = context.read<SessionCubit>();
  final power = context.read<PowerCubit>();
  return () async {
    await session.saveKeepingAudio();
    if (session.state.status == SessionStatus.failure) {
      throw Exception(session.state.errorMessage ?? 'save failed');
    }
    if (session.state.currentSessionName case final name?) {
      power.sessionSavedAs(name);
    }
  };
}

/// Finishes the performance being recorded now, or the last one if it has
/// ended, through [PerformanceRecorderCubit], for a commit that chose to.
PowerRecording finishOpenRecording(BuildContext context) {
  final recorder = context.read<PerformanceRecorderCubit>();
  final performance = context.read<PerformanceRepository>();
  final take = performance.lastTake!;
  return PowerRecording(
    take: take,
    finish: () async {
      await recorder.finishTake(take);
      return performance.stoppedEarlyAt(take);
    },
    deliver: (onProgress) => recorder.takeDelivered(onProgress: onProgress),
  );
}

/// Restarts through the one guarded path (save first, unless the session is
/// unnamed and empty), for an update's Install and restart, which has asked
/// already.
void requestRestart(BuildContext context) => context.read<PowerCubit>().restart(
  currentPowerSnapshot(context),
  save: saveOpenSession(context),
);

/// The version a restart installs from [update]; null when nothing is
/// staged. Power options and the Restarting face both say it.
String? stagedUpdateVersion(UpdateState update) =>
    update.phase == UpdatePhase.staged
    ? update.available?.version.toString()
    : null;

/// [stagedUpdateVersion] of the mounted update owner; null without one.
String? _stagedUpdate(BuildContext context) {
  final update = _maybeRead<UpdateCubit>(context)?.state;
  return update == null ? null : stagedUpdateVersion(update);
}

/// The online install the mounted update owner is running. Null for a USB
/// install, whose progress its own page holds, and for one that an earlier
/// run started, which reports none.
UpdateInstall? _updateInstall(BuildContext context) {
  final update = _maybeRead<UpdateCubit>(context)?.state;
  final version = update?.available?.version;
  if (update?.phase != UpdatePhase.downloading || version == null) return null;
  return (version: '$version', percent: (update!.progress * 100).round());
}

/// Listens for the rear power button and shows Power options.
///
/// Mounted under LooperPage so it can read SessionCubit and the app-wide
/// [LooperBloc]. [PowerCubit] and [PowerInputsCubit], whose presses it
/// answers, are provided app-wide. Silent when [PowerCubit] is missing
/// (widget tests that pump the page without the cubit).
class PowerHost extends StatefulWidget {
  /// Creates a [PowerHost] wrapping [child].
  const new({required this.child, super.key});

  /// The rest of the looper page.
  final Widget child;

  @override
  State<PowerHost> createState() => _PowerHostState();
}

class _PowerHostState extends State<PowerHost> {
  bool _dialogOpen = false;

  /// Counts the dialogs opened and the host's own pops of them, so a dialog
  /// the host closed does not read its closing as Cancel.
  int _dialogTicket = 0;
  PowerSnapshot _snapshot() => currentPowerSnapshot(context);

  @override
  Widget build(BuildContext context) {
    final cubit = _maybeRead<PowerCubit>(context);
    if (cubit == null) return widget.child;
    return MultiBlocListener(
      listeners: [
        BlocListener<PowerCubit, PowerState>(
          listenWhen: (previous, current) => previous.phase != current.phase,
          listener: _onPhase,
        ),
        if (_maybeRead<UpdateCubit>(context) != null)
          // The refusal that waits for an install ends with it (SEG-182).
          BlocListener<UpdateCubit, UpdateState>(
            listenWhen: (previous, current) =>
                previous.installInFlight && !current.installInFlight,
            listener: (_, _) => unawaited(_leaveUpdateRefusal()),
          ),
        if (_maybeRead<PowerInputsCubit>(context) != null) ...[
          // A short press of the rear power button opens Power options.
          BlocListener<PowerInputsCubit, PowerInputsState>(
            listenWhen: (previous, current) =>
                previous.powerKeyPresses != current.powerKeyPresses,
            listener: (context, _) => cubit.press(_snapshot()),
          ),
          // A pedal press dismisses them.
          BlocListener<PowerInputsCubit, PowerInputsState>(
            listenWhen: (previous, current) =>
                previous.pedalPresses != current.pedalPresses,
            listener: (context, _) => cubit.dismiss(),
          ),
        ],
      ],
      child: widget.child,
    );
  }

  /// Turns an open update refusal into Power options once no install runs.
  /// RAUC is asked first, and followed while it writes: it can outlive the
  /// install the app knew of, or be one the app never knew of (#1498).
  Future<void> _leaveUpdateRefusal() async {
    final cubit = context.read<PowerCubit>();
    if (cubit.state.refusal != PowerRefusal.update) return;
    await context.read<UpdateCubit>().recheckRaucInstall();
    if (!mounted) return;
    await _readSession();
    if (mounted) cubit.updateEnded(_snapshot());
  }

  /// Pops the dialog by route name, with whatever is on top of it.
  void _dismissPowerRoutes() {
    _dialogTicket++;
    _dialogOpen = false;
    if (!mounted) return;
    Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.settings.name != powerDialogRoute);
  }

  void _onPhase(BuildContext context, PowerState state) {
    _watch?.cancel();
    switch (state.phase) {
      case PowerPhase.refuse:
        unawaited(_openDialog());
        // The installer refused, not the app's record: nothing the listener
        // follows will end.
        if (state.refusal == PowerRefusal.update &&
            _maybeRead<UpdateCubit>(context)?.state.installInFlight == false) {
          unawaited(_leaveUpdateRefusal());
        }
      case PowerPhase.options:
        _watch = Timer.periodic(_watchEvery, (_) => _checkSession());
        unawaited(_openOptions());
      case PowerPhase.confirmRecording:
        // For the name an unnamed session is saved under.
        unawaited(_readSession());
        unawaited(_openDialog());
      // Asked in the open panel.
      case PowerPhase.confirmDiscard:
        break;
      case PowerPhase.recordingStopped:
      case PowerPhase.resetFailed:
        unawaited(_openDialog());
      case PowerPhase.saveFailed:
        // Internal's space is read on occasions only, so the panel asks for
        // a reading now: it says when Internal is nearly full (SEG-174).
        unawaited(context.read<StorageCubit>().refresh());
        unawaited(_openDialog());
      // The panel goes as the save starts: a fast save shows no face at all
      // (#1553), and the panel must not linger over it as if nothing had
      // been chosen.
      case PowerPhase.saving:
      case PowerPhase.idle:
      case PowerPhase.goodbye:
        _dismissPowerRoutes();
    }
  }

  Future<void> _openOptions() async {
    // Turned from the refusal, which read the session before it did.
    if (_dialogOpen) return;
    await _readSession();
    if (!mounted) return;
    final cubit = context.read<PowerCubit>();
    if (cubit.state.phase != PowerPhase.options) return;
    final closed = _openDialog();
    cubit.optionsShown();
    await closed;
  }

  /// Reads what Power options say of the session before they show: the
  /// catalog, which gives an unnamed session its next name and tells whether a
  /// named one is on disk, and then whether that one has changes to lose.
  /// Neither may show wrong first and change. A listing that fails or takes
  /// long holds nothing up: the last one then stands.
  Future<void> _readSession() async {
    final session = context.read<SessionCubit>();
    try {
      await session.refreshSessions().timeout(_readLimit);
    } on Object {
      // The last listing stands.
    }
    _checkSession();
  }

  static const Duration _readLimit = Duration(seconds: 1);

  /// Looks for changes to lose in a named session.
  void _checkSession() {
    if (!mounted) return;
    final session = context.read<SessionCubit>();
    if (session.state.currentSessionName == null) return;
    session.checkUnsavedChanges();
  }

  /// Looks again while Power options are up, so Shut down without saving
  /// comes with whatever changes under them: a take that ends, a tempo from
  /// MIDI.
  Timer? _watch;

  static const Duration _watchEvery = Duration(milliseconds: 500);

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }

  Future<void> _openDialog() async {
    if (_dialogOpen || !mounted) return;
    _dialogOpen = true;
    final ticket = ++_dialogTicket;
    final cubit = context.read<PowerCubit>();
    await showPowerDialog(
      context,
      snapshot: _snapshot,
      save: saveOpenSession(context),
      recording: () => finishOpenRecording(context),
      stagedUpdate: () => _stagedUpdate(context),
      updateInstall: () => _updateInstall(context),
      changes: [
        context.read<LooperBloc>().stream,
        context.read<SessionCubit>().stream,
        ?_maybeRead<BackingCubit>(context)?.stream,
        ?_maybeRead<UpdateCubit>(context)?.stream,
      ],
    );
    // The host popped it (the save started, idle, goodbye), or opened
    // another since: that is not Cancel. A save that failed fast is already
    // on its own dialog, and this must not dismiss it.
    if (!mounted || ticket != _dialogTicket) return;
    _dialogOpen = false;
    // Scrim / system back.
    cubit.dismiss();
  }
}

T? _maybeRead<T>(BuildContext context) {
  try {
    return context.read<T>();
  } on ProviderNotFoundException {
    return null;
  }
}
