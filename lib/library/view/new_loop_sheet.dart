import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart' show LooperRepository;
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/application/eds_setup.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/cubit/new_loop_cubit.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/stored_track_name.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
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
  final catalogue = context.read<FxCatalogueRepository>();
  final looper = context.read<LooperRepository>();
  final trackNames = context.read<TracksCubit>().state.names;
  final confirmed = await Navigator.of(context).push(
    NewLoopRoute(
      barrierLabel: context.l10n.cancel,
      builder: (_) => BlocProvider(
        create: (_) => NewLoopCubit(catalogue: catalogue, looper: looper),
        child: NewLoopSheet(
          currentName: session.state.currentSessionName,
          trackNames: trackNames,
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

/// The route the New session sheet opens in (LibNewSong): a scrim over the
/// Library below its 112-high header, and the sheet rising into place. It
/// opens in 160 ms and closes in 120 ms, ease-out; with reduced motion it
/// only fades. A tap on the scrim cancels.
class NewLoopRoute extends PopupRoute<NewLoopConfirmation> {
  /// Creates the route around the sheet [builder] makes.
  new({required this.builder, required this.barrierLabel});

  /// Builds the sheet.
  final WidgetBuilder builder;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 160);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Builder(builder: builder);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => NewLoopTransition(animation: animation, child: child);
}

/// The sheet's frame on the 1920×1080 board, scaled as the Library is: the
/// scrim from the header's rule down, and the sheet centred at 56% of the
/// height. [animation] fades both and lifts the sheet 24 px while it grows
/// from 96%; with reduced motion only the fade runs.
class NewLoopTransition extends StatelessWidget {
  /// Creates the frame for [child] driven by [animation].
  const new({required this.animation, required this.child, super.key});

  /// The route's animation.
  final Animation<double> animation;

  /// The sheet.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final eased = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeOut.flipped,
    );
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox.fromSize(
          size: kLoopPenSize,
          child: Stack(
            children: [
              Positioned.fill(
                top: 112,
                child: IgnorePointer(
                  child: FadeTransition(
                    opacity: eased,
                    child: const ColoredBox(color: LibraryPalette.scrim),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: kLoopPenSize.height * 0.56,
                child: FractionalTranslation(
                  translation: const Offset(0, -0.5),
                  child: Center(
                    child: FadeTransition(
                      opacity: eased,
                      child: reduced
                          ? child
                          : AnimatedBuilder(
                              animation: eased,
                              builder: (context, sheet) => Transform.translate(
                                offset: Offset(0, 24 * (1 - eased.value)),
                                child: Transform.scale(
                                  scale: 0.96 + 0.04 * eased.value,
                                  child: sheet,
                                ),
                              ),
                              child: child,
                            ),
                    ),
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

/// The height the New session sheet keeps for its lines under the toggle:
/// one line, then two lines and two lines more, 14 apart, in 22 at 1.35.
const double kNewLoopLinesHeight = 30 + 14 + 60 + 14 + 60;

/// The New session sheet (LibNewSong): `Start with` Empty tracks or Ed's
/// setup, whether the effects, tempo and pedal setup stay, and that the
/// current session stays in the Library. Pops a [NewLoopConfirmation] on
/// `Start new session` and null on `Cancel`.
class NewLoopSheet extends StatelessWidget {
  /// Creates the sheet for the current session [currentName], whose tracks
  /// are named [trackNames].
  const new({required this.currentName, required this.trackNames, super.key});

  /// The current session's name, or null while it has none yet.
  final String? currentName;

  /// The track names, by channel, which Ed's setup replaces on tracks 1 to 4.
  final List<String> trackNames;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    const muted = TextStyle(
      color: StagePalette.muted,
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
          color: LibraryPalette.sheet,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: LibraryPalette.sheetEdge, width: 2),
          boxShadow: const [
            BoxShadow(
              color: LibraryPalette.shadow,
              offset: Offset(0, 30),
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
              style: const TextStyle(
                color: StagePalette.ink,
                fontSize: 44,
                fontWeight: FontWeight.w700,
                height: 1.1,
              ),
            ),
            const SizedBox(height: 28),
            AppText(
              l10n.libraryNewLoopStartWith,
              style: const TextStyle(
                color: StagePalette.muted,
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
            // line, a two-line Ed's setup status and two lines of names),
            // and fill it from the top.
            SizedBox(
              key: const Key('new_loop_lines'),
              height: kNewLoopLinesHeight,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  NewLoopKeptLine(name: currentName, style: muted),
                  if (eds && edsStatus != EdsSetupStatus.ready) ...[
                    const SizedBox(height: 14),
                    NewLoopEdsLine(status: edsStatus, style: muted),
                  ],
                  if (eds) ...[
                    const SizedBox(height: 14),
                    NewLoopNamesLine(trackNames: trackNames, style: muted),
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
                  textColor: LibraryPalette.figure,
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
              color: selected ? StagePalette.toast : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected ? StagePalette.ink : StagePalette.edge,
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
                        style: const TextStyle(
                          color: StagePalette.ink,
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 8),
                      AppText(
                        text,
                        style: const TextStyle(
                          color: StagePalette.muted,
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
                      decoration: const BoxDecoration(
                        color: StagePalette.ink,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: const LibraryGlyphView(
                        glyph: LibraryGlyph.tick,
                        color: StagePalette.band,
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
            decoration: const BoxDecoration(
              border: Border.symmetric(
                horizontal: BorderSide(color: LibraryPalette.sheetRule),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: AppText(
                    label,
                    style: const TextStyle(
                      color: StagePalette.ink,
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
                    color: keep ? StagePalette.ink : StagePalette.edge,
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
                        color: keep ? StagePalette.band : LibraryPalette.label,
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
        style: refused ? style.copyWith(color: LibraryPalette.failure) : style,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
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
