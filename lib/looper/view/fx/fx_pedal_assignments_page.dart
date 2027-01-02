import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

/// Pedals in FX mode (SEG-233, `FxPedals`): what each footswitch turns on
/// or off while the pedal is in FX mode.
///
/// Two cards side by side. The front row holds the four track switches of
/// the bank the plate is on; the rear row holds Clear, the one rear switch
/// a binding can hold. A tap on a row opens the list of effects to choose
/// from; a tap on the effect a switch already holds clears it.
class FxPedalAssignmentsPage extends StatefulWidget {
  /// Creates a [FxPedalAssignmentsPage].
  const new({super.key});

  @override
  State<FxPedalAssignmentsPage> createState() => _FxPedalAssignmentsPageState();
}

/// The rear switches that can hold an FX binding.
const List<PedalButton> _rearSwitches = [PedalButton.clear];

class _FxPedalAssignmentsPageState extends State<FxPedalAssignmentsPage>
    with SingleTickerProviderStateMixin {
  /// The switch whose effect is being chosen, kept through the sheet's
  /// closing motion.
  PedalButton? _picking;

  /// The bank the open sheet edits, pinned when it opened: a Bank stomp
  /// meanwhile must not move the edit to the other bank's switch.
  int _pickingBank = 0;

  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 120),
  );

  late final CurvedAnimation _eased = CurvedAnimation(
    parent: _motion,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeOut.flipped,
  );

  late final ControlCubit _control;

  @override
  void initState() {
    super.initState();
    _control = context.read<ControlCubit>()..beginFxAssigning();
  }

  void _open(PedalButton button) {
    setState(() {
      _picking = button;
      _pickingBank = context.read<ControlCubit>().state.activeBank;
    });
    _motion.forward();
  }

  void _close() {
    unawaited(
      _motion.reverse().then((_) {
        if (mounted && _motion.isDismissed) setState(() => _picking = null);
      }),
    );
  }

  @override
  void dispose() {
    _control.endFxAssigning();
    _eased.dispose();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bank = context.select<ControlCubit, int>((c) => c.state.activeBank);
    final picking = _picking;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            picking == null ? Navigator.of(context).maybePop() : _close(),
      },
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        // A page of its own route: the Material gives its text the theme's
        // typeface.
        child: Material(
          key: const Key('fx_pedal_assignments_body'),
          color: context.stagePalette.band,
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PedalsBand(onBack: () => Navigator.of(context).maybePop()),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 12,
                        children: [
                          Expanded(
                            child: _PedalCard(
                              key: const Key('fx_pedals_front'),
                              title: l10n.fxPedalsFront,
                              note: l10n.fxPedalsFrontNote,
                              buttons: kTrackSwitches,
                              bank: bank,
                              onPick: _open,
                            ),
                          ),
                          Expanded(
                            child: _PedalCard(
                              key: const Key('fx_pedals_rear'),
                              title: l10n.fxPedalsRear,
                              note: l10n.fxPedalsRearNote,
                              buttons: _rearSwitches,
                              bank: bank,
                              onPick: _open,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              if (picking != null)
                _TargetSheetLayer(
                  key: const Key('pedal_assign_slot'),
                  button: picking,
                  bank: _pickingBank,
                  motion: _eased,
                  reduced: MediaQuery.disableAnimationsOf(context),
                  onClose: _close,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The 112-high band: back, and the page's name.
class _PedalsBand extends StatelessWidget {
  const new({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      height: 112,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.stagePalette.bandRule, width: 2),
        ),
      ),
      child: Row(
        spacing: 12,
        children: [
          Transform.translate(
            offset: const Offset(-12, 0),
            child: StageTap(
              key: const Key('fx_pedals_back'),
              semanticLabel: l10n.fxPedalsBack,
              borderRadius: 14,
              onTap: onBack,
              child: SizedBox.square(
                dimension: 64,
                child: Center(
                  child: StageGlyphView(
                    glyph: StageGlyph.back,
                    color: context.stagePalette.ink,
                    size: 32,
                    stroke: 2.6,
                  ),
                ),
              ),
            ),
          ),
          AppText(
            l10n.fxPedalsTitle,
            style: TextStyle(
              color: context.stagePalette.ink,
              fontSize: 36,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

/// One row of switches: its name, what it does, and a row per switch.
class _PedalCard extends StatelessWidget {
  const new({
    required this.title,
    required this.note,
    required this.buttons,
    required this.bank,
    required this.onPick,
    super.key,
  });

  final String title;
  final String note;
  final List<PedalButton> buttons;
  final int bank;
  final ValueChanged<PedalButton> onPick;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
    decoration: BoxDecoration(
      color: context.stagePalette.well,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: context.stagePalette.rowEdge, width: 2),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            AppText(
              title,
              style: TextStyle(
                color: context.stagePalette.ink,
                fontSize: 26,
                fontWeight: FontWeight.w700,
              ),
            ),
            AppText(
              note,
              style: TextStyle(
                color: context.stagePalette.muted,
                fontSize: 19,
                height: 1.3,
              ),
            ),
          ],
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, button) in buttons.indexed)
              _PedalRow(
                key: Key('pedal_switch_${button.name}'),
                button: button,
                bank: bank,
                last: i == buttons.length - 1,
                onTap: () => onPick(button),
              ),
          ],
        ),
      ],
    ),
  );
}

/// The binding [button] holds in [bank], or null.
PedalBinding? _bindingOf(ControlState state, PedalButton button, int bank) {
  final key = PedalBindingKey(
    button: button,
    bank: PedalBindingKey.isBankKeyed(button) ? bank : null,
  );
  return state.bindings.bindings.where((b) => b.key == key).firstOrNull;
}

/// What a target is called on its own: the effect's or the rack's name.
String _targetName(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  FxBindingTarget target,
) => switch (target) {
  final FxSlotTarget slot =>
    fxSlotName(l10n, rig, slot) ?? bindingTargetLabel(l10n, trackNames, slot),
  final FxRackTarget rack =>
    fxRackName(rig, rack) ?? bindingTargetLabel(l10n, trackNames, rack),
  FxChainTarget() => bindingTargetLabel(l10n, trackNames, target),
};

/// Where a target sits, and for a rack that it is the whole sound.
String _targetWhere(
  AppLocalizations l10n,
  List<String> trackNames,
  FxBindingTarget target,
) {
  final stage = fxStageLabel(l10n, trackNames, target.address);
  return target is FxRackTarget ? '$stage · ${l10n.fxPedalsWholeSound}' : stage;
}

/// One switch: its name, the effect it holds and where, and a chevron.
class _PedalRow extends StatelessWidget {
  const new({
    required this.button,
    required this.bank,
    required this.last,
    required this.onTap,
    super.key,
  });

  final PedalButton button;
  final int bank;
  final bool last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ControlCubit>().state;
    final trackNames = context.watch<TracksCubit>().state.names;
    final rig = state.rig;
    final target = _bindingOf(state, button, bank)?.decodeTarget();
    final missing = target != null && !rig.bindingResolves(target);
    final name = pedalSwitchLegend(l10n, button, bank);
    final value = switch (target) {
      null => l10n.editPanelNothing,
      _ when missing => l10n.controlTargetMissing,
      _ => _targetName(l10n, trackNames, rig, target),
    };
    return StageTap(
      row: true,
      borderRadius: 8,
      semanticLabel: '$name, $value',
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 84),
        decoration: BoxDecoration(
          border: last
              ? null
              : Border(
                  bottom: BorderSide(
                    color: context.stagePalette.rowEdge,
                    width: 2,
                  ),
                ),
        ),
        child: Row(
          spacing: 20,
          children: [
            SizedBox(
              width: 190,
              child: Align(
                alignment: Alignment.centerLeft,
                child: _SwitchChip(label: name),
              ),
            ),
            Expanded(
              child: target == null || missing
                  ? AppText(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: missing
                            ? context.stagePalette.amber
                            : context.stagePalette.faintText,
                        fontSize: 24,
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      spacing: 2,
                      children: [
                        AppText(
                          value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.stagePalette.ink,
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        AppText(
                          _targetWhere(l10n, trackNames, target),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.stagePalette.muted,
                            fontSize: 19,
                          ),
                        ),
                      ],
                    ),
            ),
            StageGlyphView(
              glyph: StageGlyph.chevron,
              color: context.stagePalette.dim,
              size: 26,
              stroke: 2.6,
            ),
          ],
        ),
      ),
    );
  }
}

/// A switch's name on its grey plate (`TRACK 1`, `CLEAR`).
class _SwitchChip extends StatelessWidget {
  const new({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    decoration: BoxDecoration(
      color: context.stagePalette.toast,
      borderRadius: BorderRadius.circular(8),
    ),
    child: AppText(
      label,
      maxLines: 1,
      style: TextStyle(
        color: context.stagePalette.ink,
        fontSize: 18,
        fontWeight: FontWeight.w800,
        letterSpacing: 1,
      ),
    ),
  );
}

/// The scrim and the sheet that chooses a switch's effect. It fades in and
/// rises 24 px (160 ms) and goes the same way (120 ms); with reduced motion
/// it only fades.
class _TargetSheetLayer extends StatelessWidget {
  const new({
    required this.button,
    required this.bank,
    required this.motion,
    required this.reduced,
    required this.onClose,
    super.key,
  });

  final PedalButton button;
  final int bank;
  final Animation<double> motion;
  final bool reduced;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            key: const Key('pedal_assign_scrim'),
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
            child: FadeTransition(
              opacity: motion,
              child: ColoredBox(color: context.stagePalette.sheetScrim),
            ),
          ),
        ),
        Center(
          child: AnimatedBuilder(
            animation: motion,
            builder: (context, child) => Opacity(
              opacity: motion.value,
              child: reduced
                  ? child
                  : Transform.translate(
                      offset: Offset(0, 24 * (1 - motion.value)),
                      child: child,
                    ),
            ),
            child: _TargetSheet(button: button, bank: bank, onDone: onClose),
          ),
        ),
      ],
    ),
  );
}

/// The effects a switch can turn on and off, in signal order, the one it
/// holds checked. It keeps one size whatever it lists.
class _TargetSheet extends StatelessWidget {
  const new({required this.button, required this.bank, required this.onDone});

  final PedalButton button;
  final int bank;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<ControlCubit>();
    final state = context.watch<ControlCubit>().state;
    final key = PedalBindingKey(
      button: button,
      bank: PedalBindingKey.isBankKeyed(button) ? bank : null,
    );
    final binding = _bindingOf(state, button, bank);
    final current = binding?.decodeTarget();

    // A binding whose effects would not fit the budget is refused, and the
    // notice says why (#1723).
    Future<void> write(
      PedalBindingSet Function(PedalBindingSet current) change,
    ) async {
      try {
        await cubit.changeGlobalBindings(change);
      } on FxReachOverBudget {
        if (!context.mounted) return;
        context.read<NoticesCubit>().show(
          Notice(
            id: AppNoticeId.fxBindOverBudget,
            tone: NoticeTone.warning,
            title: (l10n) => l10n.fxBindOverBudget,
          ),
        );
      } on Object {
        if (context.mounted) showStorageFailed(context, AppNoticeId.fx);
      }
    }

    final targets = state.rig.bindingTargets;
    return Container(
      key: const Key('pedal_assign_sheet'),
      width: 920,
      height: 760,
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
      decoration: BoxDecoration(
        color: context.stagePalette.sheet,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.stagePalette.sheetEdge, width: 2),
        boxShadow: [
          BoxShadow(
            color: context.stagePalette.panelShadow,
            blurRadius: 60,
            offset: const Offset(0, 24),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          Row(
            spacing: 16,
            children: [
              _SwitchChip(label: pedalSwitchLegend(l10n, button, bank)),
              Expanded(
                child: AppText(
                  l10n.fxPedalsFrontNote,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.stagePalette.muted,
                    fontSize: 19,
                  ),
                ),
              ),
              StageTap(
                key: const Key('pedal_assign_done'),
                borderRadius: 12,
                onTap: onDone,
                child: Container(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.stagePalette.ink,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: AppText(
                    l10n.done,
                    style: TextStyle(
                      color: context.stagePalette.band,
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.stagePalette.well,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: context.stagePalette.rowEdge,
                  width: 2,
                ),
              ),
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                children: [
                  _TargetRow(
                    key: const Key('pedal_target_none'),
                    title: l10n.editPanelNothing,
                    where: null,
                    indented: false,
                    chosen: current == null,
                    last: targets.isEmpty,
                    onTap: () =>
                        unawaited(write((current) => current.without(key))),
                  ),
                  for (final (i, target) in targets.indexed)
                    _ListedTarget(
                      key: Key('pedal_target_${target.canonicalString()}'),
                      target: target,
                      chosen: target == current,
                      last: i == targets.length - 1,
                      onTap: () => unawaited(
                        write(
                          // Tapping what the switch already holds clears it.
                          (bindings) => target == current
                              ? bindings.without(key)
                              : bindings.withBinding(
                                  binding?.copyWith(
                                        target: target.canonicalString(),
                                      ) ??
                                      PedalBinding(
                                        key: key,
                                        target: target.canonicalString(),
                                      ),
                                ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A target in the sheet, named as the rows name it.
class _ListedTarget extends StatelessWidget {
  const new({
    required this.target,
    required this.chosen,
    required this.last,
    required this.onTap,
    super.key,
  });

  final FxBindingTarget target;
  final bool chosen;
  final bool last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rig = context.read<ControlCubit>().state.rig;
    final trackNames = context.watch<TracksCubit>().state.names;
    return _TargetRow(
      title: _targetName(l10n, trackNames, rig, target),
      where: _targetWhere(l10n, trackNames, target),
      indented: target is FxSlotTarget,
      chosen: chosen,
      last: last,
      onTap: onTap,
    );
  }
}

/// One row of the sheet: a name, where it sits, and a check when chosen.
class _TargetRow extends StatelessWidget {
  const new({
    required this.title,
    required this.where,
    required this.indented,
    required this.chosen,
    required this.last,
    required this.onTap,
    super.key,
  });

  final String title;
  final String? where;

  /// Whether this is one effect inside a rack or chain listed above it.
  final bool indented;
  final bool chosen;
  final bool last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final where = this.where;
    return StageTap(
      row: true,
      borderRadius: 8,
      selected: chosen,
      semanticLabel: where == null ? title : '$title, $where',
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 72),
        padding: EdgeInsets.only(left: indented ? 28 : 0),
        decoration: BoxDecoration(
          border: last
              ? null
              : Border(
                  bottom: BorderSide(
                    color: context.stagePalette.rowEdge,
                    width: 2,
                  ),
                ),
        ),
        child: Row(
          spacing: 16,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                spacing: 2,
                children: [
                  AppText(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: indented
                          ? context.stagePalette.soft
                          : context.stagePalette.ink,
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (where != null)
                    AppText(
                      where,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.stagePalette.muted,
                        fontSize: 19,
                      ),
                    ),
                ],
              ),
            ),
            // The check is always laid out, so choosing does not move text.
            AnimatedOpacity(
              opacity: chosen ? 1 : 0,
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
              child: StageGlyphView(
                key: const Key('pedal_target_current_mark'),
                glyph: StageGlyph.tick,
                color: context.stagePalette.sky,
                size: 28,
                stroke: 2.8,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
