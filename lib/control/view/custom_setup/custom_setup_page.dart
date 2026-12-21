import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/common/board_page_route.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/pedal_binding_key.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/external_pedals/external_pedal_parts.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// Opens the Custom setup page.
Future<void> showCustomSetup(BuildContext context) =>
    Navigator.of(context)
        .push(BoardPageRoute<void>(builder: (_) => const CustomSetupPage()));

/// What a floor pedal's Hold can be in Custom mode.
enum _HoldRule {
  /// Chosen per bank: the track pedals.
  editable,

  /// A system hold that never changes: Clear (Clear all), Undo (Redo).
  fixed,

  /// None, so the press acts on contact: Rec/Play, Stop.
  none,
}

_HoldRule _holdRule(PedalButton button) => switch (button) {
  PedalButton.clear || PedalButton.undo => _HoldRule.fixed,
  _ when PedalBindingKey.isBankKeyed(button) => _HoldRule.editable,
  _ => _HoldRule.none,
};

bool _locked(PedalButton button) => PedalBindingKey.unbindable.contains(button);

/// The floor pedals' names.
String customPedalName(AppLocalizations l10n, PedalButton button) =>
    switch (button) {
      PedalButton.recPlay => l10n.customPedalRecPlay,
      PedalButton.stop => l10n.customPedalStop,
      PedalButton.undo => l10n.customPedalUndo,
      PedalButton.mode => l10n.customPedalMode,
      PedalButton.track1 => l10n.customPedalTrack(1),
      PedalButton.track2 => l10n.customPedalTrack(2),
      PedalButton.track3 => l10n.customPedalTrack(3),
      PedalButton.track4 => l10n.customPedalTrack(4),
      PedalButton.clear => l10n.customPedalClear,
      PedalButton.bank => l10n.customPedalBank,
    };

/// What every floor pedal does in Custom mode, per bank (`CUSTOM / Editor`):
/// the floor as it stands, the pedal picked, and its Press and Hold. Edits
/// are a draft until Save.
class CustomSetupPage extends StatefulWidget {
  /// Creates a [CustomSetupPage].
  const new({super.key});

  /// The rear row, by column of the eight.
  static const Map<int, PedalButton> rear = {
    2: PedalButton.clear,
    3: PedalButton.bank,
  };

  /// The front row, left to right.
  static const List<PedalButton> front = [
    PedalButton.recPlay,
    PedalButton.stop,
    PedalButton.undo,
    PedalButton.mode,
    PedalButton.track1,
    PedalButton.track2,
    PedalButton.track3,
    PedalButton.track4,
  ];

  @override
  State<CustomSetupPage> createState() => _CustomSetupPageState();
}

class _CustomSetupPageState extends State<CustomSetupPage> {
  PedalSetup? _draft;
  int _bank = 0;
  PedalButton _picked = PedalButton.recPlay;
  bool _saving = false;
  String? _error;

  PedalSetup get _setup =>
      _draft ?? context.read<ControlCubit>().state.pedalSetup;

  Future<void> _pick(PedalButton button, SwitchGesture gesture) async {
    final l10n = context.l10n;
    final pair = _setup.customFor(button, bank: _bank);
    final picked = await showControlActionPicker(
      context,
      title: l10n.customPickerTitle(
        customPedalName(l10n, button),
        _bankName(l10n, _bank),
        gesture == SwitchGesture.hold
            ? l10n.customHoldLabel
            : l10n.customPressLabel,
      ),
      current: gesture == SwitchGesture.hold ? pair.hold : pair.press,
      trackNames: context.read<TracksCubit>().state.names,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _error = null;
      _draft = _setup.withCustom(
        button,
        bank: _bank,
        pair: gesture == SwitchGesture.hold
            ? pair.withHold(picked.value)
            : pair.withPress(picked.value),
      );
    });
  }

  Future<void> _save() async {
    final draft = _draft;
    if (draft == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await context.read<ControlCubit>().setPedalSetup(draft);
      if (mounted) Navigator.of(context).pop();
    } on FxReachOverBudget {
      if (mounted) setState(() => _error = context.l10n.fxBindOverBudget);
    } on Object {
      if (mounted) setState(() => _error = context.l10n.pedalSetupSaveFailed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    context.watch<ControlCubit>();
    final setup = _setup;
    final conflict = setup.heldPressConflict;
    final warning =
        _error ??
        (conflict == null
            ? null
            : l10n.pedalHeldPressConflict(
                customPedalName(l10n, conflict.button),
              ));
    return ColoredBox(
      color: StagePalette.band,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BoardHeader(
              title: l10n.customSetupTitle,
              leadingLabel: l10n.extBack,
              onLeading: () => Navigator.of(context).pop(),
              trailing: [
                _BankSwitch(
                  bank: _bank,
                  onBank: (bank) => setState(() => _bank = bank),
                ),
                const SizedBox(width: 18),
                BoardButton(
                  key: const Key('custom_cancel'),
                  label: l10n.extCancel,
                  anchor: AlignmentDirectional.centerEnd,
                  onTap: () => Navigator.of(context).pop(),
                ),
                BoardButton(
                  key: const Key('custom_save'),
                  label: l10n.extSave,
                  primary: true,
                  anchor: AlignmentDirectional.centerEnd,
                  onTap: _saving || conflict != null ? null : _save,
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 14,
                children: [
                  _FloorRow(
                    height: 300,
                    slots: CustomSetupPage.rear,
                    setup: setup,
                    bank: _bank,
                    picked: _picked,
                    light: false,
                    onPick: (button) => setState(() => _picked = button),
                  ),
                  _FloorRow(
                    height: 300,
                    slots: CustomSetupPage.front.asMap(),
                    setup: setup,
                    bank: _bank,
                    picked: _picked,
                    light: true,
                    onPick: (button) => setState(() => _picked = button),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 13),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: _PedalDetail(
                button: _picked,
                bank: _bank,
                pair: setup.customFor(_picked, bank: _bank),
                onPick: (gesture) => _pick(_picked, gesture),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 22, 28, 0),
              child: BoardText(
                warning ?? l10n.customFooter,
                key: const Key('custom_footer'),
                size: 21,
                maxLines: 2,
                color: warning == null
                    ? StagePalette.muted
                    : StagePalette.record,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _bankName(AppLocalizations l10n, int bank) =>
    bank == 0 ? l10n.customBankA : l10n.customBankB;

/// Bank A / Bank B at the header's end.
class _BankSwitch extends StatelessWidget {
  const new({required this.bank, required this.onBank});

  final int bank;
  final ValueChanged<int> onBank;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      height: 68,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: PedalBoardPalette.segment,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final value in [0, 1])
            BoardTappable(
              key: Key('custom_bank_$value'),
              semanticLabel: _bankName(l10n, value),
              selected: value == bank,
              onTap: () => onBank(value),
              builder: (context, pressed) => AnimatedContainer(
                duration: pressed
                    ? Duration.zero
                    : const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                width: 130,
                height: 60,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: value == bank
                      ? (pressed ? StagePalette.buttonInk : StagePalette.ink)
                      : pressed
                      ? StagePalette.buttonPressed
                      : StagePalette.buttonPressed.withValues(alpha: 0),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: BoardText(
                  _bankName(l10n, value),
                  size: 23,
                  weight: FontWeight.w700,
                  color: value == bank ? StagePalette.band : StagePalette.muted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One row of the floor on the eight-column grid.
class _FloorRow extends StatelessWidget {
  const new({
    required this.height,
    required this.slots,
    required this.setup,
    required this.bank,
    required this.picked,
    required this.light,
    required this.onPick,
  });

  final double height;
  final Map<int, PedalButton> slots;
  final PedalSetup setup;
  final int bank;
  final PedalButton picked;
  final bool light;
  final ValueChanged<PedalButton> onPick;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Row(
      spacing: 16,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var column = 0; column < 8; column++)
          Expanded(
            child: switch (slots[column]) {
              final button? => _PedalTile(
                key: Key('custom_pedal_${button.name}'),
                button: button,
                bank: bank,
                pair: setup.customFor(button, bank: bank),
                picked: button == picked,
                light: light,
                onTap: () => onPick(button),
              ),
              null => const SizedBox.shrink(),
            },
          ),
      ],
    ),
  );
}

Color _lightOf(PedalButton button) => switch (button) {
  PedalButton.recPlay => PedalBoardPalette.recPlay,
  PedalButton.stop => PedalBoardPalette.stop,
  PedalButton.undo => PedalBoardPalette.undo,
  PedalButton.track1 => PedalBoardPalette.tracks[0],
  PedalButton.track2 => PedalBoardPalette.tracks[1],
  PedalButton.track3 => PedalBoardPalette.tracks[2],
  PedalButton.track4 => PedalBoardPalette.tracks[3],
  _ => StagePalette.dim,
};

/// What the press of [button] reads as.
String _pressText(
  BuildContext context,
  PedalButton button,
  int bank,
  ControlAction? press,
) {
  final l10n = context.l10n;
  return switch (button) {
    PedalButton.mode => l10n.customExit,
    PedalButton.bank => _bankName(l10n, 1 - bank),
    _ => externalActionLabel(context, press),
  };
}

/// One floor pedal: its light, name, PRESS and HOLD. A locked pedal is
/// dashed, with a lock.
class _PedalTile extends StatelessWidget {
  const new({
    required this.button,
    required this.bank,
    required this.pair,
    required this.picked,
    required this.light,
    required this.onTap,
    super.key,
  });

  final PedalButton button;
  final int bank;
  final ControlGesturePair pair;
  final bool picked;
  final bool light;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locked = _locked(button);
    final rule = _holdRule(button);
    final ink = locked ? StagePalette.muted : StagePalette.ink;
    final hold = pair.hold;
    return BoardTappable(
      semanticLabel: customPedalName(l10n, button),
      selected: picked,
      radius: 14,
      onTap: onTap,
      builder: (context, pressed) {
        final face = AnimatedContainer(
          duration: pressed ? Duration.zero : const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          padding: const EdgeInsets.fromLTRB(20, 20, 18, 18),
          decoration: BoxDecoration(
            color: pressed
                ? StagePalette.buttonPressed
                : picked
                ? PedalBoardPalette.pedalPicked
                : PedalBoardPalette.pedal,
            borderRadius: BorderRadius.circular(14),
            border: locked
                ? null
                : Border.all(
                    color: picked ? StagePalette.ink : StagePalette.edge,
                    width: picked ? 3 : 2,
                  ),
            boxShadow: picked
                ? const [
                    BoxShadow(
                      color: PedalBoardPalette.pedalPickedGlow,
                      spreadRadius: 4,
                    ),
                  ]
                : null,
          ),
          // The tile keeps the board's height; words longer than it runs
          // are cut at its foot rather than pushing the floor apart.
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.topLeft,
              maxHeight: double.infinity,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (light && !locked) ...[
                    Container(
                      width: 36,
                      height: 7,
                      decoration: BoxDecoration(
                        color: _lightOf(button),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(height: 18),
                  ] else if (light)
                    const SizedBox(height: 25)
                  else
                    const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(
                        child: BoardText(
                          customPedalName(l10n, button),
                          size: 28,
                          weight: FontWeight.w800,
                          color: ink,
                        ),
                      ),
                      if (locked)
                        const Icon(
                          Icons.lock_outline_rounded,
                          color: StagePalette.muted,
                          size: 24,
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  BoardCapsTag(l10n.extPressTag),
                  const SizedBox(height: 2),
                  BoardText(
                    _pressText(context, button, bank, pair.press),
                    size: 26,
                    weight: FontWeight.w700,
                    maxLines: 2,
                    color: locked || (pair.press == null)
                        ? StagePalette.muted
                        : StagePalette.ink,
                  ),
                  if (rule != _HoldRule.none && !locked) ...[
                    const SizedBox(height: 10),
                    BoardCapsTag(l10n.extHoldTag),
                    const SizedBox(height: 2),
                    BoardText(
                      rule == _HoldRule.fixed
                          ? l10n.customFixed(externalActionLabel(context, hold))
                          : externalActionLabel(context, hold),
                      size: 26,
                      weight: FontWeight.w700,
                      maxLines: 3,
                      color: rule == _HoldRule.fixed || hold == null
                          ? StagePalette.muted
                          : StagePalette.ink,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
        return locked
            ? CustomPaint(painter: const _DashedTileEdge(), child: face)
            : face;
      },
    );
  }
}

/// A locked pedal's 2 px dashed edge, radius 14.
class _DashedTileEdge extends CustomPainter {
  const new();

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(1),
          const Radius.circular(14),
        ),
      );
    final paint = Paint()
      ..color = PedalBoardPalette.pedalLockedEdge
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 11) {
        canvas.drawPath(metric.extractPath(d, d + 6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedTileEdge oldDelegate) => false;
}

/// The picked pedal: its name and bank, and its Press and Hold fields.
class _PedalDetail extends StatelessWidget {
  const new({
    required this.button,
    required this.bank,
    required this.pair,
    required this.onPick,
  });

  final PedalButton button;
  final int bank;
  final ControlGesturePair pair;
  final ValueChanged<SwitchGesture> onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locked = _locked(button);
    final rule = _holdRule(button);
    final name = customPedalName(l10n, button);
    return Container(
      height: 214,
      padding: const EdgeInsets.fromLTRB(26, 22, 26, 24),
      decoration: BoxDecoration(
        color: StagePalette.detail,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: StagePalette.detailEdge, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              BoardText(
                PedalBindingKey.isBankKeyed(button)
                    ? l10n.customDetailTitle(name, _bankName(l10n, bank))
                    : name,
                key: const Key('custom_detail_title'),
                size: 32,
                weight: FontWeight.w800,
              ),
              const SizedBox(width: 18),
              Flexible(
                child: BoardText(
                  locked
                      ? l10n.customDetailHelpLocked
                      : rule == _HoldRule.editable
                      ? l10n.customDetailHelp
                      : l10n.customDetailHelpPress,
                  size: 21,
                  color: StagePalette.muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                Expanded(
                  child: _DetailField(
                    key: const Key('custom_detail_press'),
                    tag: l10n.extPressTag,
                    value: _pressText(context, button, bank, pair.press),
                    sub: l10n.customPressSub,
                    muted: locked || pair.press == null,
                    onTap: locked ? null : () => onPick(SwitchGesture.press),
                  ),
                ),
                Expanded(
                  child: _DetailField(
                    key: const Key('custom_detail_hold'),
                    tag: l10n.extHoldTag,
                    value: rule == _HoldRule.fixed
                        ? l10n.customFixed(
                            externalActionLabel(context, pair.hold),
                          )
                        : externalActionLabel(
                            context,
                            rule == _HoldRule.editable ? pair.hold : null,
                          ),
                    sub: switch (rule) {
                      _ when locked => l10n.customHoldNoneSub,
                      _HoldRule.editable => l10n.customHoldSub,
                      _HoldRule.fixed => l10n.customHoldFixedSub,
                      _HoldRule.none => l10n.customHoldNoneSub,
                    },
                    muted:
                        rule != _HoldRule.editable ||
                        locked ||
                        pair.hold == null,
                    onTap: rule == _HoldRule.editable && !locked
                        ? () => onPick(SwitchGesture.hold)
                        : null,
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

class _DetailField extends StatelessWidget {
  const new({
    required this.tag,
    required this.value,
    required this.sub,
    required this.muted,
    required this.onTap,
    super.key,
  });

  final String tag;
  final String value;
  final String sub;
  final bool muted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: '$tag, $value',
    radius: 14,
    onTap: onTap,
    builder: (context, pressed) => AnimatedContainer(
      duration: boardPressEase(pressed),
      curve: Curves.easeOut,
      padding: const EdgeInsets.fromLTRB(20, 8, 18, 8),
      decoration: BoxDecoration(
        color: pressed ? StagePalette.buttonPressed : StagePalette.detail,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: pressed ? StagePalette.edgePressed : StagePalette.edge,
          width: 2,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                BoardCapsTag(tag),
                const SizedBox(height: 2),
                BoardText(
                  value,
                  size: 29,
                  weight: FontWeight.w800,
                  color: muted ? StagePalette.muted : StagePalette.ink,
                ),
                const SizedBox(height: 4),
                BoardText(sub, size: 19, color: StagePalette.muted),
              ],
            ),
          ),
          if (onTap != null)
            const BoardGlyphView(
              glyph: BoardGlyph.chevron,
              color: StagePalette.muted,
              size: 26,
            ),
        ],
      ),
    ),
  );
}
