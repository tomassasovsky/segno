import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/common/press_dim.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_glyphs.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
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

/// Power, the take, update and transfer refusals and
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
                action: state.action!,
                snapshot: snapshot,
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
                child: _Lines(
                  lines: [
                    if (restart)
                      l10n.powerRecordingBodyRestart
                    else
                      l10n.powerRecordingBody,
                  ],
                ),
              );
            // The other phases reach the body only when the sheet is first
            // built after the phase has moved on.
            case PowerPhase.idle:
            case PowerPhase.options:
            case PowerPhase.saving:
            case PowerPhase.goodbye:
              return _PowerOptions(
                snapshot: snapshot,
                save: save,
                saveFirst: state.saveFirst,
                stagedUpdate: stagedUpdate?.call(),
              );
          }
        },
      ),
    );
  }
}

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

/// The frame Power options and their question share, so one turns into the
/// other in place.
class _PowerFrame extends StatelessWidget {
  const new({required this.title, required this.child, this.trailing});

  final String title;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) => SystemSheetFrame(
    key: const Key('power_dialog'),
    label: title,
    width: 900,
    height: 524,
    padding: 48,
    radius: 28,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 32,
      children: [
        SizedBox(
          height: 64,
          child: Row(
            children: [
              Expanded(
                child: AppText(
                  title,
                  style: SystemSheetFrame.titleStyle(context),
                ),
              ),
              ?trailing,
            ],
          ),
        ),
        Expanded(child: child),
      ],
    ),
  );
}

/// Power: Shut down and Restart as two equal tiles, whether they save the
/// session first, and a cross that closes it.
class _PowerOptions extends StatelessWidget {
  const new({
    required this.snapshot,
    required this.save,
    required this.saveFirst,
    required this.stagedUpdate,
  });

  final PowerSnapshot Function() snapshot;
  final Future<void> Function() save;
  final bool saveFirst;
  final String? stagedUpdate;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<PowerCubit>();
    return _PowerFrame(
      title: l10n.powerOptionsTitle,
      trailing: _CloseCross(onPressed: cubit.dismiss),
      child: Column(
        spacing: 32,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 20,
              children: [
                Expanded(
                  child: _PowerTile(
                    key: const Key('power_shut_down'),
                    glyph: SystemGlyph.power,
                    label: l10n.powerShutDown,
                    filled: true,
                    onPressed: () => cubit.shutDown(snapshot(), save: save),
                  ),
                ),
                Expanded(
                  child: _PowerTile(
                    key: const Key('power_restart'),
                    glyph: SystemGlyph.restart,
                    label: l10n.powerRestart,
                    note: switch (stagedUpdate) {
                      final version? => l10n.powerStagedUpdate(version),
                      null => null,
                    },
                    onPressed: () => cubit.restart(snapshot(), save: save),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 56,
            child: _SaveRow(reading: snapshot(), saveFirst: saveFirst),
          ),
        ],
      ),
    );
  }
}

/// The cross that closes Power options, in the title's row.
class _CloseCross extends StatelessWidget {
  const new({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FocusableTapTarget(
    key: const Key('power_close'),
    onTap: onPressed,
    semanticLabel: context.l10n.close,
    borderRadius: 14,
    child: PressDim(
      child: Container(
        width: 64,
        height: 64,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: context.systemPalette.line, width: 2),
        ),
        child: SetupGlyphIcon(
          SetupGlyph.close,
          size: 30,
          stroke: 2,
          color: context.stagePalette.ink,
        ),
      ),
    ),
  );
}

/// One of Power options' two tiles: its glyph over its label, centred, and
/// a small [note] under them that moves neither. The [filled] one has the
/// first focus.
class _PowerTile extends StatelessWidget {
  const new({
    required this.glyph,
    required this.label,
    required this.onPressed,
    this.note,
    this.filled = false,
    super.key,
  });

  final SystemGlyph glyph;
  final String label;
  final String? note;
  final bool filled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ink = filled
        ? context.systemPalette.ground
        : context.stagePalette.ink;
    final note = this.note;
    return FocusableTapTarget(
      onTap: onPressed,
      semanticLabel: note == null ? label : '$label. $note',
      borderRadius: 20,
      autofocus: filled,
      child: PressDim(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: filled ? context.stagePalette.ink : null,
            borderRadius: BorderRadius.circular(20),
            border: filled
                ? null
                : Border.all(color: context.systemPalette.line, width: 2),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 24,
                children: [
                  SystemGlyphIcon(glyph, size: 72, color: ink),
                  AppText(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      color: ink,
                      fontSize: 30,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              if (note != null)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: AppText(
                    note,
                    key: const Key('power_note'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: 22,
                      height: 1.2,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Stands for the session's name in the save row, so the name can be set in
/// bold wherever the translation puts it.
const String _nameMark = '\u0000';

/// Whether Shut down and Restart save the session first, with its switch;
/// or, with nothing unsaved, that there is nothing to save. One line: a long
/// name is cut.
class _SaveRow extends StatelessWidget {
  const new({required this.reading, required this.saveFirst});

  final PowerSnapshot reading;
  final bool saveFirst;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (!reading.unsaved) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: AppText(
          l10n.powerNothingToSave,
          style: TextStyle(color: context.stagePalette.muted, fontSize: 28),
        ),
      );
    }
    final name = reading.currentSessionName;
    final session = name ?? reading.automaticName;
    String line(String session) => name == null
        ? l10n.powerSaveFirstUnnamed(session)
        : l10n.powerSaveFirst(session);
    final style = TextStyle(color: context.stagePalette.ink, fontSize: 28);
    final parts = line(_nameMark).split(_nameMark);
    return Row(
      children: [
        Expanded(
          // Read as one sentence, by the switch.
          child: ExcludeSemantics(
            child: AppText.rich(
              key: const Key('power_save_line'),
              TextSpan(
                children: [
                  TextSpan(text: parts.first),
                  TextSpan(
                    text: session,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  TextSpan(text: parts.last),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        ),
        const SizedBox(width: 28),
        SetupSwitch(
          key: const Key('power_save_first'),
          on: saveFirst,
          semanticLabel: line(session),
          onChanged: (on) =>
              context.read<PowerCubit>().setSaveFirst(saveFirst: on),
        ),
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

/// "Shut down without saving?", or the same of a restart: what is lost, Go
/// back, and the red answer, in Power options' frame.
class _ConfirmDiscardSheet extends StatelessWidget {
  const new({required this.action, required this.snapshot});

  final PowerAction action;
  final PowerSnapshot Function() snapshot;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<PowerCubit>();
    final reading = snapshot();
    final name = reading.savedBefore ? reading.currentSessionName : null;
    final (title, answer) = switch (action) {
      PowerAction.shutDown => (
        l10n.powerDiscardTitle,
        l10n.powerShutDownWithoutSaving,
      ),
      PowerAction.restart => (
        l10n.powerDiscardRestartTitle,
        l10n.powerRestartWithoutSaving,
      ),
    };
    return _PowerFrame(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Lines(
            lines: [
              if (name == null)
                l10n.powerDiscardUnnamed
              else
                l10n.powerDiscardNamed(name),
              l10n.powerDiscardFinal,
            ],
          ),
          const Spacer(),
          Row(
            children: [
              SystemButton(
                key: const Key('power_discard_back'),
                label: l10n.powerDiscardBack,
                autofocus: true,
                onPressed: cubit.keepSession,
              ),
              const Spacer(),
              SystemButton(
                key: const Key('power_discard_confirm'),
                label: answer,
                destructive: true,
                onPressed: () => cubit.leaveWithoutSaving(snapshot()),
              ),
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

/// A sheet's lines, set as a [QuestionSheet] sets its own: the first in ink,
/// the rest smaller and muted.
class _Lines extends StatelessWidget {
  const new({required this.lines});

  final List<String> lines;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 28,
    children: [
      for (var i = 0; i < lines.length; i++)
        AppText(
          lines[i],
          style: TextStyle(
            color: i == 0
                ? context.stagePalette.ink
                : context.stagePalette.muted,
            fontSize: i == 0 ? 28 : 24,
            height: 1.4,
          ),
        ),
    ],
  );
}
