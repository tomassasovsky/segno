import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/leave_guard.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/pedal_binding.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/external_pedals/external_pedal_parts.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/theme.dart';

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
/// are a draft until Save, which writes the Custom assignments alone:
/// whatever else of the pedal setup another page holds or has saved is left
/// as it is.
///
/// While the page is open a press on the floor picks that pedal here and
/// blinks its light; it runs nothing (`CUSTOM / Learn`).
class CustomSetupPage extends StatefulWidget {
  /// Creates a [CustomSetupPage].
  const new({
    this.button = PedalButton.recPlay,
    this.bank = 0,
    this.custom,
    this.onSaved,
    super.key,
  });

  /// The pedal picked when the page opens.
  final PedalButton button;

  /// The bank shown when the page opens.
  final int bank;

  /// The assignments to start from in place of the saved ones: the Pedals
  /// page's, when it has a Clear or a default waiting for its Save.
  final Map<PedalBindingKey, ControlGesturePair>? custom;

  /// Told once the assignments are saved.
  final VoidCallback? onSaved;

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
  /// The assignments as edited, or null while nothing is.
  late Map<PedalBindingKey, ControlGesturePair>? _draft = widget.custom;
  late int _bank = widget.bank;
  late PedalButton _picked = widget.button;

  /// Whether [_picked] was picked by pressing it on the floor.
  bool _fromFloor = false;
  bool _saving = false;
  String? _error;

  /// Kept so [dispose] can give the floor back.
  late final ControlCubit _control;

  PedalSetup get _setup => _control.state.pedalSetup.copyWith(custom: _draft);

  /// Whether anything was assigned here since the page opened. What it was
  /// opened with is the Pedals page's to save.
  bool get _changed =>
      _setup != _control.state.pedalSetup.copyWith(custom: widget.custom);

  @override
  void initState() {
    super.initState();
    _control = context.read<ControlCubit>()
      ..beginFloorPick(owner: this, onPick: _pickFromFloor);
  }

  @override
  void dispose() {
    _control.endFloorPick(this);
    super.dispose();
  }

  void _pickFromFloor(PedalButton button) {
    // The action chooser is over the page: the pedal it is choosing for
    // stays picked.
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    setState(() {
      _picked = button;
      _fromFloor = true;
    });
    _control.showFloorPick(button);
  }

  void _pickOnScreen(PedalButton button) {
    setState(() {
      _picked = button;
      _fromFloor = false;
    });
    _control.showFloorPick(null);
  }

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
      _draft = _setup
          .withCustom(
            button,
            bank: _bank,
            pair: gesture == SwitchGesture.hold
                ? pair.withHold(picked.value)
                : pair.withPress(picked.value),
          )
          .custom;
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
      await _control.changePedalSetup(
        (current) => current.copyWith(custom: draft),
      );
      widget.onSaved?.call();
      if (mounted) Navigator.of(context).pop();
    } on Object {
      if (mounted) setState(() => _error = context.l10n.pedalSetupSaveFailed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final live = context.watch<ControlCubit>().state;
    final setup = _setup;
    final conflict = setup.heldPressConflict;
    final warning =
        _error ??
        (conflict == null
            ? live.pedalSetupUnavailable
                  ? l10n.pedalSetupUnavailable
                  : null
            : l10n.pedalHeldPressConflict(
                customPedalName(l10n, conflict.button),
              ));
    return LeaveGuard(
      changed: _changed,
      busy: _saving,
      canSave: conflict == null,
      onSave: () => unawaited(_save()),
      child: ColoredBox(
        color: context.stagePalette.band,
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BoardHeader(
                title: _fromFloor
                    ? l10n.customPickedTitle
                    : l10n.customSetupTitle,
                leadingLabel: l10n.extBack,
                onLeading: () => Navigator.of(context).maybePop(),
                trailing: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 12,
                    children: [
                      _BankSwitch(
                        bank: _bank,
                        onBank: (bank) => setState(() => _bank = bank),
                      ),
                      const SizedBox(width: 24),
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
                      fromFloor: _fromFloor,
                      onPick: _pickOnScreen,
                    ),
                    _FloorRow(
                      height: 300,
                      slots: CustomSetupPage.front.asMap(),
                      setup: setup,
                      bank: _bank,
                      picked: _picked,
                      light: true,
                      fromFloor: _fromFloor,
                      onPick: _pickOnScreen,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: _PedalDetail(
                  button: _picked,
                  bank: _bank,
                  pair: setup.customFor(_picked, bank: _bank),
                  fromFloor: _fromFloor,
                  onPick: (gesture) => _pick(_picked, gesture),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 14, 28, 0),
                child: BoardText(
                  warning ??
                      (_fromFloor
                          ? l10n.customPickedFooter
                          : l10n.customFooter),
                  key: const Key('custom_footer'),
                  size: 20,
                  maxLines: 2,
                  color: warning == null
                      ? context.stagePalette.muted
                      : context.stagePalette.record,
                ),
              ),
            ],
          ),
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
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: context.pedalBoardPalette.segment,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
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
                height: 56,
                padding: const EdgeInsets.symmetric(horizontal: 26),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: value == bank
                      ? (pressed
                            ? context.stagePalette.buttonInk
                            : context.stagePalette.ink)
                      : pressed
                      ? context.stagePalette.buttonPressed
                      : context.stagePalette.buttonPressed.withValues(alpha: 0),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: BoardText(
                  _bankName(l10n, value),
                  size: 22,
                  weight: value == bank ? FontWeight.w800 : FontWeight.w600,
                  color: value == bank
                      ? context.stagePalette.band
                      : context.stagePalette.muted,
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
    required this.fromFloor,
    required this.onPick,
  });

  final double height;
  final Map<int, PedalButton> slots;
  final PedalSetup setup;
  final int bank;
  final PedalButton picked;
  final bool light;
  final bool fromFloor;
  final ValueChanged<PedalButton> onPick;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Row(
      spacing: 14,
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
                glow: fromFloor && button == picked,
                onTap: () => onPick(button),
              ),
              null => const SizedBox.shrink(),
            },
          ),
      ],
    ),
  );
}

Color _lightOf(BuildContext context, PedalButton button) => switch (button) {
  PedalButton.recPlay => context.pedalBoardPalette.recPlay,
  PedalButton.stop => context.pedalBoardPalette.stop,
  PedalButton.undo => context.pedalBoardPalette.undo,
  PedalButton.track1 => context.pedalBoardPalette.tracks[0],
  PedalButton.track2 => context.pedalBoardPalette.tracks[1],
  PedalButton.track3 => context.pedalBoardPalette.tracks[2],
  PedalButton.track4 => context.pedalBoardPalette.tracks[3],
  _ => context.stagePalette.dim,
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
    required this.glow,
    required this.onTap,
    super.key,
  });

  final PedalButton button;
  final int bank;
  final ControlGesturePair pair;
  final bool picked;
  final bool light;

  /// Whether the light glows: the pedal was picked by pressing it.
  final bool glow;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locked = _locked(button);
    final ink = locked ? context.stagePalette.muted : context.stagePalette.ink;
    final hold = pair.hold;
    return BoardTappable(
      semanticLabel: customPedalName(l10n, button),
      selected: picked,
      radius: 16,
      onTap: onTap,
      builder: (context, pressed) {
        final face = AnimatedContainer(
          duration: pressed ? Duration.zero : const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          padding: EdgeInsets.all(locked ? 22 : 20),
          decoration: BoxDecoration(
            color: pressed
                ? context.stagePalette.buttonPressed
                : picked
                ? context.pedalBoardPalette.pedalPicked
                : locked
                ? context.stagePalette.well
                : context.pedalBoardPalette.pedal,
            borderRadius: BorderRadius.circular(16),
            border: locked
                ? null
                : Border.all(
                    color: picked
                        ? context.stagePalette.ink
                        : context.stagePalette.edge,
                    width: picked ? 3 : 2,
                  ),
            boxShadow: picked
                ? [
                    BoxShadow(
                      color: context.pedalBoardPalette.pedalPickedGlow,
                      spreadRadius: 4,
                    ),
                  ]
                : null,
          ),
          // The tile keeps the board's height; words longer than it runs
          // are cut at its foot rather than pushing the floor apart. The
          // light's glow is free of the other edges.
          child: ClipRect(
            clipper: const _FootClipper(),
            child: OverflowBox(
              alignment: Alignment.topLeft,
              maxHeight: double.infinity,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 34,
                    height: 8,
                    decoration: light && !locked
                        ? BoxDecoration(
                            color: _lightOf(context, button),
                            borderRadius: BorderRadius.circular(4),
                            boxShadow: glow
                                ? [
                                    BoxShadow(
                                      color: _lightOf(context, button),
                                      blurRadius: 14,
                                    ),
                                  ]
                                : null,
                          )
                        : null,
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: BoardText(
                          customPedalName(l10n, button),
                          size: 26,
                          weight: FontWeight.w700,
                          color: ink,
                        ),
                      ),
                      if (locked)
                        Icon(
                          LucideIcons.lock,
                          color: context.stagePalette.dim,
                          size: 24,
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  BoardCapsTag(l10n.extPressTag),
                  const SizedBox(height: 2),
                  BoardText(
                    _pressText(context, button, bank, pair.press),
                    size: 25,
                    weight: FontWeight.w600,
                    height: 1.2,
                    maxLines: 2,
                    color: locked
                        ? context.stagePalette.muted
                        : pair.press == null
                        ? context.pedalBoardPalette.faint
                        : context.stagePalette.ink,
                  ),
                  // The board draws no Hold on Rec/Play and Stop; one that
                  // is set shows, since it runs.
                  if (!locked &&
                      (hold != null || kTrackSwitches.contains(button))) ...[
                    const SizedBox(height: 16),
                    BoardCapsTag(l10n.extHoldTag),
                    const SizedBox(height: 2),
                    BoardText(
                      externalActionLabel(context, hold),
                      size: 23,
                      weight: FontWeight.w600,
                      height: 1.2,
                      maxLines: 3,
                      color: hold == null
                          ? context.pedalBoardPalette.faint
                          : context.stagePalette.ink,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
        return locked
            ? CustomPaint(
                foregroundPainter: _DashedTileEdge(
                  pedalBoardPalette: context.pedalBoardPalette,
                ),
                child: face,
              )
            : face;
      },
    );
  }
}

/// A locked pedal's 2 px dashed edge, radius 16.
class _DashedTileEdge extends CustomPainter {
  const new({required this.pedalBoardPalette});

  final PedalBoardPalette pedalBoardPalette;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(1),
          const Radius.circular(15),
        ),
      );
    final paint = Paint()
      ..color = pedalBoardPalette.pedalLockedEdge
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 11) {
        canvas.drawPath(metric.extractPath(d, d + 6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedTileEdge oldDelegate) =>
      oldDelegate.pedalBoardPalette != pedalBoardPalette;
}

/// The picked pedal: its name and bank, and its Press and Hold fields.
class _PedalDetail extends StatelessWidget {
  const new({
    required this.button,
    required this.bank,
    required this.pair,
    required this.fromFloor,
    required this.onPick,
  });

  final PedalButton button;
  final int bank;
  final ControlGesturePair pair;

  /// Whether the pedal was picked by pressing it.
  final bool fromFloor;
  final ValueChanged<SwitchGesture> onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locked = _locked(button);
    final name = customPedalName(l10n, button);
    return Container(
      height: 216,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
      decoration: BoxDecoration(
        color: context.stagePalette.detail,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: context.stagePalette.detailEdge, width: 2),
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
                size: 30,
                weight: FontWeight.w700,
              ),
              const SizedBox(width: 16),
              Flexible(
                child: BoardText(
                  fromFloor
                      ? l10n.customDetailHelpPicked
                      : locked
                      ? l10n.customDetailHelpLocked
                      : l10n.customDetailHelp,
                  size: 20,
                  color: context.stagePalette.muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 14,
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
                    value: externalActionLabel(
                      context,
                      locked ? null : pair.hold,
                    ),
                    sub: locked ? l10n.customHoldNoneSub : l10n.customHoldSub,
                    muted: locked || pair.hold == null,
                    onTap: locked ? null : () => onPick(SwitchGesture.hold),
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
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: pressed
            ? context.stagePalette.buttonPressed
            : context.stagePalette.sheet,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: pressed
              ? context.stagePalette.edgePressed
              : context.stagePalette.edge,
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
                const SizedBox(height: 4),
                BoardText(
                  value,
                  size: 28,
                  weight: FontWeight.w700,
                  color: muted
                      ? context.pedalBoardPalette.faint
                      : context.stagePalette.ink,
                ),
                const SizedBox(height: 4),
                BoardText(sub, size: 18, color: context.stagePalette.muted),
              ],
            ),
          ),
          if (onTap != null)
            BoardGlyphView(
              glyph: BoardGlyph.chevron,
              color: context.stagePalette.dim,
              size: 26,
            ),
        ],
      ),
    ),
  );
}

/// Cuts at the bottom edge alone.
class _FootClipper extends CustomClipper<Rect> {
  const new();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-size.width, -size.height, size.width * 2, size.height);

  @override
  bool shouldReclip(_FootClipper oldClipper) => false;
}
