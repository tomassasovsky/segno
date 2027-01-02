import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/cubit/save_audio_cubit.dart';
import 'package:segno/library/view/library_audio_sheets.dart';
import 'package:segno/library/view/library_audio_tab.dart';
import 'package:segno/library/view/library_sheet_route.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// The Audio header's `Save audio`, off until a track is recorded.
class LibrarySaveAudioButton extends StatelessWidget {
  /// Creates the button.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final recorded = context.select<LooperBloc, bool>(
      (bloc) => bloc.state.hasContent,
    );
    final loaded = context.select<LibraryAudioCubit, bool>(
      (cubit) => cubit.state.loaded,
    );
    return LibraryButton(
      key: const Key('library_save_audio'),
      look: LibraryButtonLook.primary,
      label: context.l10n.librarySaveAudio,
      onTap: recorded && loaded ? () => unawaited(saveAudio(context)) : null,
    );
  }
}

/// Opens Save audio, and shows the file in `Saved audio` once it is saved.
Future<void> saveAudio(BuildContext context) async {
  final audio = context.read<LibraryAudioCubit>()..stopPreview();
  final name =
      context.read<SessionCubit>().state.currentSessionName ??
      context.l10n.librarySavedAudio;
  final trackNames = context.read<TracksCubit>().state.names;
  final path = await Navigator.of(context).push(
    LibrarySheetRoute<String>(
      barrierLabel: context.l10n.cancel,
      scrim: context.libraryPalette.audioScrim,
      centre: (112 + 1080) / 2,
      builder: (_) => BlocProvider(
        create: (_) => SaveAudioCubit(
          looper: context.read<LooperRepository>(),
          performance: context.read<PerformanceRepository>(),
          guards: context.read<GuardRegistry>(),
          name: name,
          taken: [for (final item in audio.state.saved) item.name],
        ),
        child: SaveAudioSheet(trackNames: trackNames),
      ),
    ),
  );
  if (path != null && !audio.isClosed) await audio.showSaved(path);
}

/// The Save audio sheet (#1202): the tracks, the length, whether the effects
/// on All tracks are in it, the tails and the name of one WAV file. It keeps
/// one size: what the file leaves out, a refusal or the save's progress
/// stand in the same lines over the foot. Pops the file's path once saved.
class SaveAudioSheet extends StatelessWidget {
  /// Creates the sheet for tracks named [trackNames].
  const new({required this.trackNames, super.key});

  /// The track names, by channel.
  final List<String> trackNames;

  /// Closes this sheet with the saved [path], whatever stands over it. One
  /// already on its way out closes nothing.
  static void _close(BuildContext context, String? path) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.of(context).pop(path);
    } else {
      Navigator.of(context).removeRoute(route, path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SaveAudioCubit>();
    final (saving, ready, name) = context
        .select<SaveAudioCubit, (bool, bool, String)>(
          (c) => (c.state.saving, c.state.ready, c.state.name),
        );
    return BlocListener<SaveAudioCubit, SaveAudioState>(
      listenWhen: (previous, current) =>
          previous.savedPath != current.savedPath,
      listener: (context, state) => _close(context, state.savedPath),
      // Leaving stops the save at once, not once the sheet has faded out.
      child: PopScope(
        onPopInvokedWithResult: (_, _) => cubit.cancel(),
        child: LibraryAudioSheet(
          key: const Key('save_audio_sheet'),
          title: l10n.librarySaveAudio,
          foot: [
            SetupButton(
              key: const Key('save_audio_cancel'),
              label: l10n.cancel,
              // While it saves, Cancel stops the save and keeps the choices.
              onTap: saving ? cubit.cancel : () => Navigator.of(context).pop(),
            ),
            const Spacer(),
            SetupButton(
              key: const Key('save_audio_start'),
              primary: true,
              label: l10n.librarySaveAudio,
              onTap: ready
                  ? () => unawaited(
                      cubit.save(purpose: l10n.librarySaveAudioPurpose(name)),
                    )
                  : null,
            ),
          ],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SaveAudioIntro(),
              const SizedBox(height: 14),
              SaveAudioTracks(trackNames: trackNames),
              const SizedBox(height: 28),
              const SaveAudioLength(),
              const SizedBox(height: 14),
              const SaveAudioEffects(),
              const SizedBox(height: 14),
              const SaveAudioName(),
              const SizedBox(height: 28),
              SizedBox(
                key: const Key('save_audio_lines'),
                height: 116,
                child: SaveAudioLines(trackNames: trackNames),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What is saved, and `Select all`.
class SaveAudioIntro extends StatelessWidget {
  /// Creates the row.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SaveAudioCubit>();
    final (all, off) = context.select<SaveAudioCubit, (bool, bool)>(
      (c) => (c.state.allChosen, c.state.saving || c.state.available.isEmpty),
    );
    return Row(
      children: [
        Expanded(
          child: AppText(l10n.librarySaveAudioHelp, style: _line(context)),
        ),
        const SizedBox(width: 24),
        SizedBox(
          width: 220,
          child: SetupOption(
            key: const Key('save_audio_all'),
            label: l10n.librarySaveAudioAll,
            selected: all,
            onTap: off ? null : cubit.toggleAll,
          ),
        ),
      ],
    );
  }
}

TextStyle _line(BuildContext context) =>
    TextStyle(color: context.stagePalette.muted, fontSize: 22, height: 1.3);

/// The tracks, four to a row. One that is empty or recording is dimmed.
class SaveAudioTracks extends StatelessWidget {
  /// Creates the grid for tracks named [trackNames].
  const new({required this.trackNames, super.key});

  /// The track names, by channel.
  final List<String> trackNames;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SaveAudioCubit>();
    final state = context.watch<SaveAudioCubit>().state;
    return Column(
      spacing: 12,
      children: [
        for (var row = 0; row < state.trackCount; row += 4)
          Row(
            spacing: 12,
            children: [
              for (var channel = row; channel < row + 4; channel++)
                Expanded(
                  child: channel >= state.trackCount
                      ? const SizedBox.shrink()
                      : SetupOption(
                          key: Key('save_audio_track_$channel'),
                          label: l10n.trackName(trackNames, channel),
                          size: 21,
                          selected: state.render.sources.contains(channel),
                          onTap:
                              state.saving || !state.available.contains(channel)
                              ? null
                              : () => cubit.toggleTrack(channel),
                        ),
                ),
            ],
          ),
      ],
    );
  }
}

/// A setting's label, in the sheet's first column.
class SaveAudioLabel extends StatelessWidget {
  /// Creates the label [text].
  const new(this.text, {super.key});

  /// The words.
  final String text;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 150,
    child: AppText(text, maxLines: 1, style: SetupText.rowLabel(context)),
  );
}

/// `Common cycle`, or a number of bars, and how long the file plays.
class SaveAudioLength extends StatelessWidget {
  /// Creates the row.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SaveAudioCubit>();
    final state = context.watch<SaveAudioCubit>().state;
    final chosen = state.render.lengthBars;
    final plan = state.plan;
    final off = state.saving;
    final shorter = off ? null : state.shorter;
    final longer = off ? null : state.longer;
    return Row(
      children: [
        SaveAudioLabel(l10n.librarySaveAudioLength),
        SizedBox(
          width: 250,
          child: SetupOption(
            key: const Key('save_audio_common_cycle'),
            label: l10n.librarySaveAudioCommonCycle,
            selected: chosen == null,
            onTap: off ? null : cubit.useCommonCycle,
          ),
        ),
        const SizedBox(width: 12),
        SaveAudioStep(
          key: const Key('save_audio_shorter'),
          glyph: '−',
          label: l10n.librarySaveAudioShorter,
          onTap: shorter == null ? null : () => cubit.chooseLength(shorter),
        ),
        SizedBox(
          width: 170,
          child: AppText(
            _figure(l10n, plan, chosen),
            key: const Key('save_audio_figure'),
            maxLines: 1,
            textAlign: TextAlign.center,
            style: SetupText.rowLabel(context),
          ),
        ),
        SaveAudioStep(
          key: const Key('save_audio_longer'),
          glyph: '+',
          label: l10n.librarySaveAudioLonger,
          onTap: longer == null ? null : () => cubit.chooseLength(longer),
        ),
        const SizedBox(width: 24),
        Expanded(
          child: plan == null
              ? const SizedBox.shrink()
              : AppText(
                  audioClock(Duration(seconds: plan.seconds.round())),
                  key: const Key('save_audio_clock'),
                  textAlign: TextAlign.end,
                  style: SetupText.rowValue(context),
                ),
        ),
      ],
    );
  }

  static String _figure(
    AppLocalizations l10n,
    SelectedRenderPlan? plan,
    int? chosen,
  ) {
    int? whole(double? length) =>
        length != null && (length - length.round()).abs() < 0.01
        ? length.round()
        : null;
    if (whole(plan?.bars) ?? chosen case final bars? when bars > 0) {
      return l10n.stageBarsFigure(bars);
    }
    if (whole(plan?.beats) case final beats? when beats > 0) {
      return l10n.librarySaveAudioBeats(beats);
    }
    return '–';
  }
}

/// The length's − or +.
class SaveAudioStep extends StatelessWidget {
  /// Creates the button.
  const new({
    required this.glyph,
    required this.label,
    required this.onTap,
    super.key,
  });

  /// What it draws.
  final String glyph;

  /// What a screen reader calls it.
  final String label;

  /// Takes the step; null when there is none.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onTap != null,
    label: label,
    excludeSemantics: true,
    child: SetupButton(label: glyph, onTap: onTap),
  );
}

/// Whether the effects on All tracks are in the file, and the tails.
class SaveAudioEffects extends StatelessWidget {
  /// Creates the row.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SaveAudioCubit>();
    final (mixFx, tails, saving) = context
        .select<SaveAudioCubit, (bool, RenderTailRule, bool)>(
          (c) => (c.state.render.mixFx, c.state.render.tails, c.state.saving),
        );
    return Row(
      children: [
        SaveAudioLabel(l10n.librarySaveAudioTails),
        for (final (rule, label) in [
          (RenderTailRule.wrap, l10n.librarySaveAudioWrap),
          (RenderTailRule.cut, l10n.librarySaveAudioCut),
        ]) ...[
          SizedBox(
            width: 150,
            child: SetupOption(
              key: Key('save_audio_tails_${rule.name}'),
              label: label,
              selected: rule == tails,
              onTap: saving ? null : () => cubit.chooseTails(rule),
            ),
          ),
          const SizedBox(width: 12),
        ],
        const SizedBox(width: 24),
        Expanded(
          child: AppText(
            l10n.librarySaveAudioMixFx,
            maxLines: 1,
            textAlign: TextAlign.end,
            style: SetupText.rowLabel(context),
          ),
        ),
        const SizedBox(width: 20),
        SetupSwitch(
          key: const Key('save_audio_mix_fx'),
          on: mixFx,
          semanticLabel: l10n.librarySaveAudioMixFx,
          onChanged: saving ? null : (on) => cubit.includeMixFx(on: on),
        ),
      ],
    );
  }
}

/// The file's name; a tap opens the keyboard.
class SaveAudioName extends StatelessWidget {
  /// Creates the row.
  const new({super.key});

  Future<void> _rename(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<SaveAudioCubit>();
    final name = await showConsoleRenameSheet(
      context,
      title: l10n.librarySaveAudio,
      current: cubit.state.name,
      fieldLabel: l10n.librarySaveAudioName,
      onSave: (name) async =>
          cubit.state.isTaken(name) ? l10n.librarySaveAudioNameTaken : null,
    );
    if (name != null && !cubit.isClosed) cubit.rename(name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (name, saving) = context.select<SaveAudioCubit, (String, bool)>(
      (c) => (c.state.name, c.state.saving),
    );
    return Row(
      children: [
        SaveAudioLabel(l10n.librarySaveAudioName),
        Expanded(
          child: Semantics(
            button: true,
            enabled: !saving,
            label: '${l10n.librarySaveAudioName}, $name.wav',
            excludeSemantics: true,
            child: SetupFocusable(
              radius: 14,
              onActivate: saving ? null : () => unawaited(_rename(context)),
              child: Container(
                key: const Key('save_audio_name'),
                height: 64,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                decoration: BoxDecoration(
                  color: context.setupPalette.option,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: context.setupPalette.line,
                    width: 2,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: AppText(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SetupText.rowLabel(context),
                      ),
                    ),
                    const SizedBox(width: 12),
                    AppText('.wav', style: SetupText.rowValue(context)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The lines over the foot: the save's progress; or why it cannot start or
/// wrote nothing, and what the file leaves out.
class SaveAudioLines extends StatelessWidget {
  /// Creates the lines for tracks named [trackNames].
  const new({required this.trackNames, super.key});

  /// The track names, by channel.
  final List<String> trackNames;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<SaveAudioCubit>().state;
    final percent = state.percent;
    if (percent != null) {
      return Align(
        alignment: Alignment.bottomCenter,
        child: LibraryCopyProgress(
          key: const Key('save_audio_progress'),
          text: l10n.librarySaveAudioSaving,
          fraction: percent / 100,
        ),
      );
    }
    String tracks(Set<int> channels) => [
      for (final channel in channels.toList()..sort())
        l10n.trackName(trackNames, channel),
    ].join(', ');
    final sources = state.render.sources;
    final plan = state.plan;
    final transposed = state.transposed.intersection(sources);
    final notes = [
      if (sources.isEmpty) l10n.librarySaveAudioChoose,
      if (plan != null) ...[
        if (plan.onceCutTracks.isNotEmpty)
          l10n.librarySaveAudioOnceCut(tracks(plan.onceCutTracks)),
        if (plan.fadedTracks.isNotEmpty)
          l10n.librarySaveAudioFaded(tracks(plan.fadedTracks)),
        if (plan.pluginTracks.isNotEmpty)
          l10n.librarySaveAudioPlugins(tracks(plan.pluginTracks)),
        if (transposed.isNotEmpty)
          l10n.librarySaveAudioTransposed(tracks(transposed)),
        if (state.atOtherSpeed) l10n.librarySaveAudioSpeed,
      ],
    ];
    final problem = sources.isEmpty ? null : state.shownProblem;
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (problem != null)
            AppText(
              _problem(l10n, problem, hasGrid: state.hasGrid),
              key: const Key('save_audio_problem'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _line(context)
                  .copyWith(color: context.libraryPalette.failure),
            ),
          if (notes.isNotEmpty)
            Flexible(
              child: AppText(
                notes.join('\n'),
                key: const Key('save_audio_notes'),
                overflow: TextOverflow.ellipsis,
                maxLines: problem == null ? 4 : 3,
                style: _line(context),
              ),
            ),
        ],
      ),
    );
  }

  static String _problem(
    AppLocalizations l10n,
    SaveAudioProblem problem, {
    required bool hasGrid,
  }) => switch (problem) {
    SaveAudioProblem.noCommonCycle =>
      hasGrid
          ? l10n.librarySaveAudioNoCycle
          : l10n.librarySaveAudioNoCycleNoTempo,
    SaveAudioProblem.tooLong => l10n.librarySaveAudioTooLong,
    SaveAudioProblem.tracksChanged => l10n.librarySaveAudioChanged,
    SaveAudioProblem.busy => l10n.librarySaveAudioBusy,
    SaveAudioProblem.noDevice => l10n.librarySaveAudioNoDevice,
    SaveAudioProblem.noSpace => l10n.librarySaveAudioNoSpace,
    SaveAudioProblem.nameTaken => l10n.librarySaveAudioNameTaken,
    SaveAudioProblem.failed => l10n.librarySaveAudioFailed,
  };
}
