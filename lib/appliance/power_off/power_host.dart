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
import 'package:segno/looper/bloc/looper_bloc.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

/// What the power gate needs to know about the rig right now, read from the
/// app-wide owners above [context].
PowerSnapshot currentPowerSnapshot(BuildContext context) => powerSnapshotOf(
  looper: context.read<LooperBloc>().state,
  recorder: context.read<PerformanceRecorderCubit>().state,
  session: context.read<SessionCubit>().state,
  backing: _maybeRead<BackingCubit>(context)?.state.backing,
  // Asked at the press: a lease can be taken between two of the Storage
  // page's reads. [PowerInputsCubit] holds the repository and reads it then.
  transferInFlight:
      _maybeRead<PowerInputsCubit>(context)?.transferInFlight ?? false,
  updateInFlight:
      _maybeRead<UpdateCubit>(context)?.state.installInFlight ?? false,
);

/// Projects live feature state onto a [PowerSnapshot].
///
/// [backing] is null when no backing player is mounted; the session then
/// counts as having content.
///
/// Count-in is the looper transport's own flag, not TransportClockState
/// running — that flag is also true while loops play, which is not in-flight.
PowerSnapshot powerSnapshotOf({
  required LooperState looper,
  required PerformanceRecorderState recorder,
  required SessionState session,
  required BackingState? backing,
  bool transferInFlight = false,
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
    transferInFlight: transferInFlight,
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
/// save did not land so the power flow stays on.
Future<void> Function() saveOpenSession(BuildContext context) {
  final session = context.read<SessionCubit>();
  return () async {
    await session.save();
    if (session.state.status == SessionStatus.failure) {
      throw Exception(session.state.errorMessage ?? 'save failed');
    }
  };
}

/// Opens Power options exactly as a short press of the rear power button
/// does; [PowerHost] presents it.
void requestPower(BuildContext context) =>
    context.read<PowerCubit>().press(currentPowerSnapshot(context));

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
  StreamSubscription<void>? _keySub;
  StreamSubscription<void>? _pedalSub;
  bool _dialogOpen = false;
  bool _saveAsOpen = false;

  /// Counts the dialogs opened and the host's own pops of them, so a dialog
  /// the host closed does not read its closing as Cancel.
  int _dialogTicket = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _bind();
    });
  }

  void _bind() {
    final cubit = _maybeRead<PowerCubit>(context);
    if (cubit == null) return;
    final inputs = _maybeRead<PowerInputsCubit>(context);
    if (inputs == null) return;
    _keySub = inputs.powerKeyPresses.listen((_) {
      if (!mounted) return;
      cubit.press(_snapshot());
    });
    _pedalSub = inputs.pedalPresses.listen((_) {
      if (!mounted) return;
      cubit.dismiss();
    });
  }

  PowerSnapshot _snapshot() => currentPowerSnapshot(context);

  @override
  void dispose() {
    unawaited(_keySub?.cancel());
    unawaited(_pedalSub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cubit = _maybeRead<PowerCubit>(context);
    if (cubit == null) return widget.child;
    return BlocListener<PowerCubit, PowerState>(
      listenWhen: (previous, current) => previous.phase != current.phase,
      listener: _onPhase,
      child: widget.child,
    );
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
      case PowerPhase.options:
      case PowerPhase.saveFailed:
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
      stagedUpdate: _stagedUpdate(context),
      changes: [
        context.read<LooperBloc>().stream,
        ?_maybeRead<BackingCubit>(context)?.stream,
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

/// Provides a [PowerInputsCubit] for [child] that only reads the transfer
/// flag, for a settings page's Power press.
class PowerInputsProvider extends StatelessWidget {
  /// Creates a [PowerInputsProvider] around [child].
  const new({required this.child, super.key});

  /// The subtree that reads the power gate's repository answers.
  final Widget child;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) =>
        PowerInputsCubit(storage: _maybeRead<StorageRepository>(context)),
    child: child,
  );
}

T? _maybeRead<T>(BuildContext context) {
  try {
    return context.read<T>();
  } on ProviderNotFoundException {
    return null;
  }
}
