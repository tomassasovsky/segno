import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/common/system_glyphs.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/theme/theme.dart';

/// Navigator name for the Power options / refuse / staying-on dialog. The
/// host pops by name so a sheet sitting on top can be dismissed in the same
/// turn.
const String powerDialogRoute = 'power_dialog';

/// An update install in progress, as the refusal shows it.
typedef UpdateInstall = ({String version, int percent});

/// Opens the power sheet on the root navigator. A tap outside it returns
/// null (Cancel). Committed phases must not call this.
Future<bool?> showPowerDialog(
  BuildContext context, {
  required PowerSnapshot Function() snapshot,
  required Future<void> Function() save,
  required PowerRecording recording,
  String? Function()? stagedUpdate,
  UpdateInstall? Function()? updateInstall,
  List<Stream<Object?>> changes = const [],
}) {
  return showSystemSheet<bool>(
    context,
    overStage: true,
    routeSettings: const RouteSettings(name: powerDialogRoute),
    builder: (dialogContext) => MultiBlocProvider(
      providers: [
        BlocProvider<PowerCubit>.value(value: context.read<PowerCubit>()),
        BlocProvider<StorageCubit>.value(value: context.read<StorageCubit>()),
      ],
      child: PowerDialog(
        snapshot: snapshot,
        save: save,
        recording: recording,
        stagedUpdate: stagedUpdate,
        updateInstall: updateInstall,
        changes: changes,
      ),
    ),
  );
}

/// Power (the SysPower board), the take, update and transfer refusals and
/// "Segno is staying on" (SysSaveFailed) after a failed save or a failed
/// reset: the system sheet over the dimmed
/// stage, with the band above it.
class PowerDialog extends StatelessWidget {
  /// Creates a [PowerDialog].
  const new({
    required this.snapshot,
    required this.save,
    required this.recording,
    this.stagedUpdate,
    this.updateInstall,
    this.changes = const [],
    super.key,
  });

  /// Fresh gate input at every commit.
  final PowerSnapshot Function() snapshot;

  /// Writes the open session.
  final Future<void> Function() save;

  /// Finishes the performance being recorded.
  final PowerRecording recording;

  /// The staged update's version, which installs during a restart; null
  /// when nothing is staged.
  final String? Function()? stagedUpdate;

  /// The install the update refusal shows; null when its version and
  /// progress are not known.
  final UpdateInstall? Function()? updateInstall;

  /// Changes to what [snapshot], [stagedUpdate] and [updateInstall] read (the
  /// looper, the session, the backing, the update). Each event rebuilds the
  /// dialog so its lines follow the rig while it is open: the empty-session
  /// line must not outlive a take that just finished.
  final List<Stream<Object?>> changes;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _RebuildOn(
      changes: changes,
      builder: (context) => BlocBuilder<PowerCubit, PowerState>(
        // On a phase the sheet does not show, it keeps the contents it had
        // for the whole close on idle, the save and the goodbye, instead of
        // turning into Power (SEG-100).
        buildWhen: (_, current) => current.shownInPanel,
        builder: (context, state) {
          final cubit = context.read<PowerCubit>();
          switch (state.phase) {
            case PowerPhase.refuse:
              final (title, line) = switch (state.refusal) {
                PowerRefusal.update => (
                  l10n.powerUpdateTitle,
                  l10n.powerUpdateBody,
                ),
                PowerRefusal.transfer => (
                  l10n.powerTransferTitle,
                  l10n.powerTransferBody,
                ),
                PowerRefusal.take ||
                null => (l10n.powerRefuseTitle, l10n.powerRefuseBody),
              };
              final install = state.refusal == PowerRefusal.update
                  ? updateInstall?.call()
                  : null;
              return SystemSheet(
                key: const Key('power_dialog'),
                title: title,
                actions: [
                  const Spacer(),
                  SystemButton(
                    key: const Key('power_keep_playing'),
                    label: l10n.powerKeepPlaying,
                    primary: true,
                    onPressed: cubit.dismiss,
                  ),
                ],
                child: _Lines(
                  lines: [
                    line,
                    if (install case (:final version, :final percent))
                      l10n.powerUpdateProgress(version, percent),
                  ],
                ),
              );
            case PowerPhase.saveFailed:
              return _StayingOnSheet(
                snapshot: snapshot,
                save: save,
                canRetry: state.failure.canRetry,
                child: _SaveFailedLines(
                  session: state.session,
                  failure: state.failure,
                ),
              );
            case PowerPhase.resetFailed:
              return _StayingOnSheet(
                snapshot: snapshot,
                save: save,
                child: _Lines(
                  lines: [
                    if (state.action == PowerAction.restart)
                      l10n.powerRestartFailedBody
                    else
                      l10n.powerShutDownFailedBody,
                  ],
                ),
              );
            case PowerPhase.confirmDiscard:
              return _ConfirmDiscardSheet(
                snapshot: snapshot,
                options: _PowerOptionsBody.of(
                  l10n,
                  snapshot(),
                  stagedUpdate: stagedUpdate?.call(),
                ),
              );
            case PowerPhase.confirmRecording:
              final restart = state.action == PowerAction.restart;
              return SystemSheet(
                key: const Key('power_dialog'),
                title: l10n.powerRecordingTitle,
                actions: [
                  SystemButton(
                    key: const Key('power_keep_recording'),
                    label: l10n.powerRecordingKeep,
                    autofocus: true,
                    onPressed: cubit.dismiss,
                  ),
                  const Spacer(),
                  SystemButton(
                    key: const Key('power_save_recording'),
                    label: restart
                        ? l10n.powerRecordingSaveRestart
                        : l10n.powerRecordingSaveShutDown,
                    primary: true,
                    onPressed: () => cubit.saveRecording(
                      snapshot(),
                      save: save,
                      recording: recording,
                    ),
                  ),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: _Lines(
                    lines: [
                      if (restart)
                        l10n.powerRecordingBodyRestart
                      else
                        l10n.powerRecordingBody,
                    ],
                  ),
                ),
              );
            // The other phases reach the body only when the sheet is first
            // built after the phase has moved on.
            case PowerPhase.idle:
            case PowerPhase.options:
            case PowerPhase.saving:
            case PowerPhase.goodbye:
              final reading = snapshot();
              return SystemSheet(
                key: const Key('power_dialog'),
                title: l10n.powerOptionsTitle,
                actions: [
                  SystemButton(
                    key: const Key('power_cancel'),
                    label: l10n.powerCancel,
                    onPressed: cubit.dismiss,
                  ),
                  const Spacer(),
                  SystemButton(
                    key: const Key('power_restart'),
                    label: l10n.powerRestart,
                    onPressed: () => cubit.restart(snapshot(), save: save),
                  ),
                  SystemButton(
                    key: const Key('power_shut_down'),
                    label: l10n.powerShutDown,
                    primary: true,
                    onPressed: () => cubit.shutDown(snapshot(), save: save),
                  ),
                ],
                foot: reading.unsaved
                    ? SystemButton(
                        key: const Key('power_discard'),
                        label: l10n.powerShutDownWithoutSaving,
                        quiet: true,
                        onPressed: cubit.askToDiscard,
                      )
                    : null,
                child: _PowerOptionsBody.of(
                  l10n,
                  reading,
                  stagedUpdate: stagedUpdate?.call(),
                ),
              );
          }
        },
      ),
    );
  }
}

/// Stands for the session's name in the Power line, so the name can be set
/// in bold wherever the translation puts it.
const String _nameMark = '\u0000';

/// Calls [builder] again on every event of [changes], while the panel shows
/// the power flow's phase: as it closes over the save, its line must not
/// change to what the save just wrote.
class _RebuildOn extends StatefulWidget {
  const new({required this.changes, required this.builder});

  final List<Stream<Object?>> changes;
  final WidgetBuilder builder;

  @override
  State<_RebuildOn> createState() => _RebuildOnState();
}

class _RebuildOnState extends State<_RebuildOn> {
  final _subscriptions = <StreamSubscription<Object?>>[];

  @override
  void initState() {
    super.initState();
    for (final stream in widget.changes) {
      _subscriptions.add(
        stream.listen((_) {
          if (!mounted) return;
          if (context.read<PowerCubit>().state.shownInPanel) setState(() {});
        }),
      );
    }
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// The power ring and the line under it; the session's name, where
/// [line] has [_nameMark], in bold ink. With Shut down without saving on the
/// panel, the ring gives its room to space around the line.
class _PowerOptionsBody extends StatelessWidget {
  /// The body for [reading]. An unnamed session with nothing in it is not
  /// saved, so the save promise would be untrue.
  new of(AppLocalizations l10n, PowerSnapshot reading, {String? stagedUpdate})
    : session = reading.currentSessionName ?? reading.automaticName,
      line = reading.currentSessionName != null
          ? l10n.powerOptionsBodyNamed(_nameMark)
          : reading.sessionHasContent
          ? l10n.powerOptionsBodyUnnamed(_nameMark)
          : l10n.powerOptionsBodyEmpty,
      note = stagedUpdate == null ? null : l10n.powerStagedUpdate(stagedUpdate),
      ring = !reading.unsaved;

  final String line;
  final String session;
  final String? note;
  final bool ring;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(color: context.stagePalette.muted, fontSize: 28);
    final parts = line.split(_nameMark);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (ring) ...[
          Container(
            width: 132,
            height: 132,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: context.systemPalette.line, width: 3),
            ),
            child: SystemGlyphIcon(
              SystemGlyph.power,
              size: 64,
              color: context.stagePalette.ink,
            ),
          ),
          const SizedBox(height: 36),
        ] else
          const SizedBox(height: 20),
        AppText.rich(
          key: const Key('power_line'),
          TextSpan(
            children: [
              for (var i = 0; i < parts.length; i++) ...[
                if (i > 0)
                  TextSpan(
                    text: session,
                    style: TextStyle(
                      color: context.stagePalette.ink,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                TextSpan(text: parts[i]),
              ],
            ],
          ),
          textAlign: TextAlign.center,
          style: style,
        ),
        if (note case final note?) ...[
          const SizedBox(height: 18),
          AppText(
            note,
            key: const Key('power_note'),
            textAlign: TextAlign.center,
            style: TextStyle(color: context.stagePalette.muted, fontSize: 26),
          ),
        ],
        if (!ring) const SizedBox(height: 32),
      ],
    );
  }
}

/// "Segno is staying on", over what failed: Retry, and Stay on filled (the
/// SysSaveFailed board).
class _StayingOnSheet extends StatelessWidget {
  const new({
    required this.snapshot,
    required this.save,
    required this.child,
    this.canRetry = true,
  });

  final PowerSnapshot Function() snapshot;
  final Future<void> Function() save;
  final Widget child;
  final bool canRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<PowerCubit>();
    return SystemSheet(
      key: const Key('power_dialog'),
      title: l10n.powerSaveFailedTitle,
      actions: [
        const Spacer(),
        if (canRetry)
          SystemButton(
            key: const Key('power_retry'),
            label: l10n.powerRetry,
            onPressed: () => cubit.retry(snapshot(), save: save),
          ),
        SystemButton(
          key: const Key('power_stay_on'),
          label: l10n.powerStayOn,
          primary: true,
          onPressed: cubit.dismiss,
        ),
      ],
      child: child,
    );
  }
}

/// "Shut down without saving?": what is lost, Go back, and the red answer. As
/// tall as Power options with that button, which it takes the place of.
class _ConfirmDiscardSheet extends StatelessWidget {
  const new({required this.snapshot, required this.options});

  final PowerSnapshot Function() snapshot;

  /// The body of the Power options this replaces, for its height.
  final Widget options;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<PowerCubit>();
    final reading = snapshot();
    final name = reading.savedBefore ? reading.currentSessionName : null;
    return SystemSheet(
      key: const Key('power_dialog'),
      title: l10n.powerDiscardTitle,
      actions: [
        SystemButton(
          key: const Key('power_discard_back'),
          label: l10n.powerDiscardBack,
          autofocus: true,
          onPressed: cubit.keepSession,
        ),
        const Spacer(),
        SystemButton(
          key: const Key('power_discard_confirm'),
          label: l10n.powerShutDownWithoutSaving,
          destructive: true,
          onPressed: () => cubit.shutDownWithoutSaving(snapshot()),
        ),
      ],
      child: Stack(
        alignment: Alignment.center,
        children: [
          Visibility(
            visible: false,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: SystemSheet.footHeight),
              child: options,
            ),
          ),
          _Lines(
            lines: [
              if (name == null)
                l10n.powerDiscardUnnamed
              else
                l10n.powerDiscardNamed(name),
              l10n.powerDiscardFinal,
            ],
          ),
        ],
      ),
    );
  }
}

/// What a failed save left: nothing switched off, the loops still there, and
/// that Internal is nearly full while Storage reads it so (SEG-174). With no
/// [session] to write, it was the rest of the save that did not finish. A
/// performance that could not be finished says so instead ([failure]).
class _SaveFailedLines extends StatelessWidget {
  const new({required this.session, required this.failure});

  final String? session;
  final PowerFailure failure;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final lowSpace = context.select<StorageCubit, bool>(
      (c) => c.state.lowInternalSpace,
    );
    final body = switch (failure) {
      PowerFailure.recording => l10n.powerRecordingFailedBody,
      PowerFailure.recordingSlow => l10n.powerRecordingSlowBody,
      PowerFailure.recordingDrive => l10n.powerRecordingDriveLostBody,
      PowerFailure.recordingIncomplete => l10n.powerRecordingIncompleteBody,
      PowerFailure.session when session == null => l10n.powerSettingsFailedBody,
      PowerFailure.session => l10n.powerSaveFailedBody,
    };
    return _Lines(
      lines: [
        if (lowSpace) '$body ${l10n.storageLowInternal}' else body,
        l10n.powerSaveFailedNote,
      ],
    );
  }
}

/// A sheet's centred lines: the first 30 px in ink, the rest 26 px muted,
/// 18 apart (the SysSaveFailed board).
class _Lines extends StatelessWidget {
  const new({required this.lines});

  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 18,
      children: [
        for (var i = 0; i < lines.length; i++)
          AppText(
            lines[i],
            textAlign: TextAlign.center,
            style: TextStyle(
              color: i == 0
                  ? context.stagePalette.ink
                  : context.stagePalette.muted,
              fontSize: i == 0 ? 30 : 26,
            ),
          ),
      ],
    );
  }
}
