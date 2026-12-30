import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_editor_controls.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/fx_block_options.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/edit_panel/fx_rack_options.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/fx/fx_thumb.dart';
import 'package:segno/looper/view/sound/sound_kit.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// The Effects tab of the edit panel (SEG-233, `PanelFx`, `FxInput`,
/// `FxMove`, `FxOptions`, `FxParts`, `FxChainOff`, `FxRackOptions`): the
/// chain as blocks, the selected block's settings as tiles, and the encoder
/// strip.
///
/// A tap selects a block, and a tap on the selected block opens its
/// options. Holding a block lifts it; dragging it and letting go puts it
/// there. A tap on a tile gives it the encoder: a turn changes it, a push
/// switches the selected effect on or off.
///
/// The switch before the blocks turns the whole chain off: the blocks go
/// grey and a line says what is heard, and a push turns it on again. A track
/// with more than one part picks the whole track or one part above the
/// chain. A tap on a rack's name chooses the rack, whose ⋯ opens its
/// options, and a push turns the rack on or off.
class FxChainEditor extends StatefulWidget {
  /// Creates an [FxChainEditor].
  const new({required this.destination, this.onMenu, super.key});

  /// The chain edited.
  final FxDestination destination;

  /// Told whether a block's options or a rack's menu is open, so the panel
  /// holds its idle close while one is.
  final ValueChanged<bool>? onMenu;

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
  static const double _blockWidth = 236;
  static const double _gap = 12;
  static const double _blockHeight = 128;

  /// The room a rack's name takes over its modules: 40 high, 8 above them.
  static const double _headHeight = 48;

  /// The switch's column, and where the blocks start after its gap.
  static const double _switchWidth = 118;
  static const double _blocksLeft = _switchWidth + _gap;

  /// The parts picker's height and its gap to the chain row.
  static const double _partsHeight = 50 + 14;

  /// The selected block's slot.
  String? _selected;

  /// The tile the encoder turns.
  int _focused = 0;

  bool _options = false;

  /// The rack chosen by its name, or null.
  String? _rack;

  /// Whether the chosen rack's options are open.
  bool _rackMenu = false;

  _Move? _move;

  final FocusNode _focus = FocusNode(debugLabel: 'edit panel effects');

  /// The chain row's scroll, which keeps the selected block in view.
  late final ScrollController _scroll = ScrollController()
    ..addListener(_scrolled);

  /// The block (or rack) last scrolled into view.
  String? _revealed;

  /// Whether [FxChainEditor.onMenu] was last told a menu is open.
  bool _menuTold = false;

  /// Tells [FxChainEditor.onMenu] when a menu opens or closes, after the
  /// frame that drew it.
  void _tellMenu() {
    final open = _options || _rackMenu;
    if (open == _menuTold) return;
    _menuTold = open;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => widget.onMenu?.call(open),
    );
  }

  @override
  void dispose() {
    if (_menuTold) widget.onMenu?.call(false);
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// How far the chain row is scrolled, for the popovers over it.
  double get _offset => _scroll.hasClients ? _scroll.offset : 0;

  /// A scroll by hand closes the popovers: they hang from a block that
  /// moves. The editor's own scroll into view does not.
  void _scrolled() {
    if ((_options || _rackMenu) &&
        _scroll.position.userScrollDirection != ScrollDirection.idle) {
      _closeMenus();
    }
  }

  /// Closes a block's options and a rack's menu. A rack is chosen only
  /// while its menu can open, so closing the menu lets the rack go.
  void _closeMenus() => setState(() {
    _options = false;
    if (_rackMenu) _rack = null;
    _rackMenu = false;
  });

  /// Scrolls the chain row so [x] to [x] + [width] is in view, once per
  /// [id] chosen.
  void _reveal(String id, double x, double width) {
    if (_revealed == id) return;
    _revealed = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final view = position.viewportDimension;
      final offset = position.pixels;
      // Wider than the row (a long rack): its start.
      final target = x < offset
          ? x
          : x + width > offset + view
          ? math.min(x, x + width - view)
          : offset;
      final to = target.clamp(0.0, position.maxScrollExtent);
      if (to == offset) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(to);
      } else {
        _scroll.animateTo(
          to,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
        );
      }
    });
  }

  FxAddress get _address => widget.destination.address!;

  /// The selected entry in [chain]: the one chosen, else the first.
  TrackEffect? _entryIn(List<TrackEffect> chain) =>
      chain.where((fx) => fx.slotId == _selected).firstOrNull ??
      chain.firstOrNull;

  /// A tap on the selected block opens its options; on another, selects it.
  void _select(TrackEffect entry) {
    final current = _entryIn(readFxChain(context, _address));
    if (_rack == null && current?.slotId == entry.slotId) {
      setState(() => _options = true);
      return;
    }
    setState(() {
      _rack = null;
      _rackMenu = false;
      _selected = entry.slotId;
      _focused = 0;
      _options = false;
    });
  }

  /// A tap on a rack's name chooses the rack; on the chosen one's, opens its
  /// options. The tiles stay on a module of the rack.
  void _chooseRack(String rackId) {
    if (_rack == rackId) {
      setState(() => _rackMenu = true);
      return;
    }
    final chain = readFxChain(context, _address);
    final inRack = _entryIn(chain)?.rack?.id == rackId;
    setState(() {
      _rack = rackId;
      _rackMenu = false;
      _options = false;
      if (!inRack) {
        _selected = chain.firstWhere((fx) => fx.rack?.id == rackId).slotId;
      }
    });
  }

  /// A tile tapped while a rack is chosen gives the encoder back to its
  /// module.
  void _focusTile(int index) => setState(() {
    _rack = null;
    _rackMenu = false;
    _focused = index;
  });

  void _switchChain({required bool on}) {
    final result = context.read<FxCubit>().setChainEnabled(
      _address,
      enabled: !on,
    );
    // The panel already says there is no room for it.
    if (result.status == FxEditStatus.overBudget &&
        readFxChainShortOfRoom(context, _address)) {
      return;
    }
    notifyFxEditResult(context, result, action: FxEditAction.turnOn);
  }

  // ---- the encoder --------------------------------------------------------

  /// The selected effect's tiles: each control's parameter index.
  static List<int> _params(TrackEffect? entry) =>
      entry is BuiltInEffect ? fxEditorControls(entry).params : const [];

  void _turn(int delta) {
    if (_rack != null || !readFxChainOn(context, _address)) return;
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
    notifyFxEditResult(context, result, action: FxEditAction.setting);
  }

  /// A push: turns an off chain on, a chosen rack on or off, else the
  /// selected effect.
  void _push() {
    final fx = context.read<FxCubit>();
    if (!readFxChainOn(context, _address)) {
      _switchChain(on: false);
      return;
    }
    if (_rack case final rack?) {
      final group = fxChainGroups(readFxChain(context, _address))
          .where((g) => g.rack?.id == rack)
          .firstOrNull;
      if (group == null) return;
      notifyFxEditResult(
        context,
        fx.setGroupEnabled(_address, rack, enabled: !group.isOn),
        action: FxEditAction.turnOn,
      );
      return;
    }
    _bypass();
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
    notifyFxEditResult(context, result, action: FxEditAction.turnOn);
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
        final slot = entry.slotId;
        if (slot != null) places[slot] = (x: x, width: _blockWidth);
        x += _blockWidth + _gap;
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
      _rack = null;
      _rackMenu = false;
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
    _tellMenu();
    final l10n = context.l10n;
    final chain = watchFxChain(context, _address);
    final groups = fxChainGroups(chain);
    final entry = _entryIn(chain);
    final chainOn = watchFxChainOn(context, _address);
    final shortOfRoom = watchFxChainShortOfRoom(context, _address);
    final destination = widget.destination;
    final panelName = watchFxPanelName(context, destination);
    final partName = watchFxPartName(context, destination);
    final parts = context.select<LooperBloc, int>(
      (b) =>
          destination.kind == FxDestinationKind.recordedTrack &&
              !destination.isAllTracks
          ? fxTrackInputs(b.state.tracks.elementAtOrNull(destination.index))
                .length
          : 0,
    );
    final rackGroup = _rack == null
        ? null
        : groups.where((g) => g.rack?.id == _rack).firstOrNull;
    // Kept while one input's effects are open, so the way back to the whole
    // track stays even when that input is switched off meanwhile.
    final picksInput = parts > 1 || destination.part is FxRecordedPart;
    final chainTop = picksInput ? _partsHeight : 0.0;
    final params = _params(entry);
    final focused = params.isEmpty ? 0 : _focused.clamp(0, params.length - 1);
    // An off chain's tiles are dim, and no tile has the encoder while the
    // chain is off or a rack is chosen.
    final shownFocus = !chainOn || rackGroup != null ? -1 : focused;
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
    // The chosen rack, else the selected block, stays in view.
    if (move == null) {
      if (layout.heads[_rack] case final head?) {
        _reveal('rack:$_rack', head.x, head.width);
      } else if (layout.places[entry?.slotId] case final place?) {
        _reveal(entry!.slotId!, place.x, place.width);
      }
    }
    final hasHeads = layout.heads.isNotEmpty;
    final rowHeight = _blockHeight + (hasHeads ? _headHeight : 0);
    final tiles = [
      if (entry is BuiltInEffect)
        for (final (i, index) in params.indexed)
          _tileOf(
            l10n,
            entry,
            index,
            fxEditorControls(entry).keys[i],
            dim: !chainOn,
          ),
    ];
    final prefix = destination.isAllTracks
        ? '${l10n.fxAllTracks} · '
        : partName != null
        ? '$partName · '
        : '';
    String moveHint() {
      if (move == null || lifted == null || order == null) return '';
      if (move.target == 0) return l10n.fxMoveFirst;
      final before = order[move.target - 1];
      final beforeName = lifted.rack != null
          ? fxBlockName(l10n, chain.firstWhere((fx) => fx.slotId == before))
          : fxGroupName(l10n, groups.firstWhere((g) => fxGroupId(g) == before));
      return l10n.fxMoveAfter(beforeName);
    }

    final rackHead = rackGroup?.rack;
    final (String label, String hint, double? fraction) = move != null
        ? (l10n.fxMoving(name), moveHint(), null)
        : !chainOn
        ? (l10n.soundEffects, shortOfRoom ? '' : l10n.fxPushChainOn, 0)
        : rackGroup != null && rackHead != null
        ? (
            rackHead.name,
            rackGroup.isOn ? l10n.fxPushRackOff : l10n.fxPushRackOn,
            rackGroup.isOn ? 1 : 0,
          )
        : (
            tiles.isEmpty
                ? '$prefix$name'
                : '$prefix$name · ${tiles[focused].name}',
            l10n.editPanelTurnBypass(name),
            tiles.isEmpty ? null : tiles[focused].fraction,
          );

    return Actions(
      actions: {
        StageEncoderTurnIntent: CallbackAction<StageEncoderTurnIntent>(
          onInvoke: (intent) => _turn(intent.delta),
        ),
        StageEncoderPressIntent: CallbackAction<StageEncoderPressIntent>(
          onInvoke: (_) => _push(),
        ),
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // The options open after the block when there is room, else before.
            final block = layout.places[entry?.slotId];
            final blockLeft = _blocksLeft + (block?.x ?? 0) - _offset;
            final afterLeft = blockLeft + _blockWidth + 20;
            final optionsAfter =
                afterLeft + FxBlockOptions.width <= constraints.maxWidth;
            final optionsLeft = optionsAfter
                ? afterLeft
                : blockLeft - 20 - FxBlockOptions.width;
            final underHead = chainTop + 40 + 30;
            final rackTop = math
                .max(
                  0,
                  math.min(
                    underHead,
                    constraints.maxHeight - FxRackOptions.height,
                  ),
                )
                .toDouble();
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 16,
                  children: [
                    // The parts picker, then the chain row.
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 14,
                      children: [
                        if (picksInput) _PartsRow(destination: destination),
                        SizedBox(
                          height: rowHeight,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              SizedBox(
                                width: _switchWidth,
                                height: _blockHeight,
                                // A chain with nothing in it has nothing to
                                // switch.
                                child: chain.isEmpty
                                    ? null
                                    : _ChainSwitch(
                                        on: chainOn,
                                        onTap: () => _switchChain(on: chainOn),
                                      ),
                              ),
                              const SizedBox(width: _gap),
                              // Clipped at its sides; a lifted block still
                              // rises over the row.
                              Expanded(
                                child: ClipRect(
                                  clipper: const _SidesClip(),
                                  // Cards fade out at an edge with more beyond.
                                  child: ScrollEdgeFade(
                                    key: const Key('fx_chain_fade'),
                                    child: SingleChildScrollView(
                                      key: const Key('fx_chain_scroll'),
                                      controller: _scroll,
                                      scrollDirection: Axis.horizontal,
                                      clipBehavior: Clip.none,
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        spacing: _gap,
                                        children: [
                                          if (chain.isNotEmpty)
                                            SizedBox(
                                              key: const Key('fx_chain_blocks'),
                                              width: layout.width.clamp(
                                                0,
                                                double.infinity,
                                              ),
                                              height: rowHeight,
                                              child: Stack(
                                                clipBehavior: Clip.none,
                                                children: [
                                                  for (final MapEntry(
                                                        key: id,
                                                        value: head,
                                                      )
                                                      in layout.heads.entries)
                                                    AnimatedPositioned(
                                                      key: ValueKey((
                                                        'rack_head',
                                                        id,
                                                      )),
                                                      duration: const Duration(
                                                        milliseconds: 160,
                                                      ),
                                                      curve: Curves.easeOut,
                                                      left: head.x,
                                                      top: 0,
                                                      width: head.width,
                                                      height: 40,
                                                      child: _RackHeadLine(
                                                        key: ValueKey((
                                                          'fx_rack_head',
                                                          id,
                                                        )),
                                                        name: head.name,
                                                        selected:
                                                            id == rackHead?.id,
                                                        onTap: () =>
                                                            _chooseRack(id),
                                                        onMore: () => setState(
                                                          () =>
                                                              _rackMenu = true,
                                                        ),
                                                      ),
                                                    ),
                                                  for (final fx in chain)
                                                    if (layout.places[fx.slotId]
                                                        case final place?)
                                                      AnimatedPositioned(
                                                        key: ValueKey((
                                                          'block',
                                                          fx.slotId,
                                                        )),
                                                        duration:
                                                            const Duration(
                                                              milliseconds: 160,
                                                            ),
                                                        curve: Curves.easeOut,
                                                        left: place.x,
                                                        bottom: 0,
                                                        width: place.width,
                                                        height: _blockHeight,
                                                        // Lifted, it is
                                                        // still this widget,
                                                        // drawn as the gap,
                                                        // so the hold that
                                                        // moves it lives on.
                                                        child: _ChainBlock(
                                                          placeholder:
                                                              fx == lifted,
                                                          entry: fx,
                                                          chainOn: chainOn,
                                                          selected:
                                                              rackGroup ==
                                                                  null &&
                                                              fx.slotId ==
                                                                  entry?.slotId,
                                                          onTap: () =>
                                                              _select(fx),
                                                          onLift: () =>
                                                              _lift(groups, fx),
                                                          onDrag: (dx) => _drag(
                                                            groups,
                                                            fx,
                                                            dx,
                                                          ),
                                                          onDrop: () =>
                                                              unawaited(
                                                                _drop(
                                                                  groups,
                                                                  fx,
                                                                ),
                                                              ),
                                                        ),
                                                      ),
                                                  if (lifted != null &&
                                                      move != null)
                                                    Positioned(
                                                      left:
                                                          _layout(groups)
                                                              .places[lifted
                                                                  .slotId]!
                                                              .x +
                                                          move.dx,
                                                      bottom: 30,
                                                      width: _blockWidth,
                                                      height: _blockHeight,
                                                      child: IgnorePointer(
                                                        child: Transform.rotate(
                                                          angle:
                                                              -3 *
                                                              3.1415926 /
                                                              180,
                                                          child: _ChainBlock(
                                                            entry: lifted,
                                                            chainOn: chainOn,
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
                                          if (chainOn)
                                            _AddBlock(
                                              onTap: () => context
                                                  .read<StageEditCubit>()
                                                  .startAdding(),
                                            )
                                          else if (!shortOfRoom)
                                            _ChainOffNote(name: panelName),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              // Outside the blocks that scroll, so a long
                              // chain neither crowds it nor hides it.
                              if (shortOfRoom) ...[
                                const SizedBox(width: 40),
                                const _NoRoomNote(),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                    // The selected block's settings, across the whole width.
                    Expanded(
                      child: entry == null
                          ? Center(
                              child: AppText(
                                l10n.editPanelEmpty,
                                style: TextStyle(
                                  color: context.stagePalette.muted,
                                  fontSize: 24,
                                ),
                              ),
                            )
                          : IgnorePointer(
                              ignoring: !chainOn,
                              child: EditTileGrid(
                                key: ValueKey(('tiles', entry.slotId)),
                                tiles: tiles,
                                focused: shownFocus,
                                onFocus: _focusTile,
                                onReset: (i) {
                                  if (entry is! BuiltInEffect) return;
                                  _setShown(
                                    entry,
                                    params[i],
                                    fxEntryParam(entry, params[i]).defaultValue,
                                  );
                                },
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
                    ),
                    if (entry != null)
                      EncoderStrip(
                        label: label,
                        hint: hint,
                        fraction: fraction,
                      ),
                  ],
                ),
                if ((_options && entry != null) ||
                    (_rackMenu && rackGroup != null))
                  Positioned.fill(
                    left: -24,
                    right: -24,
                    top: -400,
                    bottom: -24,
                    child: GestureDetector(
                      key: const Key('fx_options_scrim'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _closeMenus,
                    ),
                  ),
                // Beside the block, so it fits the panel whatever its rows.
                Positioned(
                  left: optionsLeft,
                  top: 0,
                  child: _MenuMotion(
                    alignment: optionsAfter
                        ? const Alignment(-1, -0.4)
                        : const Alignment(1, -0.4),
                    child: _options && entry != null
                        ? FxBlockOptions(
                            key: ValueKey(('fx_options', entry.slotId)),
                            destination: widget.destination,
                            entry: entry,
                            chain: chain,
                            arrowTop: chainTop + rowHeight - _blockHeight / 2,
                            after: optionsAfter,
                            onClose: () => setState(() => _options = false),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                // The rack's options open under its name.
                Positioned(
                  left:
                      _blocksLeft +
                      (layout.heads[rackHead?.id]?.x ?? 0) -
                      _offset +
                      _RackHeadLine.nameLeft -
                      30,
                  top: rackTop,
                  child: _MenuMotion(
                    alignment: const Alignment(-0.75, -1),
                    child: _rackMenu && rackGroup != null && rackHead != null
                        ? FxRackOptions(
                            key: ValueKey(('fx_rack_options', rackHead.id)),
                            address: _address,
                            group: rackGroup,
                            arrow: rackTop == underHead,
                            onClose: _closeMenus,
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// A tile for [entry]'s parameter [index], named by [key].
  static EditTileData _tileOf(
    AppLocalizations l10n,
    BuiltInEffect entry,
    int index,
    String key, {
    bool dim = false,
  }) {
    final param = fxEntryParam(entry, index);
    final setting = fxEntryShownSetting(entry, index);
    return EditTileData(
      name: l10n.fxParamKeyName(key),
      value: l10n.fxParamValueText(param, setting),
      fraction: setting,
      off: dim || param.isOffAt(setting),
    );
  }
}

/// A menu over the chain fading and growing from its arrow as it opens
/// (160 ms) and closes (120 ms); with reduced motion it only fades.
class _MenuMotion extends StatelessWidget {
  const new({required this.alignment, required this.child});

  /// Where its arrow is.
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 120),
    switchInCurve: Curves.easeOut,
    switchOutCurve: Curves.easeOut,
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: MediaQuery.disableAnimationsOf(context)
          ? child
          : ScaleTransition(
              scale: Tween<double>(begin: 0.94, end: 1).animate(animation),
              alignment: alignment,
              child: child,
            ),
    ),
    child: child,
  );
}

/// What a block says under its name: Off when it does not sound (its own
/// switch, its rack's or the chain's), else its first setting.
String fxBlockSub(
  AppLocalizations l10n,
  TrackEffect entry, {
  required bool chainOn,
}) {
  if (!chainOn || !entry.effectiveEnabled) return l10n.editPanelOff;
  if (entry is! BuiltInEffect) return '';
  final params = fxEditorControls(entry).params;
  if (params.isEmpty) return '';
  final index = params.first;
  return l10n.fxParamValueText(
    fxEntryParam(entry, index),
    fxEntryShownSetting(entry, index),
  );
}

/// A rack's name over its modules: a short rule, the name, a long rule. A
/// tap chooses the rack; chosen, the name is framed sky with a ⋯ that opens
/// its options (`FxRackOptions`).
class _RackHeadLine extends StatelessWidget {
  const new({
    required this.name,
    required this.selected,
    required this.onTap,
    required this.onMore,
    super.key,
  });

  /// Where the name's frame starts: after the 16 wide rule and its gap.
  static const double nameLeft = 28;

  final String name;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) => Row(
    spacing: 12,
    children: [
      SizedBox(
        width: 16,
        child: Divider(
          color: context.stagePalette.edge,
          thickness: 2,
          height: 2,
        ),
      ),
      StageTap(
        semanticLabel: name,
        selected: selected,
        borderRadius: 10,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          height: 40,
          padding: EdgeInsets.fromLTRB(14, 0, selected ? 4 : 14, 0),
          decoration: BoxDecoration(
            color: selected
                ? context.stagePalette.skyGround
                : context.stagePalette.clear,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? context.stagePalette.sky
                  : context.stagePalette.clear,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 10,
            children: [
              AppText(
                name,
                maxLines: 1,
                style: TextStyle(
                  color: selected
                      ? context.stagePalette.ink
                      : context.stagePalette.muted,
                  fontSize: selected ? 22 : 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (selected)
                StageTap(
                  key: const Key('fx_rack_more'),
                  semanticLabel: context.l10n.fxRackOptions(name),
                  borderRadius: 8,
                  onTap: onMore,
                  child: Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: context.stagePalette.skyBlock,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: AppText(
                      '⋯',
                      style: TextStyle(
                        color: context.stagePalette.sky,
                        fontSize: 22,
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
      Expanded(
        child: Divider(
          color: context.stagePalette.edge,
          thickness: 2,
          height: 2,
        ),
      ),
    ],
  );
}

/// `Chain on` or `Chain off` over the switch of the whole chain.
class _ChainSwitch extends StatelessWidget {
  const new({required this.on, required this.onTap});

  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        FitText(
          on ? l10n.editPanelChainOn : l10n.editPanelChainOff,
          style: TextStyle(
            color: context.stagePalette.ink,
            fontSize: 22,
            fontWeight: FontWeight.w700,
          ),
        ),
        StageTap(
          key: const Key('fx_chain_switch'),
          semanticLabel: l10n.fxChainSwitch,
          selected: on,
          borderRadius: 26,
          onTap: onTap,
          child: EditToggle(on: on),
        ),
      ],
    );
  }
}

/// At the end of the chain's row when there is no processing left for the
/// chain: that, and what to do under it.
class _NoRoomNote extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SizedBox(
      height: _FxChainEditorState._blockHeight,
      child: Row(
        key: const Key('fx_chain_no_room'),
        mainAxisSize: MainAxisSize.min,
        spacing: 20,
        children: [
          StageGlyphView(
            glyph: StageGlyph.warn,
            color: context.stagePalette.amber,
            size: 40,
          ),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              AppText(
                l10n.fxChainHeldNote,
                maxLines: 1,
                style: TextStyle(
                  color: context.stagePalette.amber,
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                ),
              ),
              AppText(
                l10n.fxChainHeldAdvice,
                maxLines: 1,
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The amber line beside an off chain's blocks: what is heard instead.
class _ChainOffNote extends StatelessWidget {
  const new({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 128,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        SizedBox.square(
          dimension: 12,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.stagePalette.amber,
              shape: BoxShape.circle,
            ),
          ),
        ),
        AppText(
          context.l10n.fxChainOffNote(name),
          key: const Key('fx_chain_off_note'),
          maxLines: 1,
          style: TextStyle(
            color: context.stagePalette.amber,
            fontSize: 24,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    ),
  );
}

/// `Effects on` over a track that records more than one input (`FxParts`): the
/// whole track, then each input by its name.
class _PartsRow extends StatelessWidget {
  const new({required this.destination});

  final FxDestination destination;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // As text, so the row rebuilds when an input changes, not on every poll.
    final inputs = context.select<LooperBloc, String>(
      (b) => [
        for (final (:lane, :input) in fxTrackInputs(
          b.state.tracks.elementAtOrNull(destination.index),
        ))
          '$lane:$input',
      ].join(','),
    );
    final names = context.select<InputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final sources = context.select<LooperBloc, List<LiveSource>>(
      (b) => b.state.liveSources,
    );
    final options = <(FxTrackPart, String)>[
      (FxTrackPart.whole, l10n.fxWholeTrack),
      for (final [lane, input]
          in inputs
              .split(',')
              .where((each) => each.isNotEmpty)
              .map((each) => each.split(':').map(int.parse).toList()))
        (
          FxTrackPart.part(lane),
          l10n.inputName(names, input, sources: sources),
        ),
    ];
    return SizedBox(
      height: 50,
      child: Row(
        spacing: 12,
        children: [
          SizedBox(
            width: 118,
            child: FitText(
              l10n.fxEffectsOn,
              style: TextStyle(color: context.stagePalette.dim, fontSize: 20),
            ),
          ),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: context.stagePalette.well,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                for (final (part, word) in options)
                  StageTap(
                    key: ValueKey(('fx_part', part)),
                    semanticLabel: word,
                    selected: part == destination.part,
                    borderRadius: 9,
                    onTap: () => context.read<StageEditCubit>().showPart(part),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOut,
                      height: 42,
                      constraints: const BoxConstraints(minWidth: 120),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: part == destination.part
                            ? context.stagePalette.ink
                            : context.stagePalette.clear,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: AppText(
                        word,
                        maxLines: 1,
                        style: TextStyle(
                          color: part == destination.part
                              ? context.stagePalette.band
                              : context.stagePalette.muted,
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          height: 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Flexible(
            child: AppText(
              l10n.fxInputsNote,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.stagePalette.faintText,
                fontSize: 20,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One effect in the chain (SEG-240): its pedal, its name and
/// its first setting; grey while it does not sound.
class _ChainBlock extends StatelessWidget {
  const new({
    required this.entry,
    required this.chainOn,
    required this.selected,
    required this.onTap,
    this.onLift,
    this.onDrag,
    this.onDrop,
    this.lifted = false,
    this.placeholder = false,
  });

  final TrackEffect entry;

  /// Whether the whole chain is on.
  final bool chainOn;
  final bool selected;
  final bool lifted;

  /// Whether to draw where the lifted block will land instead of itself.
  final bool placeholder;
  final VoidCallback onTap;
  final VoidCallback? onLift;
  final ValueChanged<double>? onDrag;
  final VoidCallback? onDrop;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = fxBlockName(l10n, entry);
    final sub = fxBlockSub(l10n, entry, chainOn: chainOn);
    final off = !chainOn || !entry.effectiveEnabled;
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
              semanticLabel: '$name, $sub',
              selected: selected,
              borderRadius: 12,
              onTap: onTap,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                curve: Curves.easeOut,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: selected
                      ? context.stagePalette.skyGround
                      : context.stagePalette.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: selected
                        ? context.stagePalette.sky
                        : context.stagePalette.tileEdge,
                    width: 2,
                  ),
                  boxShadow: [
                    if (lifted) ...[
                      BoxShadow(
                        color: context.stagePalette.panelShadow,
                        offset: const Offset(0, 18),
                        blurRadius: 40,
                      ),
                    ],
                  ],
                ),
                child: Row(
                  spacing: 14,
                  children: [
                    FxThumb(
                      art: fxEntryArt(entry, live: true, chainOn: chainOn),
                      width: 68,
                      height: 104,
                      off: off,
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 4,
                        children: [
                          FitText(
                            name,
                            lines: 2,
                            style: TextStyle(
                              color: off
                                  ? context.stagePalette.faintText
                                  : context.stagePalette.ink,
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (sub.isNotEmpty)
                            FitText(
                              sub,
                              style: TextStyle(
                                color: off
                                    ? context.stagePalette.faintText
                                    : context.stagePalette.muted,
                                fontSize: 18,
                                fontWeight: off
                                    ? FontWeight.w800
                                    : FontWeight.w500,
                              ),
                            ),
                        ],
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
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.stagePalette.skyWash,
      borderRadius: const BorderRadius.all(Radius.circular(12)),
    ),
    child: DashedOutline(
      color: context.stagePalette.sky,
      radius: 12,
      child: const SizedBox.expand(),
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
        height: 128,
        child: DashedOutline(
          radius: 12,
          child: Center(
            child: AppText(
              label,
              style: TextStyle(
                color: context.stagePalette.muted,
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

/// Clips a child at its left and right only, leaving room above and below
/// for what rises out of it.
class _SidesClip extends CustomClipper<Rect> {
  const new();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, -size.height * 4, size.width, size.height * 5);

  @override
  bool shouldReclip(_SidesClip oldClipper) => false;
}
