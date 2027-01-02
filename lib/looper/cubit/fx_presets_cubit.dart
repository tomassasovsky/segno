import 'dart:math' as math;

import 'package:bloc/bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:settings_repository/settings_repository.dart';

/// The preset called [name] among [presets], or `null`.
///
/// Case-insensitive, because the accepted collision question is about a name
/// the player will read back: two presets differing only in case would be two
/// rows a player cannot tell apart.
///
/// A function over the state rather than a method on the cubit: a cubit's
/// public methods change state, and this one only asks a question about it.
FxUserPreset? fxPresetNamed(List<FxUserPreset> presets, String name) {
  final folded = name.trim().toLowerCase();
  for (final preset in presets) {
    if (preset.name.toLowerCase() == folded) return preset;
  }
  return null;
}

/// Another saved sound has the name that one was to get.
class FxPresetNameTaken implements Exception {
  /// Creates an [FxPresetNameTaken].
  const new();
}

/// The player's saved sounds: what "Save preset" writes and what My presets
/// lists (accepted design, "Adding, arranging and saving effects").
///
/// One owner for the saved list, because several surfaces touch it: the two
/// editors and the companion app save into it, the library recalls from it,
/// and My presets renames and deletes in it. A second copy would let them
/// disagree about what is saved.
///
/// The whole list is rewritten on every change. It is a handful of small
/// records, and rewriting it whole is what makes a delete and a rename the
/// same one write as a save.
class FxPresetsCubit({required final SettingsRepository _settings})
    extends Cubit<List<FxUserPreset>> {
  /// Creates an [FxPresetsCubit].
  this : super(const []);

  Future<void>? _loadFuture;
  Future<void> _writeTail = Future<void>.value();

  /// Restores the saved list.
  Future<void> load() => _loadFuture ??= _restore();

  Future<void> _restore() async {
    final encoded = await _settings.loadFxUserPresets();
    final presets = FxUserPreset.decodeAll(encoded);
    if (!isClosed && presets.isNotEmpty) emit(presets);
  }

  /// Saves [entries] under [name].
  ///
  /// The preset [replacing], which has that name, keeps its identity, its name
  /// and its place, and gets the entries. Instances of it in a chain are
  /// untouched. Without one it is a new preset. Throws an [FxPresetNameTaken]
  /// when another preset has the name.
  ///
  /// The entries are copied WITHOUT their rack, their slot ids or their
  /// placement: a saved sound is a definition, and those three are what make
  /// one instance of it distinct from the next. Recall mints fresh ones.
  Future<void> save({
    required String name,
    required List<TrackEffect> entries,
    String? art,
    String? replacing,
  }) => _write((current) {
    final same = fxPresetNamed(current, name);
    if (same != null && same.id != replacing) throw const FxPresetNameTaken();
    final preset = FxUserPreset(
      id: same?.id ?? SlotIds.mint(),
      name: same?.name ?? name.trim(),
      entries: _definition(entries),
      isRack: _isRack(entries),
      art: art,
    );
    return [
      for (final each in current)
        if (each == same) preset else each,
      if (same == null) preset,
    ];
  });

  /// Renames the preset [id]. The preset [replacing], which has that name,
  /// leaves the list in the same write. Throws an [FxPresetNameTaken] when
  /// another preset has it.
  Future<void> rename(String id, String name, {String? replacing}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    return _write((current) {
      final others = [
        for (final preset in current)
          if (preset.id != id) preset,
      ];
      // Deleted in the meantime: it takes the place of none.
      if (others.length == current.length) return current;
      final same = fxPresetNamed(others, trimmed);
      if (same != null && same.id != replacing) throw const FxPresetNameTaken();
      return [
        for (final preset in current)
          if (preset.id == id)
            preset.copyWith(name: trimmed)
          else if (preset != same)
            preset,
      ];
    });
  }

  /// Deletes the preset [id]. Effects already added from it are not affected.
  Future<void> remove(String id) => _write(
    (current) => [
      for (final preset in current)
        if (preset.id != id) preset,
    ],
  );

  /// Puts back [preset], which was removed, at its place [at]. Throws an
  /// [FxPresetNameTaken] when another preset has its name by now.
  Future<void> restore(FxUserPreset preset, {required int at}) =>
      _write((current) {
        if (fxPresetNamed(current, preset.name) != null) {
          throw const FxPresetNameTaken();
        }
        return [...current]..insert(math.min(at, current.length), preset);
      });

  /// Adds [sounds], read from a drive, to the saved list (`Add N from USB`).
  ///
  /// A sound whose name is new is appended with a fresh id. One whose name
  /// is already saved ([fxPresetNamed]) replaces that preset's entries,
  /// keeping its id and name, when [replaceSameNames]; otherwise it is left
  /// out. The view asks which before it calls this.
  Future<void> addFromDrive(
    List<FxUserPreset> sounds, {
    required bool replaceSameNames,
  }) => _write((current) {
    final next = [...current];
    for (final sound in sounds) {
      final name = sound.name.trim();
      if (name.isEmpty) continue;
      final same = fxPresetNamed(next, name);
      final copy = FxUserPreset(
        id: same?.id ?? SlotIds.mint(),
        name: same?.name ?? name,
        entries: _definition(sound.entries),
        isRack: _isRack(sound.entries),
        art: sound.art,
      );
      if (same == null) {
        next.add(copy);
      } else if (replaceSameNames) {
        next[next.indexOf(same)] = copy;
      }
    }
    return next;
  });

  /// An instance's entries as a DEFINITION: no rack, no slot ids, no
  /// placement. See [save].
  static List<TrackEffect> _definition(List<TrackEffect> entries) => [
    for (final fx in entries)
      switch (fx) {
        BuiltInEffect() => BuiltInEffect(
          type: fx.type,
          params: fx.params,
          enabled: fx.enabled,
          channels: fx.channels,
          module: fx.module,
          presetId: fx.presetId,
          variant: fx.variant,
          source: fx.source,
        ),
        PluginEffect() => PluginEffect(
          ref: fx.ref,
          paramValues: fx.paramValues,
          state: fx.state,
          name: fx.name,
          enabled: fx.enabled,
          channels: fx.channels,
          module: fx.module,
        ),
      },
  ];

  static bool _isRack(List<TrackEffect> entries) =>
      entries.length > 1 || (entries.isNotEmpty && entries.first.rack != null);

  Future<void> _write(List<FxUserPreset> Function(List<FxUserPreset>) change) {
    final result = _writeTail.then((_) async {
      await load();
      if (isClosed) return;
      final presets = change(state);
      await _settings.saveFxUserPresets(FxUserPreset.encodeAll(presets));
      if (!isClosed) emit(presets);
    });
    // One failed write does not poison later edits. The failed caller still
    // receives its error, while state remains the last durable list.
    _writeTail = result.then((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
