import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_editor_controls.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/fx_block_options.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/fx_art_view.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/sound/sound_kit.dart';
import 'package:segno/theme/theme.dart';

/// The Effects tab of the edit panel (SEG-233, `PanelFx`, `FxInput`,
/// `FxMove`, `FxOptions`): the chain as blocks, the selected block's
/// settings as tiles beside its picture, and the encoder strip.
///
/// A tap selects a block, and a tap on the selected block opens its
/// options. Holding a block lifts it; dragging it and letting go puts it
/// there. A tap on a tile gives it the encoder: a turn changes it, a push
/// switches the selected effect on or off.
class FxChainEditor extends StatefulWidget {
  /// Creates an [FxChainEditor].
  const new({required this.destination, super.key});

  /// The chain edited.
  final FxDestination destination;

  @override
  State<FxChainEditor> createState() => _FxChainEditorState();
}

/// One block's place in the chain row.
typedef _Place = ({double x, double width});

/// A rack's name over its modules.
typedef _RackHead = ({String name, double x, double width});

/// The block being moved: its unit, where the finger has taken it, and the
/// place it would land.
typedef _Move = ({String unit, double dx, int target});

class _FxChainEditorState extends State<FxChainEditor> {
  static const double _single = 250;
  static const double _module = 220;
  static const double _gap = 12;
  static const double _blockHeight = 96;

  /// The selected block's slot.
  String? _selected;

  /// The tile the encoder turns.
  int _focused = 0;

  bool _options = false;

  _Move? _move;

  final FocusNode _focus = FocusNode(debugLabel: 'edit panel effects');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  FxAddress get _address => widget.destination.address!;

  /// The selected entry in [chain]: the one chosen, else the first.
  TrackEffect? _entryIn(List<TrackEffect> chain) =>
      chain.where((fx) => fx.slotId == _selected).firstOrNull ??
      chain.firstOrNull;

  /// A tap on the selected block opens its options; on another, selects it.
  void _select(TrackEffect entry) {
    final current = _entryIn(readFxChain(context, _address));
    if (current?.slotId == entry.slotId) {
      setState(() => _options = true);
      return;
    }
    setState(() {
      _selected = entry.slotId;
      _focused = 0;
      _options = false;
    });
  }

  // ---- the encoder --------------------------------------------------------

  /// The selected effect's tiles: each control's parameter index.
  static List<int> _params(TrackEffect? entry) =>
      entry is BuiltInEffect ? fxEditorControls(entry).params : const [];

  void _turn(int delta) {
    final entry = _entryIn(readFxChain(context, _address));
    final params = _params(entry);
    if (entry is! BuiltInEffect || params.isEmpty) return;
    final index = params[_focused.clamp(0, params.length - 1)];
    final param = fxEntryParam(entry, index);
    final step = param.isStepped ? 1 / (param.steps - 1) : 0.01;
    _setShown(entry, index, fxEntryShownSetting(entry, index) + delta * step);
  }

  void _setShown(BuiltInEffect entry, int index, double shown) {
    final slot = entry.slotId;
    if (slot == null) return;
    final result = context.read<FxCubit>().setParameter(
      _address,
      slot,
      index,
      fxEntryKindSetting(entry, index, shown.clamp(0.0, 1.0)),
    );
    notifyFxEditResult(context, result);
  }

  void _bypass() {
    final entry = _entryIn(readFxChain(context, _address));
    final slot = entry?.slotId;
    if (entry == null || slot == null) return;
    final result = context.read<FxCubit>().setEffectEnabled(
      _address,
      slot,
      enabled: !entry.enabled,
    );
    notifyFxEditResult(context, result);
  }

  // ---- moving -------------------------------------------------------------

  /// The units a lifted [entry] moves among: the modules of its rack, or
  /// the chain's groups.
  static List<String> _units(List<FxChainGroup> groups, TrackEffect entry) {
    final rack = entry.rack;
    if (rack != null) {
      return [
        for (final fx
            in groups.firstWhere((g) => g.rack?.id == rack.id).entries)
          ?fx.slotId,
      ];
    }
    return [for (final group in groups) fxGroupId(group)];
  }

  /// The unit [entry] belongs to among [_units].
  static String _unitOf(List<FxChainGroup> groups, TrackEffect entry) {
    if (entry.rack != null) return entry.slotId!;
    return fxGroupId(groups.firstWhere((g) => g.entries.contains(entry)));
  }

  /// The chain's groups and modules laid out left to right, with [order]
  /// (the units [_units] gives, reordered) applied.
  static ({
    Map<String, _Place> places,
    Map<String, _RackHead> heads,
    double width,
  })
  _layout(
    List<FxChainGroup> groups, {
    TrackEffect? lifted,
    List<String>? order,
  }) {
    var laid = groups;
    Map<String, int>? moduleOrder;
    if (lifted != null && order != null) {
      if (lifted.rack != null) {
        moduleOrder = {for (var i = 0; i < order.length; i++) order[i]: i};
      } else {
        final byId = {for (final g in groups) fxGroupId(g): g};
        laid = [for (final id in order) byId[id]!];
      }
    }
    final places = <String, _Place>{};
    final heads = <String, _RackHead>{};
    var x = 0.0;
    for (final group in laid) {
      final start = x;
      var entries = group.entries;
      if (moduleOrder != null && group.rack?.id == lifted!.rack!.id) {
        entries = [...entries]
          ..sort(
            (a, b) => moduleOrder![a.slotId]!.compareTo(moduleOrder[b.slotId]!),
          );
      }
      for (final entry in entries) {
        final width = group.isRack ? _module : _single;
        final slot = entry.slotId;
        if (slot != null) places[slot] = (x: x, width: width);
        x += width + _gap;
      }
      if (group.rack case final rack?) {
        heads[rack.id] = (name: rack.name, x: start, width: x - _gap - start);
      }
    }
    return (places: places, heads: heads, width: x - _gap);
  }

  void _lift(List<FxChainGroup> groups, TrackEffect entry) {
    if (entry.slotId == null) return;
    final unit = _unitOf(groups, entry);
    setState(() {
      _options = false;
      _selected = entry.slotId;
      _move = (unit: unit, dx: 0, target: _units(groups, entry).indexOf(unit));
    });
  }

  void _drag(List<FxChainGroup> groups, TrackEffect entry, double dx) {
    final move = _move;
    if (move == null) return;
    final units = _units(groups, entry);
    final rest = [...units]..remove(move.unit);
    final home = _layout(groups).places[entry.slotId]!;
    final center = home.x + dx + home.width / 2;
    var best = move.target;
    var distance = double.infinity;
    for (var i = 0; i <= rest.length; i++) {
      final order = [...rest]..insert(i, move.unit);
      final place = _layout(
        groups,
        lifted: entry,
        order: order,
      ).places[entry.slotId]!;
      final d = (place.x + place.width / 2 - center).abs();
      if (d < distance) {
        distance = d;
        best = i;
      }
    }
    setState(() => _move = (unit: move.unit, dx: dx, target: best));
  }

  Future<void> _drop(List<FxChainGroup> groups, TrackEffect entry) async {
    final move = _move;
    setState(() => _move = null);
    if (move == null) return;
    final units = _units(groups, entry);
    final order = [...units]
      ..remove(move.unit)
      ..insert(move.target, move.unit);
    if (order.join() == units.join()) return;
    final fx = context.read<FxCubit>();
    final rack = entry.rack;
    final result = rack != null
        ? await fx.reorderRack(_address, rack.id, order)
        : await fx.reorderGroups(_address, order);
    if (mounted) notifyFxEditResult(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final chain = watchFxChain(context, _address);
    final groups = fxChainGroups(chain);
    final entry = _entryIn(chain);
    final params = _params(entry);
    final focused = params.isEmpty ? 0 : _focused.clamp(0, params.length - 1);
    final name = entry == null ? '' : fxBlockName(l10n, entry);
    final move = _move;
    final lifted = move == null ? null : entry;
    final units = lifted == null ? null : _units(groups, lifted);
    final order = units == null
        ? null
        : ([...units]
            ..remove(move!.unit)
            ..insert(move.target, move.unit));
    final layout = _layout(groups, lifted: lifted, order: order);
    final hasHeads = layout.heads.isNotEmpty;
    final tiles = [
      if (entry is BuiltInEffect)
        for (final (i, index) in params.indexed)
          _tileOf(l10n, entry, index, fxEditorControls(entry).keys[i]),
    ];

    String moveHint() {
      if (move == null || lifted == null || order == null) return '';
      if (move.target == 0) return l10n.fxMoveFirst;
      final before = order[move.target - 1];
      final beforeName = lifted.rack != null
          ? fxBlockName(l10n, chain.firstWhere((fx) => fx.slotId == before))
          : fxGroupName(l10n, groups.firstWhere((g) => fxGroupId(g) == before));
      return l10n.fxMoveAfter(beforeName);
    }

    return Actions(
      actions: {
        StageEncoderTurnIntent: CallbackAction<StageEncoderTurnIntent>(
          onInvoke: (intent) => _turn(intent.delta),
        ),
        StageEncoderPressIntent: CallbackAction<StageEncoderPressIntent>(
          onInvoke: (_) => _bypass(),
        ),
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 18,
              children: [
                // The chain row.
                SizedBox(
                  height: _blockHeight + (hasHeads ? 34 : 0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      SizedBox(
                        width: 100,
                        height: _blockHeight,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: AppText(
                            l10n.editPanelChain,
                            style: const TextStyle(
                              color: StagePalette.dim,
                              fontSize: 20,
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          clipBehavior: Clip.none,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            spacing: _gap,
                            children: [
                              SizedBox(
                                width: layout.width.clamp(0, double.infinity),
                                height: _blockHeight + (hasHeads ? 34 : 0),
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    for (final MapEntry(key: id, value: head)
                                        in layout.heads.entries)
                                      AnimatedPositioned(
                                        key: ValueKey(('rack_head', id)),
                                        duration: const Duration(
                                          milliseconds: 160,
                                        ),
                                        curve: Curves.easeOut,
                                        left: head.x,
                                        top: 0,
                                        width: head.width,
                                        height: 24,
                                        child: _RackHeadLine(name: head.name),
                                      ),
                                    for (final fx in chain)
                                      if (layout.places[fx.slotId]
                                          case final place?)
                                        AnimatedPositioned(
                                          key: ValueKey(('block', fx.slotId)),
                                          duration: const Duration(
                                            milliseconds: 160,
                                          ),
                                          curve: Curves.easeOut,
                                          left: place.x,
                                          bottom: 0,
                                          width: place.width,
                                          height: _blockHeight,
                                          // The lifted block stays the same
                                          // widget, drawn as its placeholder,
                                          // so the hold that moves it lives on.
                                          child: _ChainBlock(
                                            placeholder: fx == lifted,
                                            entry: fx,
                                            selected:
                                                fx.slotId == entry?.slotId,
                                            onTap: () => _select(fx),
                                            onMore: () =>
                                                setState(() => _options = true),
                                            onLift: () => _lift(groups, fx),
                                            onDrag: (dx) =>
                                                _drag(groups, fx, dx),
                                            onDrop: () =>
                                                unawaited(_drop(groups, fx)),
                                          ),
                                        ),
                                    if (lifted != null && move != null)
                                      Positioned(
                                        left:
                                            _layout(groups)
                                                .places[lifted.slotId]!
                                                .x +
                                            move.dx,
                                        bottom: 30,
                                        width: lifted.rack != null
                                            ? _module
                                            : _single,
                                        height: _blockHeight,
                                        child: IgnorePointer(
                                          child: Transform.rotate(
                                            angle: -3 * 3.1415926 / 180,
                                            child: _ChainBlock(
                                              entry: lifted,
                                              selected: true,
                                              lifted: true,
                                              onTap: () {},
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              _AddBlock(
                                onTap: () => context
                                    .read<StageEditCubit>()
                                    .startAdding(),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (widget.destination.kind ==
                          FxDestinationKind.recordedTrack)
                        Padding(
                          padding: const EdgeInsets.only(left: 16),
                          child: _RoutingButton(
                            onTap: () => unawaited(openSound()),
                          ),
                        ),
                    ],
                  ),
                ),
                // The selected block's picture and its settings.
                Expanded(
                  child: entry == null
                      ? Center(
                          child: AppText(
                            l10n.editPanelEmpty,
                            style: const TextStyle(
                              color: StagePalette.muted,
                              fontSize: 24,
                            ),
                          ),
                        )
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 16,
                          children: [
                            _ArtBox(entry: entry, name: name),
                            Expanded(
                              child: EditTileGrid(
                                key: ValueKey(('tiles', entry.slotId)),
                                tiles: tiles,
                                focused: focused,
                                onFocus: (i) => setState(() => _focused = i),
                                onDrag: (i, delta) {
                                  if (entry is! BuiltInEffect) return;
                                  final index = params[i];
                                  _setShown(
                                    entry,
                                    index,
                                    fxEntryShownSetting(entry, index) + delta,
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                ),
                if (entry != null)
                  EncoderStrip(
                    label: move != null
                        ? l10n.fxMoving(name)
                        : tiles.isEmpty
                        ? name
                        : '$name · ${tiles[focused].name}',
                    hint: move != null
                        ? moveHint()
                        : l10n.editPanelTurnBypass(name),
                    fraction: move != null || tiles.isEmpty
                        ? null
                        : tiles[focused].fraction,
                  ),
              ],
            ),
            if (_options && entry != null)
              Positioned.fill(
                left: -24,
                right: -24,
                top: -400,
                bottom: -24,
                child: GestureDetector(
                  key: const Key('fx_options_scrim'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _options = false),
                ),
              ),
            // The popover fades and grows from its arrow as it opens
            // (160 ms) and closes (120 ms); with reduced motion it fades.
            Positioned(
              left: 100 + (layout.places[entry?.slotId]?.x ?? 0) - 30,
              top: _blockHeight + (hasHeads ? 34 : 0) + 20,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                reverseDuration: const Duration(milliseconds: 120),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeOut,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: MediaQuery.disableAnimationsOf(context)
                      ? child
                      : ScaleTransition(
                          scale: Tween<double>(
                            begin: 0.94,
                            end: 1,
                          ).animate(animation),
                          alignment: const Alignment(-0.75, -1),
                          child: child,
                        ),
                ),
                child: _options && entry != null
                    ? FxBlockOptions(
                        key: ValueKey(('fx_options', entry.slotId)),
                        destination: widget.destination,
                        entry: entry,
                        chain: chain,
                        onClose: () => setState(() => _options = false),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A tile for [entry]'s parameter [index], named by [key].
  static EditTileData _tileOf(
    AppLocalizations l10n,
    BuiltInEffect entry,
    int index,
    String key,
  ) {
    final param = fxEntryParam(entry, index);
    final setting = fxEntryShownSetting(entry, index);
    return EditTileData(
      name: l10n.fxParamKeyName(key),
      value: l10n.fxParamValueText(param, setting),
      fraction: setting,
      off: param.isOffAt(setting),
    );
  }
}

/// What a block says under its name: Off, or its first setting.
String fxBlockSub(AppLocalizations l10n, TrackEffect entry) {
  if (!entry.enabled) return l10n.editPanelOff;
  if (entry is! BuiltInEffect) return '';
  final params = fxEditorControls(entry).params;
  if (params.isEmpty) return '';
  final index = params.first;
  return l10n.fxParamValueText(
    fxEntryParam(entry, index),
    fxEntryShownSetting(entry, index),
  );
}

/// A rack's name over its modules: a short rule, the name, a long rule.
class _RackHeadLine extends StatelessWidget {
  const new({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => Row(
    spacing: 10,
    children: [
      const SizedBox(
        width: 18,
        child: Divider(color: StagePalette.edge, thickness: 2, height: 2),
      ),
      AppText(
        name,
        maxLines: 1,
        style: const TextStyle(
          color: StagePalette.muted,
          fontSize: 20,
          fontWeight: FontWeight.w800,
        ),
      ),
      const Expanded(
        child: Divider(color: StagePalette.edge, thickness: 2, height: 2),
      ),
    ],
  );
}

/// One effect in the chain: its picture, its name and its first setting.
class _ChainBlock extends StatelessWidget {
  const new({
    required this.entry,
    required this.selected,
    required this.onTap,
    this.onMore,
    this.onLift,
    this.onDrag,
    this.onDrop,
    this.lifted = false,
    this.placeholder = false,
  });

  final TrackEffect entry;
  final bool selected;
  final bool lifted;

  /// Whether to draw where the lifted block will land instead of itself.
  final bool placeholder;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final VoidCallback? onLift;
  final ValueChanged<double>? onDrag;
  final VoidCallback? onDrop;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = fxBlockName(l10n, entry);
    final art = fxEntryArt(entry, live: true);
    final off = !entry.enabled;
    final letters = Container(
      width: 60,
      height: 84,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: StagePalette.edgePressed, width: 2),
      ),
      child: AppText(
        name.length > 2 ? name.substring(0, 2) : name,
        style: const TextStyle(
          color: StagePalette.muted,
          fontSize: 18,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    Widget picture = SizedBox(
      width: 60,
      height: 84,
      child: art == null ? letters : FxArtView(art: art, fallback: letters),
    );
    if (off) {
      picture = Opacity(
        opacity: 0.4,
        child: ColorFiltered(
          colorFilter: const ColorFilter.matrix([
            0.2126, 0.7152, 0.0722, 0, 0, //
            0.2126, 0.7152, 0.0722, 0, 0,
            0.2126, 0.7152, 0.0722, 0, 0,
            0, 0, 0, 1, 0,
          ]),
          child: picture,
        ),
      );
    }
    return GestureDetector(
      onLongPressStart: onLift == null ? null : (_) => onLift!(),
      onLongPressMoveUpdate: onDrag == null
          ? null
          : (details) => onDrag!(details.offsetFromOrigin.dx),
      onLongPressEnd: onDrop == null ? null : (_) => onDrop!(),
      child: placeholder
          ? const _MovePlaceholder()
          : StageTap(
              key: ValueKey('fx_block_${entry.slotId}'),
              semanticLabel: '$name, ${fxBlockSub(l10n, entry)}',
              selected: selected,
              borderRadius: 12,
              onTap: onTap,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                curve: Curves.easeOut,
                padding: const EdgeInsets.fromLTRB(8, 0, 12, 0),
                decoration: BoxDecoration(
                  color: selected
                      ? StagePalette.skyGround
                      : StagePalette.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: selected ? StagePalette.sky : StagePalette.tileEdge,
                    width: 2,
                  ),
                  boxShadow: [
                    if (lifted) ...const [
                      BoxShadow(
                        color: StagePalette.panelShadow,
                        offset: Offset(0, 18),
                        blurRadius: 40,
                      ),
                    ],
                  ],
                ),
                child: Row(
                  spacing: 12,
                  children: [
                    picture,
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AppText(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: StagePalette.ink,
                              fontSize: 24,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          AppText(
                            fxBlockSub(l10n, entry),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: StagePalette.muted,
                              fontSize: 18,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (selected && onMore != null)
                      StageTap(
                        key: const Key('fx_block_more'),
                        semanticLabel: l10n.fxEffectOptions,
                        borderRadius: 10,
                        onTap: onMore,
                        child: Container(
                          width: 40,
                          height: 40,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: StagePalette.skyBlock,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const AppText(
                            '⋯',
                            style: TextStyle(
                              color: StagePalette.sky,
                              fontSize: 24,
                              fontWeight: FontWeight.w800,
                              height: 1,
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

/// Where a lifted block came from, or where it will land: dashed sky.
class _MovePlaceholder extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => const DecoratedBox(
    decoration: BoxDecoration(
      color: StagePalette.skyWash,
      borderRadius: BorderRadius.all(Radius.circular(12)),
    ),
    child: DashedOutline(
      color: StagePalette.sky,
      radius: 12,
      child: SizedBox.expand(),
    ),
  );
}

/// The dashed `+ Add` block at the chain's end.
class _AddBlock extends StatelessWidget {
  const new({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.editPanelAdd;
    return StageTap(
      key: const Key('fx_chain_add'),
      semanticLabel: label,
      borderRadius: 12,
      onTap: onTap,
      child: SizedBox(
        width: 140,
        height: 96,
        child: DashedOutline(
          radius: 12,
          child: Center(
            child: AppText(
              label,
              style: const TextStyle(
                color: StagePalette.muted,
                fontSize: 22,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `Placement and routing ›`: Sound, where a track's sources and outputs
/// are.
class _RoutingButton extends StatelessWidget {
  const new({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.editPanelRouting;
    return StageTap(
      key: const Key('fx_chain_routing'),
      semanticLabel: label,
      borderRadius: 12,
      onTap: onTap,
      child: Container(
        height: 96,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: StagePalette.tileEdge, width: 2),
        ),
        child: AppText(
          label,
          style: const TextStyle(
            color: StagePalette.soft,
            fontSize: 22,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// The selected effect's picture, large, in its box; a block with no
/// picture shows its name in an outlined box.
class _ArtBox extends StatelessWidget {
  const new({required this.entry, required this.name});

  final TrackEffect entry;
  final String name;

  @override
  Widget build(BuildContext context) {
    final art = fxEntryArt(entry, live: true);
    final letters = Center(
      child: Container(
        width: 150,
        height: 110,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: StagePalette.edgePressed, width: 3),
        ),
        child: AppText(
          name.toUpperCase(),
          maxLines: 1,
          style: const TextStyle(
            color: StagePalette.muted,
            fontSize: 30,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
    return Container(
      width: 220,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: StagePalette.artBox,
        borderRadius: BorderRadius.circular(14),
      ),
      child: art == null ? letters : FxArtView(art: art, fallback: letters),
    );
  }
}
