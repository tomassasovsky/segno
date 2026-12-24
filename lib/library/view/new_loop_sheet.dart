import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart' show LooperRepository;
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/application/eds_setup.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/cubit/new_loop_cubit.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/library/view/library_sheet_route.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/model/stored_track_name.dart';
import 'package:segno/looper/view/edit_panel/edit_choices.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/session/session.dart';
import 'package:segno/theme/theme.dart';

/// What `Start new session` was confirmed with: the template to apply, or none
/// for Empty tracks, and whether the effects, tempo and pedal setup stay.
typedef NewLoopConfirmation = ({NewLoopTemplate? template, bool keepSetup});

/// Asks before `New session` (plan D8: it always asks), then starts it through
/// [SessionCubit.newLoop] with the chosen start (#1513). `Cancel` changes
/// nothing.
Future<void> startNewLoop(BuildContext context) async {
  final session = context.read<SessionCubit>();
  final library = context.read<LibraryCubit>();
  final trackNames = context.read<TracksCubit>().state.names;
  final inputNames = context.read<InputsCubit>().state.names;
  final confirmed = await Navigator.of(context).push(
    LibrarySheetRoute<NewLoopConfirmation>(
      barrierLabel: context.l10n.cancel,
      builder: (_) => BlocProvider(
        create: (_) => NewLoopCubit(
          catalogue: context.read<FxCatalogueRepository>(),
          looper: context.read<LooperRepository>(),
          inputNames: inputNames,
        ),
        child: NewLoopSheet(
          currentName: session.state.currentSessionName,
          trackNames: trackNames,
          inputNames: inputNames,
        ),
      ),
    ),
  );
  if (confirmed == null) return;
  // A New session ends Listen (plan D10).
  library.stopListening();
  await session.newLoop(
    template: confirmed.template,
    keepSetup: confirmed.keepSetup,
  );
}

/// The height the New session sheet keeps under the toggle: one line and two
/// lines more, 14 apart, in 22 at 1.35, then the two rows of inputs 22 below.
const double kNewLoopLinesHeight =
    30 + 14 + 60 + 22 + 2 * EditChoiceGrid.cellHeight + EditChoiceGrid.gap;

/// The New session sheet (LibNewSong): `Start with` Empty tracks or Ed's
/// setup, whether the effects, tempo and pedal setup stay, and that the
/// current session stays in the Library. Pops a [NewLoopConfirmation] on
/// `Start new session` and null on `Cancel`.
class NewLoopSheet extends StatelessWidget {
  /// Creates the sheet for the current session [currentName], whose tracks
  /// are named [trackNames], on an interface whose inputs are [inputNames].
  const new({
    required this.currentName,
    required this.trackNames,
    required this.inputNames,
    super.key,
  });

  /// The current session's name, or null while it has none yet.
  final String? currentName;

  /// The track names, by channel, which Ed's setup replaces on tracks 1 to 4.
  final List<String> trackNames;

  /// What the player calls the inputs, by input.
  final Map<int, String> inputNames;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = TextStyle(
      color: context.stagePalette.muted,
      fontSize: 22,
      height: 1.35,
    );
    final state = context.watch<NewLoopCubit>().state;
    final eds = state.start == NewLoopStart.edsSetup;
    final edsStatus = state.edsForStart;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        key: const Key('new_loop_sheet'),
        width: 1100,
        padding: const EdgeInsets.symmetric(horizontal: 52, vertical: 44),
        decoration: BoxDecoration(
          color: context.libraryPalette.sheet,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: context.libraryPalette.sheetEdge, width: 2),
          boxShadow: [
            BoxShadow(
              color: context.libraryPalette.shadow,
              offset: const Offset(0, 30),
              blurRadius: 80,
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppText(
              l10n.libraryNewLoop,
              style: TextStyle(
                color: context.stagePalette.ink,
                fontSize: 44,
                fontWeight: FontWeight.w700,
                height: 1.1,
              ),
            ),
            const SizedBox(height: 28),
            AppText(
              l10n.libraryNewLoopStartWith,
              style: TextStyle(
                color: context.stagePalette.muted,
                fontSize: 22,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 14),
            NewLoopStartPick(selected: state.start),
            const SizedBox(height: 28),
            NewLoopKeepToggle(keep: state.keepSetup),
            const SizedBox(height: 28),
            // The sheet keeps one size whichever start is chosen: the lines
            // under the toggle have room for their longest case (the kept
            // line, two lines of names and the two rows of inputs). The lines
            // fill it from the top, and the rows stay at the bottom. Why Ed's
            // setup cannot start takes the rows' place.
            SizedBox(
              key: const Key('new_loop_lines'),
              height: kNewLoopLinesHeight,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  NewLoopKeptLine(name: currentName, style: muted),
                  if (eds) ...[
                    const SizedBox(height: 14),
                    NewLoopNamesLine(trackNames: trackNames, style: muted),
                    if (edsStatus != EdsSetupStatus.ready) ...[
                      const SizedBox(height: 14),
                      NewLoopEdsLine(status: edsStatus, style: muted),
                    ] else if (state.inputs.length > 1) ...[
                      const Spacer(),
                      for (final part in EdsInput.values) ...[
                        if (part != EdsInput.values.first)
                          const SizedBox(height: EditChoiceGrid.gap),
                        NewLoopInputRow(
                          key: Key('new_loop_input_${part.name}'),
                          part: part,
                          inputNames: inputNames,
                        ),
                      ],
                    ] else ...[
                      const SizedBox(height: 14),
                      NewLoopOneInputLine(
                        input: state.inputs.firstOrNull,
                        inputNames: inputNames,
                        style: muted,
                      ),
                    ],
                  ],
                ],
              ),
            ),
            const SizedBox(height: 28),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                LibraryButton(
                  key: const Key('new_loop_cancel'),
                  label: l10n.cancel,
                  fontSize: 23,
                  textColor: context.libraryPalette.figure,
                  onTap: () => Navigator.of(context).pop(),
                ),
                const SizedBox(width: 14),
                LibraryButton(
                  key: const Key('new_loop_start'),
                  look: LibraryButtonLook.primary,
                  label: l10n.libraryNewLoopStart,
                  fontSize: 23,
                  padding: 26,
                  // Waits for Ed's setup's sounds, and stays off when they
                  // cannot be used.
                  onTap: state.canStart
                      ? () => Navigator.of(context).pop<NewLoopConfirmation>((
                          template: state.chosenTemplate,
                          keepSetup: state.keepSetup,
                        ))
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The sheet's two `Start with` cards, 14 apart and as tall as the taller:
/// Empty tracks and Ed's setup, [selected] chosen.
class NewLoopStartPick extends StatelessWidget {
  /// Creates the cards with [selected] chosen.
  const new({required this.selected, super.key});

  /// The chosen start.
  final NewLoopStart selected;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<NewLoopCubit>();
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: NewLoopStartCard(
              key: const Key('new_loop_template_empty'),
              title: l10n.libraryNewLoopEmptyTracks,
              text: l10n.libraryNewLoopEmptySummary,
              selected: selected == NewLoopStart.emptyTracks,
              onTap: () => unawaited(cubit.choose(NewLoopStart.emptyTracks)),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: NewLoopStartCard(
              key: const Key('new_loop_template_eds'),
              title: l10n.libraryNewLoopEdsSetup,
              text: l10n.libraryNewLoopEdsSummary,
              selected: selected == NewLoopStart.edsSetup,
              onTap: () => unawaited(cubit.choose(NewLoopStart.edsSetup)),
            ),
          ),
        ],
      ),
    );
  }
}

/// One `Start with` card: its [title] in 28 bold and [text] under it. The
/// chosen card has a 3 px ink edge, a lighter fill and a tick in a circle
/// in its corner.
class NewLoopStartCard extends StatelessWidget {
  /// Creates the card.
  const new({
    required this.title,
    required this.text,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// The start's name.
  final String title;

  /// What it gives.
  final String text;

  /// Whether it is chosen.
  final bool selected;

  /// Chooses it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? const Duration(milliseconds: 1)
        : const Duration(milliseconds: 160);
    return Semantics(
      button: true,
      selected: selected,
      label: '$title. $text',
      excludeSemantics: true,
      child: LoopFocusable(
        radius: 16,
        onActivate: onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: duration,
            curve: Curves.easeOut,
            // The border is inside the card's box, so the chosen card's
            // wider edge takes its extra pixel from the padding and both
            // cards keep one size.
            padding: EdgeInsets.symmetric(
              horizontal: selected ? 23 : 24,
              vertical: selected ? 21 : 22,
            ),
            decoration: BoxDecoration(
              color: selected ? context.stagePalette.toast : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected
                    ? context.stagePalette.ink
                    : context.stagePalette.edge,
                width: selected ? 3 : 2,
              ),
            ),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 40),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(
                        title,
                        style: TextStyle(
                          color: context.stagePalette.ink,
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 8),
                      AppText(
                        text,
                        style: TextStyle(
                          color: context.stagePalette.muted,
                          fontSize: 20,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                // The tick sits 14 from the card's outer corner, whatever
                // the edge's width.
                Positioned(
                  top: 14 - 22 - 2,
                  right: 14 - 24 - 2,
                  child: AnimatedOpacity(
                    duration: duration,
                    opacity: selected ? 1 : 0,
                    child: Container(
                      key: selected ? const Key('new_loop_tick') : null,
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: context.stagePalette.ink,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: LibraryGlyphView(
                        glyph: LibraryGlyph.tick,
                        color: context.stagePalette.band,
                        size: 20,
                        stroke: 3,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `Keep your effects, tempo and pedal setup` and its 96×52 toggle, between
/// two rules. On, the track is ink and the dark knob sits right; off, the
/// track is dark and the knob sits left.
class NewLoopKeepToggle extends StatelessWidget {
  /// Creates the row with the toggle [keep].
  const new({required this.keep, super.key});

  /// Whether the setup stays.
  final bool keep;

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.libraryNewLoopKeeps;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? const Duration(milliseconds: 1)
        : const Duration(milliseconds: 160);
    void flip() => context.read<NewLoopCubit>().keepSetup(keep: !keep);
    return Semantics(
      toggled: keep,
      label: label,
      excludeSemantics: true,
      child: LoopFocusable(
        radius: 12,
        onActivate: flip,
        child: GestureDetector(
          key: const Key('new_loop_keep'),
          behavior: HitTestBehavior.opaque,
          onTap: flip,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              border: Border.symmetric(
                horizontal: BorderSide(color: context.libraryPalette.sheetRule),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: AppText(
                    label,
                    style: TextStyle(
                      color: context.stagePalette.ink,
                      fontSize: 24,
                    ),
                  ),
                ),
                AnimatedContainer(
                  duration: duration,
                  curve: Curves.easeOut,
                  width: 96,
                  height: 52,
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: keep
                        ? context.stagePalette.ink
                        : context.stagePalette.edge,
                    borderRadius: BorderRadius.circular(26),
                  ),
                  child: AnimatedAlign(
                    duration: duration,
                    curve: Curves.easeOut,
                    alignment: keep
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: AnimatedContainer(
                      duration: duration,
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: keep
                            ? context.stagePalette.band
                            : context.libraryPalette.label,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Why Ed's setup cannot start yet: its sounds are loading, one is missing,
/// or they would go over the effects budget (#1513 D3).
class NewLoopEdsLine extends StatelessWidget {
  /// Creates the line for Ed's setup's [status] in [style].
  const new({required this.status, required this.style, super.key});

  /// Where Ed's setup's sounds are.
  final EdsSetupStatus status;

  /// The line's style; a refusal takes the failure colour.
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final refused =
        status == EdsSetupStatus.missing || status == EdsSetupStatus.overBudget;
    return Semantics(
      liveRegion: true,
      child: AppText(
        switch (status) {
          EdsSetupStatus.idle ||
          EdsSetupStatus.loading ||
          EdsSetupStatus.ready => l10n.libraryNewLoopEdsLoading,
          EdsSetupStatus.missing => l10n.libraryNewLoopEdsMissing,
          EdsSetupStatus.overBudget => l10n.libraryNewLoopEdsOverBudget,
        },
        key: const Key('new_loop_summary'),
        style: refused
            ? style.copyWith(color: context.libraryPalette.failure)
            : style,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// One input to pick for Ed's setup (SEG-280): what plugs in there and the
/// tracks that record it, then a cell per input, the chosen one white.
class NewLoopInputRow extends StatefulWidget {
  /// Creates the row that picks the input of [part].
  const new({required this.part, required this.inputNames, super.key});

  /// What the row picks the input of.
  final EdsInput part;

  /// What the player calls the inputs, by input.
  final Map<int, String> inputNames;

  @override
  State<NewLoopInputRow> createState() => _NewLoopInputRowState();
}

class _NewLoopInputRowState extends State<NewLoopInputRow> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // With more inputs than fit, the row opens with the chosen one second,
    // clear of the soft edge.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final state = context.read<NewLoopCubit>().state;
      final at = state.inputs.indexOf(_chosen(state.edsInputs!));
      _scroll.jumpTo(
        ((at - 1) * (EditChoiceGrid.leastWidth + EditChoiceGrid.gap)).clamp(
          0,
          _scroll.position.maxScrollExtent,
        ),
      );
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  SoundSource _chosen(EdsInputs inputs) => switch (widget.part) {
    EdsInput.guitar => inputs.guitar,
    EdsInput.mic => inputs.mic,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<NewLoopCubit>();
    final state = context.watch<NewLoopCubit>().state;
    final label = switch (widget.part) {
      EdsInput.guitar => l10n.libraryNewLoopEdsGuitar,
      EdsInput.mic => l10n.libraryNewLoopEdsMic,
    };
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: label,
      child: Row(
        children: [
          SizedBox(
            width: 180,
            child: ExcludeSemantics(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppText(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.stagePalette.ink,
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  AppText(
                    [
                      for (final track in edsSetup)
                        if (track.records.contains(widget.part)) track.name,
                    ].join(', '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: 18,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: EditChoiceGrid(
              controller: _scroll,
              columns: 2,
              rows: 1,
              choices: [
                for (final source in state.inputs)
                  EditChoice(
                    id: source.input,
                    label: l10n.inputName(widget.inputNames, source.input),
                    on: source == _chosen(state.edsInputs!),
                    onTap: () => cubit.chooseInput(widget.part, source),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// What Ed's setup records when there is nothing to pick: the interface's one
/// [input], or with no interface the inputs the tracks have.
class NewLoopOneInputLine extends StatelessWidget {
  /// Creates the line for [input] in [style].
  const new({
    required this.input,
    required this.inputNames,
    required this.style,
    super.key,
  });

  /// The only input, or null with no interface.
  final SoundSource? input;

  /// What the player calls the inputs, by input.
  final Map<int, String> inputNames;

  /// The line's style.
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final input = this.input;
    return AppText(
      input == null
          ? l10n.libraryNewLoopEdsNoInputs
          : l10n.libraryNewLoopEdsOneInput(
              l10n.inputName(inputNames, input.input),
            ),
      key: const Key('new_loop_one_input'),
      style: style,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// Track names are global (#1513 Q3): says so, and names the custom names
/// on tracks 1 to 4 that Ed's setup replaces.
class NewLoopNamesLine extends StatelessWidget {
  /// Creates the line for the current [trackNames] in [style].
  const new({required this.trackNames, required this.style, super.key});

  /// The track names, by channel.
  final List<String> trackNames;

  /// The line's style.
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final replaced = [
      for (final track in edsSetup)
        if (track.channel < trackNames.length &&
            trackNames[track.channel] !=
                storedDefaultTrackName(track.channel) &&
            trackNames[track.channel] != track.name)
          trackNames[track.channel],
    ];
    final line = switch (replaced) {
      [] => l10n.libraryNewLoopNamesShared,
      [final name] =>
        '${l10n.libraryNewLoopNamesShared} '
            '${l10n.libraryNewLoopNameReplaced(name)}',
      [...final names, final last] =>
        '${l10n.libraryNewLoopNamesShared} '
            '${l10n.libraryNewLoopNamesReplaced(names.join(', '), last)}',
    };
    return AppText(
      line,
      key: const Key('new_loop_names'),
      style: style,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// "`name` stays in your Library.", the name bold in ink, or "Your current
/// session stays in your Library." while the loop has no name yet.
class NewLoopKeptLine extends StatelessWidget {
  /// Creates the line for the current session [name] in [style].
  const new({required this.name, required this.style, super.key});

  /// The current session's name, or null while it has none.
  final String? name;

  /// The line's style; the name takes the ink colour.
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = this.name;
    if (name == null) {
      return AppText(
        l10n.libraryNewLoopStaysUnnamed,
        key: const Key('new_loop_kept'),
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    return LibraryStrongText(
      key: const Key('new_loop_kept'),
      text: l10n.libraryNewLoopStays(name),
      strong: name,
      style: style,
    );
  }
}
