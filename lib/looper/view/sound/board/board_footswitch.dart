import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/view/standing_notices.dart';
import 'package:segno/control/binding/binding_labels.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/external_pedals/plugged_pedal.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/sound/board/board_edits.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';
import 'package:segno/looper/view/sound/board/board_pedals.dart';
import 'package:segno/looper/view/sound/board/board_popovers.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// Where the menu of a pedal's footswitch is, its arrow on the button that
/// opens it.
const Rect boardFootswitchMenuPlace = Rect.fromLTWH(1010, 330, 760, 388);

/// Where the menu of a whole board's footswitch is, its arrow on the button at
/// [at] across that opens it.
Rect boardWholeFootswitchMenuPlace(double at) =>
    Rect.fromLTWH((at - 380).clamp(24, 1136), 122, 760, 388);

/// What the footswitches turn on and off, as the page follows it.
FxFootswitches watchFootswitches(BuildContext context) =>
    context.select<ControlCubit, FxFootswitches>((cubit) => _read(cubit.state));

FxFootswitches _read(ControlState state) =>
    FxFootswitches(state.globalBindings, state.pedalSetup.external);

/// What a footswitch turns when it turns [pedal].
FxBindingTarget boardFootswitchTarget(BoardPedal pedal) =>
    FxSlotTarget(address: pedal.home.address!, slotId: pedal.id);

/// What [on] is called: Track 1, Clear, CTRL 1 or, [short]ly, 1.
String footswitchName(
  AppLocalizations l10n,
  FxFootswitch on, {
  required FxFootswitches among,
  bool short = false,
}) => switch (on) {
  ConsoleFootswitch(:final key) => switch (pedalTrackChannel(
    key.button,
    key.bank ?? 0,
  )) {
    final channel? when short => '${channel + 1}',
    final channel? => l10n.controlTrackSwitchName(channel + 1),
    null => l10n.footPedalClear,
  },
  JackFootswitch(:final jack, :final index) => externalSwitchName(
    l10n,
    jack,
    among.external.forJack(jack).type,
    index,
  ),
};

/// What the footswitches [on] are called together, or null for none.
String? footswitchNames(
  AppLocalizations l10n,
  List<FxFootswitch> on, {
  required FxFootswitches among,
  bool short = false,
}) => on.isEmpty
    ? null
    : [
        for (final each in on)
          footswitchName(l10n, each, among: among, short: short),
      ].join(', ');

/// Has [to] turn [target] on and off, or no footswitch, as one step.
Future<void> setBoardFootswitch(
  BuildContext context,
  FxBindingTarget target,
  FxFootswitch? to, {
  required BoardEdits edits,
}) async {
  final cubit = context.read<ControlCubit>();
  final before = _read(cubit.state);
  if (before.moved(target, to) == before) return;

  Future<bool> write(
    FxFootswitches Function(FxFootswitches now) change, {
    required bool jacksFirst,
  }) async {
    Future<void> console() =>
        cubit.setGlobalBindings(change(_read(cubit.state)).bindings);
    Future<void> jacks() async {
      final now = _read(cubit.state);
      if (change(now).external == now.external) return;
      await cubit.changePedalSetup(
        (current) => current.copyWith(
          external: change(FxFootswitches(now.bindings, current.external))
              .external,
        ),
      );
    }

    try {
      // Where it goes first: refused there, it stays where it was.
      for (final save in jacksFirst ? [jacks, console] : [console, jacks]) {
        await save();
      }
      return true;
    } on FxReachOverBudget {
      if (context.mounted) {
        context.read<NoticesCubit>().show(
          Notice(
            id: AppNoticeId.fxBindOverBudget,
            tone: NoticeTone.warning,
            title: (l10n) => l10n.fxBindOverBudget,
          ),
        );
      }
    } on Object {
      if (context.mounted) showStorageFailed(context, AppNoticeId.fx);
    }
    return false;
  }

  final done = await write(
    (now) => now.moved(target, to),
    jacksFirst: to is JackFootswitch,
  );
  if (!done) return;
  edits.keepStep(
    () => write(
      (now) => now.movedBack(before, target, to),
      jacksFirst: before.of(target).any((on) => on is JackFootswitch),
    ),
  );
}

/// The menu of the footswitch of a pedal, or of a whole board: every one there
/// is, and what each turns already.
class BoardFootswitchMenu extends StatelessWidget {
  /// Creates a [BoardFootswitchMenu] for [target].
  const new({
    required this.target,
    required this.name,
    required this.edits,
    super.key,
  });

  /// The pedal, or the whole chain of a track or an input.
  final FxBindingTarget target;

  /// What [target] is called.
  final String name;

  /// Keeps the change as a step.
  final BoardEdits edits;

  /// What [on] turns, for its button, or null when it turns nothing here.
  static String? _turns(
    BuildContext context,
    FxFootswitches among,
    FxFootswitch on,
    ControlRig rig,
  ) {
    final l10n = context.l10n;
    // A track with nothing in it is not one a footswitch is used for yet.
    if (among.isAsItCame(on) &&
        !among.turnedBy(on).any((own) => _isUsed(context, own.address.index))) {
      return null;
    }
    final names = [
      for (final target in among.turnedBy(on))
        ?switch (target) {
          FxSlotTarget() => fxSlotName(l10n, rig, target),
          FxRackTarget() => fxRackName(rig, target),
          FxChainTarget(:final address) => switch (address.stage) {
            FxStage.track => l10n.trackName(
              context.read<TracksCubit>().state.names,
              address.index,
            ),
            FxStage.input => watchInputName(context, address.index),
            _ => fxStageLabel(
              l10n,
              context.read<TracksCubit>().state.names,
              address,
            ),
          },
        },
    ];
    return names.isEmpty ? null : names.join(', ');
  }

  static bool _isUsed(BuildContext context, int channel) =>
      context.select<LooperBloc, bool>((b) {
        final track = b.state.tracks.elementAtOrNull(channel);
        return track != null && (track.hasContent || track.effects.isNotEmpty);
      });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.soundBoardPalette;
    final among = watchFootswitches(context);
    final rig = context.select<ControlCubit, ControlRig>((c) => c.state.rig);
    final chosen = among.of(target);
    final plugged = context.select<PedalCubit, List<PedalCtrlJack>>(
      (c) => [
        for (final jack in PedalCtrlJack.values)
          if (pluggedKind(c.state, jack) == PedalCtrlKind.switchPedal) jack,
      ],
    );
    final jacks = [
      for (final jack in PedalCtrlJack.values)
        for (final on in among.onJack(jack))
          if (plugged.contains(jack) || chosen.contains(on)) on,
    ];
    // More than two buttons stand in two rows, and Clear makes room.
    final rows = jacks.length > 2 ? 2 : 1;
    final high = (228 - 12.0 * rows) / (rows + 1);
    final wide = jacks.length > 1 ? 108.0 : 228.0;
    void pick(FxFootswitch? on) =>
        unawaited(setBoardFootswitch(context, target, on, edits: edits));
    return Padding(
      padding: const EdgeInsets.fromLTRB(34, 26, 34, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BoardPopoverHead(l10n.boardFootswitchTitle),
          const SizedBox(height: 18),
          SizedBox(
            height: 228,
            child: Row(
              children: [
                SizedBox(
                  width: 436,
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (final (i, on) in ConsoleFootswitch.all.indexed)
                        if (on.key.bank != null)
                          _Key(
                            on: on,
                            label: '${i + 1}',
                            name: footswitchName(l10n, on, among: among),
                            turns: _turns(context, among, on, rig),
                            chosen: chosen.contains(on),
                            size: const Size(100, 108),
                            fontSize: 34,
                            onTap: () => pick(on),
                          ),
                    ],
                  ),
                ),
                const SizedBox(width: 28),
                SizedBox(
                  width: 228,
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _Key(
                        on: ConsoleFootswitch.all.last,
                        label: l10n.footPedalClear,
                        name: l10n.footPedalClear,
                        turns: _turns(
                          context,
                          among,
                          ConsoleFootswitch.all.last,
                          rig,
                        ),
                        chosen: chosen.contains(ConsoleFootswitch.all.last),
                        size: Size(228, high),
                        onTap: () => pick(ConsoleFootswitch.all.last),
                      ),
                      for (final on in jacks)
                        _Key(
                          on: on,
                          label: externalJackName(l10n, on.jack),
                          name: footswitchName(l10n, on, among: among),
                          // Two buttons on one jack are told apart first.
                          turns: among.onJack(on.jack).length > 1
                              ? l10n.externalButton(on.index + 1)
                              : _turns(context, among, on, rig),
                          chosen: chosen.contains(on),
                          size: Size(wide, high),
                          onTap: () => pick(on),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 13),
          SizedBox(
            height: 64,
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FitText(
                      chosen.isEmpty
                          ? l10n.boardFootswitchNone
                          : (target is FxChainTarget
                                ? l10n.boardFootswitchTurnsAll
                                : l10n.boardFootswitchTurns)(
                              chosen.length,
                              fxHeldList(l10n, [
                                for (final on in chosen)
                                  footswitchName(l10n, on, among: among),
                              ]),
                              name,
                            ),
                      style: TextStyle(
                        color: palette.ink,
                        fontSize: 24,
                        height: 1.2,
                      ),
                    ),
                  ),
                ),
                // A track always has its own to go back to.
                if (chosen.isNotEmpty &&
                    !(target is FxChainTarget &&
                        target.address.stage == FxStage.track))
                  BoardTap(
                    key: const Key('board_footswitch_none'),
                    semanticLabel: l10n.boardFootswitchClear,
                    borderRadius: 16,
                    shrink: 0.96,
                    onTap: () => pick(null),
                    child: Container(
                      height: 64,
                      padding: const EdgeInsets.only(left: 24),
                      alignment: Alignment.center,
                      child: AppText(
                        l10n.boardFootswitchClear,
                        style: TextStyle(
                          color: palette.sky,
                          fontSize: 24,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Key extends StatelessWidget {
  const new({
    required this.on,
    required this.label,
    required this.name,
    required this.turns,
    required this.chosen,
    required this.size,
    required this.onTap,
    this.fontSize = 28,
  });

  final FxFootswitch on;
  final String label;
  final String name;
  final String? turns;
  final bool chosen;
  final Size size;
  final double fontSize;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardPopoverKey(
    key: ValueKey(('board_footswitch', on)),
    label: label,
    // The line under the buttons names what the chosen one turns.
    note: chosen && on is ConsoleFootswitch ? null : turns,
    semanticLabel: [name, ?turns].join(', '),
    on: chosen,
    width: size.width,
    height: size.height,
    fontSize: fontSize,
    onTap: onTap,
  );
}

/// The footswitch that turns a pedal on and off, on a chip that goes with the
/// pedal: under it, or on the lower edge of a small one, or where another row
/// is close under it.
class BoardFootswitchChip extends StatefulWidget {
  /// Creates a [BoardFootswitchChip].
  const new({
    required this.name,
    required this.shortName,
    required this.mote,
    required this.motion,
    this.small = false,
    this.folded = false,
    super.key,
  });

  /// What it says, or null while no footswitch turns the pedal.
  final String? name;

  /// What it says on a small pedal.
  final String? shortName;

  /// The pedal's place.
  final BoardMote mote;

  /// Moves it.
  final BoardMotion motion;

  /// Whether the board has no room under its pedals.
  final bool small;

  /// Whether the pedal is put away in its case.
  final bool folded;

  @override
  State<BoardFootswitchChip> createState() => _BoardFootswitchChipState();
}

class _BoardFootswitchChipState extends State<BoardFootswitchChip> {
  /// What it says, kept while it fades away.
  late String _name = widget.name ?? '';
  late String _short = widget.shortName ?? '';

  @override
  void didUpdateWidget(BoardFootswitchChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _name = widget.name ?? _name;
    _short = widget.shortName ?? _short;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.soundBoardPalette;
    final shown = widget.name != null && !widget.folded;
    return ListenableBuilder(
      listenable: widget.motion,
      builder: (context, child) {
        final mote = widget.mote;
        // The least of a face's picture is under its body.
        final foot = mote.rect.bottom - 18 * mote.scale;
        final small = widget.small || mote.target.scale < 0.42;
        return Positioned(
          left: mote.rect.center.dx - 200,
          top: small ? foot - 20 : math.min(foot + 20, 826),
          width: 400,
          child: IgnorePointer(
            child: Opacity(
              opacity: mote.opacity.clamp(0.0, 1.0),
              child: AnimatedOpacity(
                opacity: shown ? 1 : 0,
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : boardBack,
                curve: boardEase,
                child: ExcludeSemantics(
                  excluding: !shown,
                  child: Center(
                    child: Container(
                      width: small ? null : 172,
                      constraints: const BoxConstraints(maxWidth: 172),
                      height: small ? 40 : 46,
                      padding: EdgeInsets.symmetric(
                        horizontal: small ? 12 : 16,
                      ),
                      decoration: BoxDecoration(
                        color: palette.disc,
                        borderRadius: BorderRadius.circular(23),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        spacing: small ? 6 : 12,
                        children: [
                          BoardGlyphView(
                            glyph: BoardGlyph.footswitch,
                            color: palette.label,
                            size: 26,
                          ),
                          Flexible(
                            child: FitText(
                              small ? _short : _name,
                              style: TextStyle(
                                color: palette.ink,
                                fontSize: 24,
                                height: 1.2,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
