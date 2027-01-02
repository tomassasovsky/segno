import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/hold_to_repeat.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/library/cubit/use_in_loop_cubit.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:segno/library/model/library_listen_refusal.dart';
import 'package:segno/library/view/library_audio_sheets.dart';
import 'package:segno/library/view/library_audio_tab.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/library/view/library_sheet_route.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// What the `Use in loop` sheet answers: the track, and how the file is timed.
typedef UseInLoopChoice = ({int track, TrackImportTiming timing});

/// Opens `Use in loop` for [item], the selected file, and loads it as chosen.
Future<void> useInLoop(BuildContext context, LibraryAudioItem item) async {
  final audio = context.read<LibraryAudioCubit>();
  final loop = context.read<LibraryLoopCubit>();
  final trackNames = context.read<TracksCubit>().state.names;
  audio.dismissListenRefusal();
  final choice = await Navigator.of(context).push(
    LibrarySheetRoute<UseInLoopChoice>(
      barrierLabel: context.l10n.cancel,
      scrim: context.libraryPalette.audioScrim,
      centre: (112 + 1080) / 2,
      builder: (_) => MultiBlocProvider(
        providers: [
          BlocProvider.value(value: audio),
          BlocProvider(
            create: (_) => UseInLoopCubit(
              looper: context.read<LooperRepository>(),
              file: TrackImportLength(
                sampleRate: item.sampleRate,
                frames: item.frames,
              ),
            ),
          ),
        ],
        child: UseInLoopSheet(item: item, trackNames: trackNames),
      ),
    ),
  );
  if (choice == null) return;
  if (!audio.isClosed) audio.stopPreview();
  await loop.load(item, track: choice.track, timing: choice.timing);
}

/// The `Use in loop` sheet (`LibImport`, SEG-225): the empty track a file goes
/// to, how it is timed against the loop, and the bars in it. It keeps one
/// size: what cannot be chosen stays in its place, with the reason in it.
/// Pops a [UseInLoopChoice] on `Load`, null on `Cancel`.
class UseInLoopSheet extends StatelessWidget {
  /// Creates the sheet for [item], over tracks named [trackNames].
  const new({required this.item, required this.trackNames, super.key});

  /// The file.
  final LibraryAudioItem item;

  /// The track names, by channel.
  final List<String> trackNames;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<UseInLoopCubit>().state;
    return BlocListener<UseInLoopCubit, UseInLoopState>(
      // A choice is the next thing after a Listen that did not start: its line
      // gives way to what Load waits for.
      listenWhen: (before, now) =>
          before.track != now.track ||
          before.timing != now.timing ||
          before.bars != now.bars ||
          before.confirmed != now.confirmed,
      listener: (context, _) =>
          context.read<LibraryAudioCubit>().dismissListenRefusal(),
      child: LibraryAudioSheet(
        key: const Key('use_in_loop_sheet'),
        width: 1560,
        title: l10n.useInLoop,
        subtitle:
            (item is LibraryDriveAudio
            ? l10n.useInLoopDriveFile
            : l10n.useInLoopFile)(
              item.name,
              audioClock(item.duration),
              item.format,
            ),
        foot: [
          SetupButton(
            key: const Key('use_in_loop_cancel'),
            label: l10n.cancel,
            onTap: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 28),
          const Expanded(child: UseInLoopLine()),
          const SizedBox(width: 28),
          SetupMorphButton(
            key: const Key('use_in_loop_load'),
            primary: true,
            anchor: SetupMorphAnchor.end,
            label: switch (state.track) {
              final track? => l10n.useInLoopLoad(
                l10n.trackName(trackNames, track),
              ),
              null => l10n.useInLoopLoadAny,
            },
            onTap: state.ready
                ? () => Navigator.of(context).pop<UseInLoopChoice>((
                    track: state.track!,
                    timing: state.importTiming,
                  ))
                : null,
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 28,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 40,
              children: [
                SizedBox(
                  width: 600,
                  child: UseInLoopSection(
                    title: l10n.useInLoopTracks,
                    line: state.rigFull
                        ? l10n.useInLoopTracksFull
                        : state.rigEmpty
                        ? l10n.useInLoopTracksEmpty
                        : l10n.useInLoopTracksKept,
                    child: UseInLoopTracks(trackNames: trackNames),
                  ),
                ),
                Expanded(
                  child: UseInLoopSection(
                    title: l10n.useInLoopTiming,
                    line: _rigLine(l10n, state),
                    child: const UseInLoopTimings(),
                  ),
                ),
              ],
            ),
            const UseInLoopBars(),
          ],
        ),
      ),
    );
  }

  /// What the file is timed against.
  static String _rigLine(AppLocalizations l10n, UseInLoopState state) {
    final bpm = tempoFigure(state.bpm);
    final signature = '${state.beatsPerBar}/${state.beatUnit}';
    if (state.clockOwned) return l10n.useInLoopRigClock;
    if (state.bpm <= 0) {
      return state.rigEmpty
          ? l10n.useInLoopRigNone
          : l10n.useInLoopRigTracksNone;
    }
    if (state.rigEmpty) return l10n.useInLoopRigTempo(bpm, signature);
    return state.loopBars > 0
        ? l10n.useInLoopRigLoop(state.loopBars, bpm, signature)
        : l10n.useInLoopRigTracks(bpm, signature);
  }
}

/// One half of the sheet: its [title] in 26 over a [line] in 20, then [child].
class UseInLoopSection extends StatelessWidget {
  /// Creates the section.
  const new({
    required this.title,
    required this.line,
    required this.child,
    super.key,
  });

  /// The heading.
  final String title;

  /// What the rig is now.
  final String line;

  /// The choices.
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      AppText(
        title,
        style: TextStyle(
          color: context.stagePalette.ink,
          fontSize: 26,
          fontWeight: FontWeight.w700,
          height: 32 / 26,
          leadingDistribution: TextLeadingDistribution.even,
        ),
        // The board's line box, its leading over the line too.
        textHeightBehavior: const TextHeightBehavior(),
      ),
      const SizedBox(height: 4),
      AppText(
        line,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: context.stagePalette.muted,
          fontSize: 20,
          height: 26 / 20,
          leadingDistribution: TextLeadingDistribution.even,
        ),
        // The board's line box, its leading over the line too.
        textHeightBehavior: const TextHeightBehavior(),
      ),
      const SizedBox(height: 14),
      child,
    ],
  );
}

/// The box of a choice in the sheet. The chosen one has a 3 px ink edge and a
/// lighter fill, and eases into that in 160 ms. Null [onTap] cannot be chosen.
class UseInLoopChoiceBox extends StatelessWidget {
  /// Creates the box.
  const new({
    required this.height,
    required this.inset,
    required this.selected,
    required this.label,
    required this.onTap,
    required this.child,
    super.key,
  });

  /// How long a choice takes to change.
  static const Duration duration = Duration(milliseconds: 160);

  /// The box's height.
  final double height;

  /// The space at each end, inside a 2 px edge.
  final double inset;

  /// Whether it is the chosen one.
  final bool selected;

  /// What is spoken for it.
  final String label;

  /// Chooses it.
  final VoidCallback? onTap;

  /// What stands in it.
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onTap != null,
    selected: selected,
    label: label,
    onTap: onTap,
    excludeSemantics: true,
    child: SetupFocusable(
      radius: 14,
      onActivate: onTap,
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : duration,
        curve: Curves.easeOut,
        height: height,
        // The chosen edge takes its extra pixel from the padding, so what
        // stands in it stays where it is.
        padding: EdgeInsets.symmetric(horizontal: selected ? inset - 1 : inset),
        decoration: BoxDecoration(
          color: selected
              ? context.stagePalette.toast
              : context.stagePalette.sheet,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? context.stagePalette.ink
                : context.stagePalette.edge,
            width: selected ? 3 : 2,
          ),
        ),
        child: child,
      ),
    ),
  );
}

/// The tick of a chosen box, which fades in with its edge.
class UseInLoopTick extends StatelessWidget {
  /// Creates the tick, [size] wide.
  const new({required this.shown, required this.size, super.key});

  /// Whether the box is the chosen one.
  final bool shown;

  /// The disc's width.
  final double size;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : UseInLoopChoiceBox.duration,
    opacity: shown ? 1 : 0,
    child: LibraryTickDisc(size: size),
  );
}

/// The tracks, two in a row; one that holds audio is dimmed.
class UseInLoopTracks extends StatelessWidget {
  /// Creates the tracks named [trackNames].
  const new({required this.trackNames, super.key});

  /// The track names, by channel.
  final List<String> trackNames;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<UseInLoopCubit>();
    final (empty, chosen) = context.select<UseInLoopCubit, (List<bool>, int?)>(
      (c) => (c.state.emptyTracks, c.state.track),
    );
    return Column(
      spacing: 10,
      children: [
        for (var first = 0; first < empty.length; first += 2)
          Row(
            spacing: 10,
            children: [
              for (final track in [first, first + 1])
                Expanded(
                  child: track < empty.length
                      ? UseInLoopTrack(
                          key: Key('use_in_loop_track_$track'),
                          number: track + 1,
                          name: l10n.trackName(trackNames, track),
                          empty: empty[track],
                          selected: track == chosen,
                          onTap: () => cubit.chooseTrack(track),
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          ),
      ],
    );
  }
}

/// One track: its number, its name, and whether it is empty.
class UseInLoopTrack extends StatelessWidget {
  /// Creates the track's tile.
  const new({
    required this.number,
    required this.name,
    required this.empty,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// Its number on the stage.
  final int number;

  /// Its name.
  final String name;

  /// Whether it can take the file.
  final bool empty;

  /// Whether it is the chosen one.
  final bool selected;

  /// Chooses it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = empty ? l10n.useInLoopTrackEmpty : l10n.useInLoopTrackTaken;
    return Opacity(
      opacity: empty ? 1 : 0.4,
      child: UseInLoopChoiceBox(
        height: 80,
        inset: 16,
        selected: selected,
        label: '$number. $name. $state',
        onTap: empty ? onTap : null,
        child: Row(
          spacing: 14,
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: context.libraryPalette.level,
                  width: 2,
                ),
              ),
              child: AppText(
                '$number',
                style: TextStyle(
                  color: context.stagePalette.ink,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                ),
              ),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  AppText(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.stagePalette.ink,
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                    ),
                  ),
                  AppText(
                    state,
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: 18,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
            UseInLoopTick(shown: selected, size: 30),
          ],
        ),
      ),
    );
  }
}

/// The three ways to time the file, each with what it does or why it cannot.
class UseInLoopTimings extends StatelessWidget {
  /// Creates the choices.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<UseInLoopCubit>();
    final state = context.watch<UseInLoopCubit>().state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        for (final timing in LoopTiming.values)
          UseInLoopTimingRow(
            key: Key('use_in_loop_${timing.name}'),
            title: switch (timing) {
              LoopTiming.fileTempo => l10n.useInLoopFileTempo,
              LoopTiming.adapt => l10n.useInLoopAdapt,
              LoopTiming.unchanged => l10n.useInLoopUnchanged,
            },
            body: switch (state.reasonOf(timing)) {
              final reason? => _reason(l10n, state, reason),
              null => _body(l10n, state, timing),
            },
            refused: state.reasonOf(timing) != null,
            selected: timing == state.timing,
            onTap: state.choosable(timing)
                ? () => cubit.chooseTiming(timing)
                : null,
          ),
      ],
    );
  }

  static String _body(
    AppLocalizations l10n,
    UseInLoopState state,
    LoopTiming timing,
  ) => switch (timing) {
    LoopTiming.fileTempo =>
      state.rigEmpty
          ? l10n.useInLoopFileTempoBody
          : l10n.useInLoopFileTempoOthers,
    LoopTiming.adapt =>
      state.clockOwned
          ? l10n.useInLoopAdaptClock(tempoFigure(state.bpm))
          : l10n.useInLoopAdaptBody(tempoFigure(state.bpm)),
    LoopTiming.unchanged => l10n.useInLoopUnchangedBody,
  };

  static String _reason(
    AppLocalizations l10n,
    UseInLoopState state,
    TrackImportRefusal reason,
  ) => switch (reason) {
    TrackImportRefusal.notRunning => l10n.useInLoopNoDevice,
    TrackImportRefusal.externalClock => l10n.useInLoopNotUnderClock,
    TrackImportRefusal.clockNotSynced => l10n.useInLoopClockWaiting,
    TrackImportRefusal.loopRecording => l10n.useInLoopLoopRecording,
    // The chosen track was empty a moment ago: the tracks say so next.
    TrackImportRefusal.otherTiming ||
    TrackImportRefusal.trackNotEmpty => l10n.useInLoopFileTempoOthers,
    TrackImportRefusal.tempoRange => l10n.useInLoopFileTempoRange,
    TrackImportRefusal.noTempo => l10n.useInLoopAdaptNoTempo,
    TrackImportRefusal.tooFar => l10n.useInLoopAdaptTooFar(
      tempoFigure(state.bpm),
    ),
    TrackImportRefusal.longerThanLoop => switch (state.fitsInBars) {
      final bars? => l10n.useInLoopTooLongFor(bars),
      null => l10n.useInLoopTooLong,
    },
    TrackImportRefusal.overMaximum => l10n.useInLoopOverMaximum(
      l10n.maxLoopMinutes(((state.maxLoopSeconds ?? 0) / 60).round()),
    ),
  };
}

/// One way to time the file, 110 high: its [title] in 28 over its [body]. A
/// [refused] one says why beside a triangle, and its title is dimmed unless
/// it is the chosen one.
class UseInLoopTimingRow extends StatelessWidget {
  /// Creates the row.
  const new({
    required this.title,
    required this.body,
    required this.refused,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// What it is called.
  final String title;

  /// What it does, or why it cannot.
  final String body;

  /// Whether [body] is a reason against it.
  final bool refused;

  /// Whether it is the chosen one.
  final bool selected;

  /// Chooses it; null when it cannot be chosen.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final stage = context.stagePalette;
    final color = !refused
        ? stage.muted
        : selected
        ? stage.ink
        : stage.soft;
    return UseInLoopChoiceBox(
      height: 110,
      inset: 28,
      selected: selected,
      label: '$title. $body',
      onTap: onTap,
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                Opacity(
                  opacity: refused && !selected ? 0.4 : 1,
                  child: AppText(
                    title,
                    style: TextStyle(
                      color: stage.ink,
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                    ),
                  ),
                ),
                Row(
                  spacing: 10,
                  children: [
                    if (refused)
                      LibraryGlyphView(
                        glyph: LibraryGlyph.warning,
                        color: color,
                        size: 24,
                        stroke: 2.2,
                      ),
                    Expanded(
                      child: AppText(
                        body,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: color,
                          fontSize: 22,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          UseInLoopTick(shown: selected, size: 36),
        ],
      ),
    );
  }
}

/// The bars in the file, the tempo they give it, and Listen. The bars are
/// dimmed in their place while the file is left unchanged.
class UseInLoopBars extends StatelessWidget {
  /// Creates the row.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final needed = context.select<UseInLoopCubit, bool>(
      (c) => c.state.timing != LoopTiming.unchanged,
    );
    final playing = context.select<LibraryAudioCubit, bool>(
      (c) => c.state.preview != null,
    );
    return Container(
      height: 104,
      decoration: BoxDecoration(
        border: Border.symmetric(
          horizontal: BorderSide(
            color: context.libraryPalette.sheetRule,
            width: 2,
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: ExcludeFocus(
              excluding: !needed,
              child: ExcludeSemantics(
                excluding: !needed,
                child: IgnorePointer(
                  ignoring: !needed,
                  child: AnimatedOpacity(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : UseInLoopChoiceBox.duration,
                    opacity: needed ? 1 : 0.35,
                    child: const Row(
                      children: [
                        UseInLoopBarCount(),
                        SizedBox(width: 36),
                        Expanded(child: UseInLoopFileTempo()),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          LibraryListenButton(
            key: const Key('use_in_loop_listen'),
            playing: playing,
            onTap: () => unawaited(context.read<LibraryAudioCubit>().preview()),
          ),
        ],
      ),
    );
  }
}

/// `Bars in the file`, the stepper, and `Use bar count`, which turns into
/// `Confirmed`.
class UseInLoopBarCount extends StatelessWidget {
  /// Creates the count.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<UseInLoopCubit>();
    final state = context.watch<UseInLoopCubit>().state;
    final ink = context.stagePalette.ink;
    return Row(
      spacing: 12,
      children: [
        SizedBox(
          width: 220,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              AppText(
                l10n.useInLoopBars,
                style: TextStyle(
                  color: ink,
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                ),
              ),
              AppText(
                '${state.beatsPerBar}/${state.beatUnit}',
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 20,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
        UseInLoopStepButton(
          key: const Key('use_in_loop_fewer'),
          sign: '−',
          label: l10n.useInLoopFewerBars,
          onStep: state.bars > 1 ? () => cubit.stepBars(-1) : null,
        ),
        SizedBox(
          width: 84,
          child: AppText(
            '${state.bars}',
            key: const Key('use_in_loop_bars'),
            textAlign: TextAlign.center,
            maxLines: 1,
            style: TextStyle(
              color: ink,
              fontSize: 40,
              fontWeight: FontWeight.w700,
              height: 1.2,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        UseInLoopStepButton(
          key: const Key('use_in_loop_more'),
          sign: '+',
          label: l10n.useInLoopMoreBars,
          onStep: state.bars < UseInLoopCubit.maxBars
              ? () => cubit.stepBars(1)
              : null,
        ),
        SizedBox(
          width: 212,
          height: 64,
          child: LibraryFootSwitcher(
            child: state.confirmed
                ? Semantics(
                    key: const Key('use_in_loop_confirmed'),
                    liveRegion: true,
                    child: SizedBox(
                      height: 64,
                      child: Row(
                        spacing: 12,
                        children: [
                          const LibraryTickDisc(size: 30),
                          AppText(
                            l10n.useInLoopBarsConfirmed,
                            style: TextStyle(
                              color: ink,
                              fontSize: 23,
                              fontWeight: FontWeight.w700,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : SetupMorphButton(
                    key: const Key('use_in_loop_confirm'),
                    primary: state.timing != LoopTiming.unchanged,
                    label: l10n.useInLoopConfirmBars,
                    onTap: cubit.confirmBars,
                  ),
          ),
        ),
      ],
    );
  }
}

/// The bar count's 76 by 64 minus or plus, which repeats while held.
class UseInLoopStepButton extends StatelessWidget {
  /// Creates the button.
  const new({
    required this.sign,
    required this.label,
    required this.onStep,
    super.key,
  });

  /// What is drawn on it.
  final String sign;

  /// Its spoken name.
  final String label;

  /// One step; null at the end of the range.
  final VoidCallback? onStep;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onStep != null,
    label: label,
    onTap: onStep,
    excludeSemantics: true,
    child: HoldToRepeat(
      onStep: onStep,
      builder: (context, onTap) => SetupFocusable(
        onActivate: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.4 : 1,
          child: Container(
            width: 76,
            height: 64,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: context.setupPalette.line, width: 2),
            ),
            child: AppText(
              sign,
              style: TextStyle(
                color: context.setupPalette.buttonText,
                fontSize: 34,
                fontWeight: FontWeight.w700,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The tempo the confirmed bars give the file; unknown before that.
class UseInLoopFileTempo extends StatelessWidget {
  /// Creates the tempo.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (confirmed, needed, bpm) = context
        .select<UseInLoopCubit, (bool, bool, double)>(
          (c) => (
            c.state.confirmed,
            c.state.timing != LoopTiming.unchanged,
            c.state.fileBpm,
          ),
        );
    final note = TextStyle(
      color: context.stagePalette.muted,
      fontSize: 20,
      height: 1.2,
    );
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 2,
      children: [
        AppText(l10n.useInLoopBpm, style: note),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          spacing: 14,
          children: [
            AppText(
              confirmed
                  ? l10n.useInLoopBpmValue(tempoFigure(bpm))
                  : l10n.useInLoopBpmUnknown,
              key: const Key('use_in_loop_file_bpm'),
              style: TextStyle(
                color: confirmed
                    ? context.stagePalette.ink
                    : context.stagePalette.muted,
                fontSize: 28,
                fontWeight: FontWeight.w700,
                height: 1.2,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (needed)
              Flexible(
                child: AppText(
                  confirmed
                      ? l10n.useInLoopBpmFromBars
                      : l10n.useInLoopBpmConfirm,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: note,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// The line beside `Load`: what it waits for, or what it does. Why Listen did
/// not start takes its place.
class UseInLoopLine extends StatelessWidget {
  /// Creates the line.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<UseInLoopCubit>().state;
    final refusal = context.select<LibraryAudioCubit, LibraryListenRefusal?>(
      (c) => c.state.previewRefusal,
    );
    final text = refusal != null
        ? listenRefusal(l10n, refusal)
        : _line(l10n, state);
    return Semantics(
      liveRegion: true,
      child: AppText(
        text,
        key: const Key('use_in_loop_line'),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: refusal != null
              ? context.libraryPalette.failure
              : context.stagePalette.muted,
          fontSize: 22,
          height: 1.2,
        ),
      ),
    );
  }

  static String _line(AppLocalizations l10n, UseInLoopState state) {
    // The tracks' heading, or the timing's row, already says why.
    if (state.rigFull) return '';
    if (state.track == null) return l10n.useInLoopChooseTrack;
    if (state.refusalOf(state.timing) != null) return '';
    if (state.needsBars) return l10n.useInLoopConfirmToLoad;
    return switch (state.timing) {
      LoopTiming.fileTempo when state.rigEmpty => l10n.useInLoopBecomesLoop(
        state.bars,
        tempoFigure(state.fileBpm),
      ),
      LoopTiming.adapt => l10n.useInLoopBecomes(
        audioClock(
          Duration(milliseconds: (state.adaptedSeconds * 1000).round()),
        ),
        state.bars,
        tempoFigure(state.bpm),
      ),
      LoopTiming.fileTempo ||
      LoopTiming.unchanged => l10n.useInLoopLoadsStopped,
    };
  }
}
