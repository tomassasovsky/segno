import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/cubit/power_inputs_cubit.dart';
import 'package:segno/appliance/power_off/power_dialog.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:session_repository/session_repository.dart';

/// What the power gate needs to know about the rig right now, read from the
/// app-wide owners above [context]. A transfer in flight is not here:
/// [PowerCubit] reads the storage leases itself, at the press.
PowerSnapshot currentPowerSnapshot(BuildContext context) => powerSnapshotOf(
  looper: context.read<LooperBloc>().state,
  recorder: context.read<PerformanceRecorderCubit>().state,
  session: context.read<SessionCubit>().state,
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
  bool updateInFlight = false,
}) {
  return PowerSnapshot(
    takeInFlight:
        looper.tracks.any(
          (track) => track.isCapturing || track.pending || track.layerInFlight,
        ) ||
        looper.transport.countingIn ||
        recorder is PerformanceRecorderArmed ||
        recorder is PerformanceRecorderFinalizing ||
        recorder is PerformanceRecorderRendering ||
        (recorder is PerformanceRecorderIdle && recorder.recovering),
    updateInFlight: updateInFlight,
    currentSessionName: session.currentSessionName,
    // An unknown backing (no player mounted) counts as content: the save
    // is kept rather than a setup dropped unseen.
    sessionHasContent:
        looper.hasContent ||
        backing == null ||
        backing.prepared.isNotEmpty ||
        backing.loaded != null,
  );
}

/// Saves the open named session through [SessionCubit], throwing when the
/// save did not land so the power flow stays on. A rig that was saved as a
/// session of its own, because the open one holds audio it no longer has
/// (SEG-138), gives the power flow that name.
Future<void> Function() saveOpenSession(BuildContext context) {
  final session = context.read<SessionCubit>();
  final power = context.read<PowerCubit>();
  return () async {
    await session.saveKeepingAudio();
    if (session.state.status == SessionStatus.failure) {
      throw Exception(session.state.errorMessage ?? 'save failed');
    }
    if (session.state.savedApart case final apart?) {
      power.sessionSavedAs(apart.changes);
    }
  };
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

/// Listens for the rear power button, shows Power options, and runs Save As.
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
  bool _saveAsOpen = false;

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
    if (mounted) cubit.updateEnded(_snapshot());
  }

  /// Pops the Save As sheet and the dialog (by route name) so two maybePops
  /// in one frame cannot both hit the sheet and leave the dialog up.
  void _dismissPowerRoutes() {
    _dialogTicket++;
    _dialogOpen = false;
    _saveAsOpen = false;
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).popUntil((route) {
      final name = route.settings.name;
      return name != powerDialogRoute && name != powerSaveAsRoute;
    });
  }

  void _onPhase(BuildContext context, PowerState state) {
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
      case PowerPhase.resetFailed:
        unawaited(_openDialog());
      case PowerPhase.saveFailed:
        // Internal's space is read on occasions only, so the panel asks for
        // a reading now: it says when Internal is nearly full (SEG-174).
        unawaited(context.read<StorageCubit>().refresh());
        unawaited(_openDialog());
      case PowerPhase.saveAs:
        unawaited(_openSaveAs());
      // The panel goes as the save starts: a fast save shows no face at all
      // (#1553), and the panel must not linger over it as if nothing had
      // been chosen.
      case PowerPhase.saving:
      case PowerPhase.idle:
      case PowerPhase.goodbye:
        _dismissPowerRoutes();
    }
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
      stagedUpdate: () => _stagedUpdate(context),
      updateInstall: () => _updateInstall(context),
      changes: [
        context.read<LooperBloc>().stream,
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

  Future<void> _openSaveAs() async {
    if (_saveAsOpen || !mounted) return;
    _saveAsOpen = true;
    final cubit = context.read<PowerCubit>();
    try {
      while (mounted && cubit.state.phase == PowerPhase.saveAs) {
        final l10n = context.l10n;
        final session = context.read<SessionCubit>();
        // A name that cannot be used is said in the sheet, under the field,
        // and the sheet stays open for another.
        final raw = await showConsoleRenameSheet(
          context,
          title: l10n.sessionNewTitle,
          subtitle: l10n.sessionNameHint,
          current: '',
          fieldLabel: l10n.sessionNewTitle,
          useRootNavigator: true,
          routeSettings: const RouteSettings(name: powerSaveAsRoute),
          onSave: (name) async {
            final slug = sessionSlug(name);
            if (slug == null) return l10n.sessionNameInvalid;
            if (session.state.sessions.any((s) => s.name == slug)) {
              return l10n.sessionNameDuplicate(slug);
            }
            return null;
          },
        );
        if (!mounted) return;
        if (cubit.state.phase != PowerPhase.saveAs) return;
        // Sheet has returned — do not maybePop an unrelated root route.
        if (raw == null) {
          _saveAsOpen = false;
          cubit.dismiss();
          return;
        }
        final slug = sessionSlug(raw);
        if (slug == null) continue;
        _saveAsOpen = false;
        cubit.commitSaveAs(
          _snapshot(),
          name: slug,
          save: () async {
            // A Retry after the Save As already landed saves that session
            // again instead of claiming the same name twice.
            if (session.state.currentSessionName == slug) {
              await session.save();
            } else {
              await session.saveAs(raw);
            }
            if (session.state.status == SessionStatus.failure) {
              throw Exception(session.state.errorMessage ?? 'save failed');
            }
          },
        );
        return;
      }
    } finally {
      _saveAsOpen = false;
    }
  }
}

T? _maybeRead<T>(BuildContext context) {
  try {
    return context.read<T>();
  } on ProviderNotFoundException {
    return null;
  }
}
