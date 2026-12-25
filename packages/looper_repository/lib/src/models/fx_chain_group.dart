import 'package:equatable/equatable.dart';
import 'package:looper_repository/src/models/fx_module_build.dart';
import 'package:looper_repository/src/models/fx_slot_ids.dart';
import 'package:looper_repository/src/models/track_effect.dart';
import 'package:segno_engine/segno_engine.dart' show FxRackEdge;

/// One thing the accepted FX surfaces draw: a rack with its modules, or a
/// standalone single effect.
///
/// The engine's chain is a flat run of entries; the accepted design's chain is
/// a run of RACKS. [fxChainGroups] is the one place that turns the first into
/// the second, so every surface that draws, reorders or removes a chain agrees
/// on where one rack ends and the next begins.
class FxChainGroup extends Equatable {
  /// Creates an [FxChainGroup] spanning `[start, end)` of [chain].
  const new({required this.chain, required this.start, required this.end});

  /// The whole chain this group is part of.
  ///
  /// Carried so a group is enough to compute the transform a surface wants:
  /// moving a rack to the other stage rewrites the chain around it, and an
  /// editor holding only the group would have to be handed the chain again.
  final List<TrackEffect> chain;

  /// The index in [chain] of this group's first entry.
  final int start;

  /// One past the index of this group's last entry.
  final int end;

  /// The group's entries, in processing order. Never empty.
  List<TrackEffect> get entries => chain.sublist(start, end);

  /// The rack these entries make up, or `null` when this group is a single
  /// standalone effect.
  FxRack? get rack => chain[start].rack;

  /// Whether this group is a rack rather than a single effect.
  bool get isRack => rack != null;

  /// The stage every entry in the group sits in.
  ///
  /// A rack never straddles the loop player: the accepted Pre/Post switch
  /// moves a whole instance, so every entry of one rack shares a placement.
  FxPlacement get placement => chain[start].placement;

  /// Whether the group's own switch is on: a single effect's power, or a
  /// rack's switch ([FxRack.bypassed], #1711), whatever its modules' own
  /// switches say. What the card's power button and a rack binding read.
  bool get isOn => switch (rack) {
    final rack? => !rack.bypassed,
    null => chain[start].enabled,
  };

  /// Whether anything in the group sounds: its switch is on and at least one
  /// entry is too. A rack whose every module is off is drawn bypassed.
  bool get audible {
    if (!isOn) return false;
    for (var i = start; i < end; i++) {
      if (chain[i].enabled) return true;
    }
    return false;
  }

  /// How many entries the group holds.
  int get length => end - start;

  /// The channel handling the accepted design puts around the whole group.
  ///
  /// The engine applies channel handling per entry: the input choice before an
  /// entry's effect, the output choice, level and placement after it. For a
  /// rack that is exactly what the accepted "Rack input / Rack output / Rack
  /// level / Balance" means when it is read around the group — the input of
  /// the FIRST module and the output side of the LAST one. The modules in
  /// between stay at defaults, which is bit-identical to no channel handling
  /// at all, so the rack is transparent between its own pedals.
  ///
  /// The recipe marks those two entries ([fxRackEdges]), and the engine
  /// applies the first one's input choice and the last one's output side as
  /// the RACK's: around the rack whatever those entries are (a module this
  /// engine cannot build, or a bypassed pedal), while any pedal of the rack is
  /// on, fading with the enable ramp. With every pedal off, or the chain off,
  /// the rack passes its input through untouched, and a tail still draining
  /// out of it keeps the output side it was heard with.
  FxChannels get channels => FxChannels(
    input: chain[start].channels.input,
    output: chain[end - 1].channels.output,
    placement: chain[end - 1].channels.placement,
    level: chain[end - 1].channels.level,
  );

  @override
  List<Object?> get props => [entries, start];
}

/// Groups [chain] into what the accepted surfaces draw: a run of entries
/// sharing one [FxRack.id] becomes one rack, and an entry with no rack becomes
/// a group of its own.
///
/// Consecutive on purpose. A rack's modules are contiguous by construction —
/// adding one appends them together, reorder moves whole groups, and reorder
/// inside a rack stays inside it — so contiguity is the invariant every chain
/// write preserves rather than something this has to repair.
List<FxChainGroup> fxChainGroups(List<TrackEffect> chain) {
  final groups = <FxChainGroup>[];
  var i = 0;
  while (i < chain.length) {
    final rack = chain[i].rack;
    var j = i + 1;
    if (rack != null) {
      while (j < chain.length && chain[j].rack?.id == rack.id) {
        j++;
      }
    }
    groups.add(FxChainGroup(chain: chain, start: i, end: j));
    i = j;
  }
  return groups;
}

/// Where each entry of [chain] sits in its rack, for the engine recipe: the
/// first and last entries of every group [fxChainGroups] calls a rack, by
/// index. The engine applies a rack's output side (what [FxChainGroup.channels]
/// reads off the last entry) after that entry whatever the entry is, while any
/// entry of the rack is on.
List<FxRackEdge> fxRackEdges(List<TrackEffect> chain) {
  final edges = List<FxRackEdge>.filled(chain.length, FxRackEdge.none);
  for (final group in fxChainGroups(chain)) {
    if (!group.isRack) continue;
    if (group.length == 1) {
      edges[group.start] = FxRackEdge.only;
    } else {
      edges[group.start] = FxRackEdge.first;
      edges[group.end - 1] = FxRackEdge.last;
    }
  }
  return edges;
}

/// How many runs of path modules ([fxEntryPaths]) [modules] (one rack's, in
/// order) hold. The engine runs each run as a parallel section at its own
/// mix, so a rack's path modules belong in one: a reorder that would add a
/// run is refused, and [fxKeepPathsTogether] joins them when modules are
/// added.
int _pathRuns(List<TrackEffect> modules) {
  final paths = fxEntryPaths(modules);
  var runs = 0;
  for (var i = 0; i < paths.length; i++) {
    if (paths[i] != null && (i == 0 || paths[i - 1] == null)) runs++;
  }
  return runs;
}

/// [modules] (one rack's) with every path module ([fxEntryPaths]) moved up
/// to follow the first run of them, everything else in its order: what a
/// rack is after modules are added to it, so its paths stay one section.
List<TrackEffect> fxKeepPathsTogether(List<TrackEffect> modules) {
  final paths = fxEntryPaths(modules);
  final first = paths.indexWhere((p) => p != null);
  if (first < 0) return modules;
  return [
    for (var i = 0; i < first; i++) modules[i],
    for (var i = first; i < modules.length; i++)
      if (paths[i] != null) modules[i],
    for (var i = first; i < modules.length; i++)
      if (paths[i] == null) modules[i],
  ];
}

/// A group's stable identity: its rack's id, or its single effect's slot id.
///
/// One function because four surfaces key cards by it — the chain strip, the
/// editor that re-finds its group after every write, and both reorder
/// surfaces — and two of them keying it differently would open the wrong
/// editor after a reorder.
String fxGroupId(FxChainGroup group) =>
    group.rack?.id ?? group.chain[group.start].slotId ?? '${group.start}';

/// Returns [chain] with its groups in the order [ids] names, by [fxGroupId].
///
/// Refuses, returning [chain] unchanged, when [ids] does not name exactly the
/// groups the chain has, or when the order would carry a group across the
/// Pre/Post boundary. A reorder draft is made on a chain the player can still
/// change from a pedal, so committing one that no longer matches would drop or
/// duplicate whatever moved in the meantime.
List<TrackEffect> fxOrderGroups(List<TrackEffect> chain, List<String> ids) {
  final groups = fxChainGroups(chain);
  final byId = {for (final g in groups) fxGroupId(g): g};
  if (byId.length != groups.length) return chain;
  if (ids.length != groups.length || ids.toSet().length != ids.length) {
    return chain;
  }
  if (!ids.every(byId.containsKey)) return chain;
  final ordered = [for (final id in ids) byId[id]!];
  for (var i = 0; i < ordered.length; i++) {
    if (ordered[i].placement != groups[i].placement) return chain;
  }
  return [for (final g in ordered) ...g.entries];
}

/// Returns [chain] with the rack [rackId]'s modules in the order [slotIds]
/// names.
///
/// Refuses, returning [chain] unchanged, when [slotIds] does not name exactly
/// that rack's modules — see [fxOrderGroups] for why — or when the order
/// would split the rack's path modules ([fxEntryPaths]) into more runs.
List<TrackEffect> fxOrderRackModules(
  List<TrackEffect> chain,
  String rackId,
  List<String> slotIds,
) {
  final group = fxChainGroups(chain)
      .where((g) => g.rack?.id == rackId)
      .firstOrNull;
  if (group == null) return chain;
  final modules = group.entries;
  final byId = {for (final fx in modules) fx.slotId ?? '': fx};
  if (byId.length != modules.length || byId.containsKey('')) return chain;
  if (slotIds.length != modules.length ||
      slotIds.toSet().length != slotIds.length ||
      !slotIds.every(byId.containsKey)) {
    return chain;
  }
  if (_pathRuns([for (final id in slotIds) byId[id]!]) > _pathRuns(modules)) {
    return chain;
  }
  return fxSetGroupChannels(
    [
      ...chain.sublist(0, group.start),
      for (final id in slotIds) byId[id]!,
      ...chain.sublist(group.end),
    ],
    group.start,
    group.end,
    group.channels,
  );
}

/// The rack in [chain] built from the factory preset [presetId]: the first
/// rack whose every module carries that preset id, or `null` when there is
/// none.
///
/// Adding that preset again is a re-add of this rack, not a second copy of it.
FxChainGroup? fxRackFromPreset(List<TrackEffect> chain, String presetId) {
  for (final group in fxChainGroups(chain)) {
    if (!group.isRack) continue;
    if (group.entries.every(
      (fx) => fx is BuiltInEffect && fx.presetId == presetId,
    )) {
      return group;
    }
  }
  return null;
}

/// Returns [chain] with every module of the rack [rackId] renamed to [name].
///
/// The name lives on each entry, so a rename rewrites the run. The rack's
/// [FxRack.id] does not change, which is what keeps a binding that names this
/// rack pointing at it across the rename.
List<TrackEffect> fxRenameRack(
  List<TrackEffect> chain,
  String rackId,
  String name,
) => [
  for (final fx in chain)
    if (fx.rack?.id == rackId)
      _withRack(fx, fx.rack!.copyWith(name: name))
    else
      fx,
];

/// Returns [chain] with the rack [rackId] switched on or off as a whole
/// (#1711), or `null` when [chain] holds no such rack.
///
/// Only the rack's own switch ([FxRack.bypassed]) changes: every module keeps
/// its own, so off then on is exactly where the rack started, whoever pressed
/// it and however a hold or a Released value replays it.
List<TrackEffect>? fxWithRackEnabled(
  List<TrackEffect> chain,
  String rackId, {
  required bool enabled,
}) {
  final group = fxChainGroups(chain)
      .where((g) => g.rack?.id == rackId)
      .firstOrNull;
  if (group == null) return null;
  final rack = group.rack!.copyWith(bypassed: !enabled);
  return [
    for (final (i, fx) in chain.indexed)
      if (i < group.start || i >= group.end) fx else _withRack(fx, rack),
  ];
}

/// The one rack [chain] is, end to end, or `null` when it is empty, holds a
/// standalone effect, or holds more than one rack.
///
/// Such a chain IS its rack to the player: its picture is the rack's, and a
/// binding to the whole chain is named by the rack.
FxRack? fxSoleRack(List<TrackEffect> chain) {
  if (chain.isEmpty) return null;
  final rack = chain.first.rack;
  if (rack == null) return null;
  return chain.every((fx) => fx.rack?.id == rack.id) ? rack : null;
}

/// Returns [chain] without the group starting at [start] and ending at [end].
///
/// Removing a rack takes all of its modules; removing one module of a rack
/// leaves the others and the rack itself. Both are the same list splice, which
/// is why there is one function rather than two.
List<TrackEffect> fxRemoveRange(List<TrackEffect> chain, int start, int end) {
  if (start < 0 || end > chain.length || start >= end) return chain;
  var result = [...chain.sublist(0, start), ...chain.sublist(end)];
  for (final group in fxChainGroups(chain)) {
    if (!group.isRack || group.end <= start || group.start >= end) continue;
    final removedStart = start > group.start ? start : group.start;
    final removedEnd = end < group.end ? end : group.end;
    final remaining = group.length - (removedEnd - removedStart);
    if (remaining == 0) continue;
    final nextStart = group.start < start ? group.start : start;
    result = fxSetGroupChannels(
      result,
      nextStart,
      nextStart + remaining,
      group.channels,
    );
  }
  return result;
}

/// Returns [chain] as one rack called [name], with [art], sounding as it did.
/// Its first rack keeps its identity, so what is assigned to it still is.
///
/// A chain one rack cannot hold stays as it is: a rack sits on one side of the
/// loop player, and has one input choice, before its first effect, and one
/// level, balance and output choice, after its last.
List<TrackEffect> fxNamed(List<TrackEffect> chain, String name, {String? art}) {
  if (chain.isEmpty) return chain;
  final sole = fxSoleRack(chain);
  if (sole != null) {
    final rack = FxRack(
      id: sole.id,
      name: name,
      art: art,
      bypassed: sole.bypassed,
    );
    return [for (final fx in chain) fx.inRack(rack)];
  }
  final groups = fxChainGroups(chain);
  for (final group in groups) {
    final channels = group.channels;
    final fits = FxChannels(
      input: group.start == 0 ? channels.input : FxChannelInput.stereo,
      output: group.end == chain.length
          ? channels.output
          : FxChannelOutput.stereo,
      placement: group.end == chain.length ? channels.placement : 0,
      level: group.end == chain.length ? channels.level : 1,
    );
    if (group.placement != chain[0].placement ||
        channels != fits ||
        (!group.audible && !channels.isDefault)) {
      return chain;
    }
  }
  final rack = FxRack(
    id: chain.map((fx) => fx.rack?.id).nonNulls.firstOrNull ?? SlotIds.mint(),
    name: name,
    art: art,
  );
  return [
    for (final fx in chain)
      _withEnabled(fx.inRack(rack), enabled: fx.effectiveEnabled),
  ];
}

/// Returns [chain] with [added] (one or more new entries) put before the entry
/// at [at], reading the chain as one line of pedals whatever its racks.
///
/// Between two modules of one rack, or anywhere in a chain that is one
/// sounding rack end to end ([fxSoleRack]), they join that rack, and sound
/// there ([_opened]). Anywhere else they stay as they are. They take the
/// placement of the entry before them, else the one after, so no rack ends up
/// on both sides of the loop player.
List<TrackEffect> fxInsertAt(
  List<TrackEffect> chain,
  int at,
  List<TrackEffect> added,
) {
  if (at < 0 || at > chain.length || added.isEmpty) return chain;
  final before = at > 0 ? chain[at - 1] : null;
  final after = at < chain.length ? chain[at] : null;
  final shared = before?.rack != null && before?.rack?.id == after?.rack?.id
      ? before!.rack
      : null;
  // At either end of a silent rack they stay out of it, so it keeps its switch
  // and level for when the player switches it on.
  final sole = fxChainGroups(chain).firstOrNull?.audible ?? false
      ? fxSoleRack(chain)
      : null;
  final joined = shared ?? sole;
  return _putAt(
    joined == null ? chain : _opened(chain, joined.id),
    at,
    added,
    rack: joined?.copyWith(bypassed: false),
    placement: (before ?? after)?.placement,
    keepRacks: true,
  );
}

/// Returns [chain] with the entry [slotId] moved so that [to] entries stand
/// before it, reading the chain as one line of pedals whatever its racks.
///
/// It sounds, or not, as it did, and so does everything else: a rack's switch
/// and level are not passed on to an entry that joins it ([_opened]), and one
/// that leaves a rack that is off is off by its own switch.
///
/// Between two modules of one rack it joins that rack. Beside a module of its
/// own rack it stays in it, and the only module of a rack takes the rack along.
/// Anywhere else it becomes a single effect. It keeps its placement beside an
/// entry of the same one, and otherwise takes its neighbour's.
///
/// Returns [chain] itself when nothing would move.
List<TrackEffect> fxMoveEntry(List<TrackEffect> chain, String slotId, int to) {
  final from = chain.indexWhere((fx) => fx.slotId == slotId);
  if (from < 0 || to < 0 || to >= chain.length || to == from) return chain;
  final moved = chain[from];
  var rest = fxRemoveRange(chain, from, from + 1);
  final before = to > 0 ? rest[to - 1] : null;
  final after = to < rest.length ? rest[to] : null;
  final home = moved.rack;
  final alone = home == null || !rest.any((fx) => fx.rack?.id == home.id);
  var rack = before?.rack != null && before?.rack?.id == after?.rack?.id
      ? before!.rack
      : alone || home.id == before?.rack?.id || home.id == after?.rack?.id
      ? home
      : null;
  final stays = rack?.id == home?.id;
  if (rack != null && !stays) {
    rest = _opened(rest, rack.id);
    rack = rack.copyWith(bypassed: false);
  }
  final own = stays
      ? moved
      : _withEnabled(moved, enabled: moved.effectiveEnabled);
  final beside = {?before?.placement, ?after?.placement};
  return _putAt(
    rest,
    to,
    // A rack's own channel handling stays with the rest of the rack.
    [if (alone) own else _withChannels(own, FxChannels.defaults)],
    rack: rack,
    // A rack sits on one side of the loop player.
    placement: rack != null && rack.id != home?.id
        ? before!.placement
        : beside.contains(moved.placement)
        ? moved.placement
        : beside.firstOrNull,
  );
}

/// [chain] with the rack [rackId] ready for an entry from outside it, sounding
/// as it did.
///
/// A silent rack is switched on with its modules off by their own switches,
/// and without its channel handling: the engine applies that while any module
/// is on, so it would start with the entry that joins. A rack that sounds is
/// left as it is.
List<TrackEffect> _opened(List<TrackEffect> chain, String rackId) {
  final group = fxChainGroups(chain)
      .where((g) => g.rack?.id == rackId)
      .firstOrNull;
  if (group == null || group.audible) return chain;
  final rack = group.rack!.copyWith(bypassed: false);
  return fxSetGroupChannels(
    [
      for (final (i, fx) in chain.indexed)
        if (i < group.start || i >= group.end)
          fx
        else
          _withEnabled(_withRack(fx, rack), enabled: false),
    ],
    group.start,
    group.end,
    FxChannels.defaults,
  );
}

/// [chain] with [added] before [at], in [rack] and at [placement] when given.
/// With no [rack] they are single effects, or stay in their own racks when
/// [keepRacks].
/// The rack keeps its channel handling, and its path modules one section.
List<TrackEffect> _putAt(
  List<TrackEffect> chain,
  int at,
  List<TrackEffect> added, {
  required FxRack? rack,
  required FxPlacement? placement,
  bool keepRacks = false,
}) {
  final group = rack == null
      ? null
      : fxChainGroups(chain).where((g) => g.rack?.id == rack.id).firstOrNull;
  final next = [
    ...chain.sublist(0, at),
    for (final fx in added)
      _withPlacement(
        rack == null && !keepRacks
            ? fx.inRack(null)
            : fx.inRack(rack ?? fx.rack),
        placement ?? fx.placement,
      ),
    ...chain.sublist(at),
  ];
  if (group == null) return next;
  final end = group.end + added.length;
  return fxSetGroupChannels(
    [
      ...next.sublist(0, group.start),
      ...fxKeepPathsTogether(next.sublist(group.start, end)),
      ...next.sublist(end),
    ],
    group.start,
    end,
    group.channels,
  );
}

/// Returns [chain] with [entry] in the place of the entry [slotId]: in its
/// rack, at its placement, with its channel handling. The rack's path modules
/// stay one section. In a silent rack it sounds, alone and without the rack's
/// level ([_opened]). [chain] itself when it holds no such entry.
List<TrackEffect> fxSwapEntry(
  List<TrackEffect> chain,
  String slotId,
  TrackEffect entry,
) {
  final at = chain.indexWhere((fx) => fx.slotId == slotId);
  if (at < 0) return chain;
  final from = switch (chain[at].rack) {
    final rack? => _opened(chain, rack.id),
    null => chain,
  };
  final old = from[at];
  return _putAt(
    fxRemoveRange(from, at, at + 1),
    at,
    [_withChannels(entry, old.channels)],
    rack: old.rack,
    placement: old.placement,
  );
}

/// Returns [before], a chain as it was, for an undo of an edit that made it
/// [after], when it is [now].
///
/// An entry still in [now] keeps its present settings and power, and a group
/// its present switch, level and pan, so a pedal pressed or a control turned
/// since then is not undone with the edit. A switch or level that is still as
/// the edit left it goes back to what it was in [before].
List<TrackEffect> fxRestored(
  List<TrackEffect> before,
  List<TrackEffect> now, {
  required List<TrackEffect> after,
}) {
  final left = {for (final fx in after) ?fx.slotId: fx};
  final leftRacks = {for (final fx in after) ?fx.rack?.id: fx.rack!};
  final leftGroups = {for (final g in fxChainGroups(after)) fxGroupId(g): g};
  final live = {for (final fx in now) ?fx.slotId: fx};
  final racks = {
    for (final fx in now)
      if (fx.rack case final rack?
          when rack.bypassed != leftRacks[rack.id]?.bypassed)
        rack.id: rack,
  };
  final channels = {
    for (final g in fxChainGroups(now))
      if (g.channels != leftGroups[fxGroupId(g)]?.channels) fxGroupId(g): g,
  };
  TrackEffect present(TrackEffect fx) {
    final current = live[fx.slotId];
    if (current == null) return fx;
    return current.enabled == left[fx.slotId]?.enabled
        ? _withEnabled(current, enabled: fx.enabled)
        : current;
  }

  var result = [
    for (final fx in before)
      _withChannels(
        _withPlacement(
          present(
            fx,
          ).inRack(fx.rack?.copyWith(bypassed: racks[fx.rack?.id]?.bypassed)),
          fx.placement,
        ),
        fx.channels,
      ),
  ];
  for (final group in fxChainGroups(result)) {
    if (channels[fxGroupId(group)]?.channels case final present?) {
      result = fxSetGroupChannels(result, group.start, group.end, present);
    }
  }
  return result;
}

/// Returns [chain] with the group at [from] moved to position [to], counting
/// in GROUPS rather than entries.
///
/// A move is refused, returning [chain] unchanged, when it would carry a group
/// across the Pre/Post boundary: the accepted design states that reorder moves
/// an effect within its stage, and that the explicit placement switch is what
/// moves it between them.
List<TrackEffect> fxMoveGroup(List<TrackEffect> chain, int from, int to) {
  final groups = fxChainGroups(chain);
  if (from < 0 || from >= groups.length) return chain;
  if (to < 0 || to >= groups.length) return chain;
  if (from == to) return chain;
  if (groups[from].placement != groups[to].placement) return chain;
  final reordered = [...groups];
  reordered.insert(to, reordered.removeAt(from));
  return [for (final g in reordered) ...g.entries];
}

/// Returns [chain] with the module at index [from] of the rack [rackId] moved
/// to index [to] inside that same rack.
///
/// The rack's own position in the chain does not change, and neither does any
/// other group: a module can only move among its own rack's pedals. A move
/// that would split the rack's path modules ([fxEntryPaths]) into more runs
/// is refused, returning [chain] unchanged.
List<TrackEffect> fxMoveWithinRack(
  List<TrackEffect> chain,
  String rackId,
  int from,
  int to,
) {
  final group = fxChainGroups(chain)
      .where((g) => g.rack?.id == rackId)
      .firstOrNull;
  if (group == null) return chain;
  final modules = [...group.entries];
  if (from < 0 || from >= modules.length) return chain;
  if (to < 0 || to >= modules.length) return chain;
  if (from == to) return chain;
  modules.insert(to, modules.removeAt(from));
  if (_pathRuns(modules) > _pathRuns(group.entries)) return chain;
  return fxSetGroupChannels(
    [...chain.sublist(0, group.start), ...modules, ...chain.sublist(group.end)],
    group.start,
    group.end,
    group.channels,
  );
}

/// Returns [chain] with the group spanning `[start, end)` carrying [channels]
/// as the accepted design reads them around a whole rack.
///
/// The mirror of [FxChainGroup.channels]: the input choice lands on the first
/// module, the output choice, balance and level on the last, and every module
/// in between is reset to defaults so the rack stays transparent between its
/// own pedals. A one-entry group takes all four, which is exactly what the
/// single-effect editor writes.
List<TrackEffect> fxSetGroupChannels(
  List<TrackEffect> chain,
  int start,
  int end,
  FxChannels channels,
) {
  if (start < 0 || end > chain.length || start >= end) return chain;
  return [
    for (var i = 0; i < chain.length; i++)
      if (i < start || i >= end)
        chain[i]
      else
        _withChannels(
          chain[i],
          FxChannels(
            input: i == start ? channels.input : FxChannelInput.stereo,
            output: i == end - 1 ? channels.output : FxChannelOutput.stereo,
            placement: i == end - 1 ? channels.placement : 0,
            level: i == end - 1 ? channels.level : 1,
          ),
        ),
  ];
}

/// The per-entry channel writes that carry [channels] onto [group], keyed by
/// their index in the whole chain.
///
/// The editing counterpart of [fxSetGroupChannels]: a player moving the rack's
/// Balance touches ONE entry, so the surface issues the one per-entry write the
/// repository already has rather than pushing the whole chain on every frame of
/// a drag. At most two writes — the first module's input side and the last
/// module's output side — and none at all when nothing changed.
///
/// It does not reset the modules in between, because nothing puts anything
/// there: a rack's middle modules are created at defaults and only
/// [fxSetGroupChannels] ever writes them. A test pins the two agreeing.
Map<int, FxChannels> fxGroupChannelWrites(
  FxChainGroup group,
  FxChannels channels,
) {
  final writes = <int, FxChannels>{};
  final first = group.chain[group.start].channels;
  if (first.input != channels.input) {
    writes[group.start] = first.copyWith(input: channels.input);
  }
  final last = writes[group.end - 1] ?? group.chain[group.end - 1].channels;
  if (last.output != channels.output ||
      last.placement != channels.placement ||
      last.level != channels.level) {
    writes[group.end - 1] = last.copyWith(
      output: channels.output,
      placement: channels.placement,
      level: channels.level,
    );
  }
  return writes;
}

/// Returns [chain] with every entry of the group spanning `[start, end)` moved
/// to [placement], landing at the END of that stage.
///
/// A rack moves as one thing: the accepted switch is a property of the
/// instance, not of a module inside it, so leaving half a rack behind would
/// split it across the loop player.
///
/// To the stage's END, in the accepted design's own words, rather than staying
/// where it stood: reorder is what arranges a stage, and a switch that dropped
/// an instance into the middle of the other stage would be reordering it too.
/// Identity, channels and parameters ride along untouched.
List<TrackEffect> fxSetGroupPlacement(
  List<TrackEffect> chain,
  int start,
  int end,
  FxPlacement placement,
) {
  if (start < 0 || end > chain.length || start >= end) return chain;
  final moved = [
    for (var i = start; i < end; i++) _withPlacement(chain[i], placement),
  ];
  final rest = [...chain.sublist(0, start), ...chain.sublist(end)];
  final same = [
    for (final fx in rest)
      if (fx.placement == placement) fx,
  ];
  final other = [
    for (final fx in rest)
      if (fx.placement != placement) fx,
  ];
  return placement == FxPlacement.pre
      ? [...same, ...moved, ...other]
      : [...other, ...same, ...moved];
}

TrackEffect _withEnabled(TrackEffect fx, {required bool enabled}) =>
    switch (fx) {
      BuiltInEffect() => fx.copyWith(enabled: enabled),
      PluginEffect() => fx.copyWith(enabled: enabled),
    };

TrackEffect _withRack(TrackEffect fx, FxRack rack) => switch (fx) {
  BuiltInEffect() => fx.copyWith(rack: rack),
  PluginEffect() => fx.copyWith(rack: rack),
};

TrackEffect _withChannels(TrackEffect fx, FxChannels channels) => switch (fx) {
  BuiltInEffect() => fx.copyWith(channels: channels),
  PluginEffect() => fx.copyWith(channels: channels),
};

TrackEffect _withPlacement(TrackEffect fx, FxPlacement placement) =>
    switch (fx) {
      BuiltInEffect() => fx.copyWith(placement: placement),
      PluginEffect() => fx.copyWith(placement: placement),
    };
