import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/shelf_pedal.dart';
import 'package:segno/looper/model/sound_board.dart';

/// The pedals and the sounds a board can get: the ready-made ones and those
/// the player saved.
class EffectSounds {
  /// Creates [EffectSounds]. It reads nothing before [follow] or [find].
  new({required this._presets, required this._catalogue, required this._log}) {
    _saves = _presets.stream.listen((_) => _changed());
  }

  final FxPresetsCubit _presets;
  final FxCatalogueRepository _catalogue;
  final LogSink _log;

  late final StreamSubscription<void> _saves;
  final _changes = StreamController<void>.broadcast();
  final _infos = <AppLocalizations, ShelfInfo>{};

  /// The ready-made sounds, or null until they are read.
  FxCatalogue? _readyMade;
  Future<void>? _reading;
  bool _closed = false;

  /// Another number each time the sounds changed.
  int get version => _version;
  int _version = 0;

  /// Speaks when the sounds changed.
  Stream<void> get changes => _changes.stream;

  void _changed() {
    if (_closed) return;
    _version++;
    _infos.clear();
    _changes.add(null);
  }

  /// Reads the ready-made sounds, once.
  void follow() {
    if (!_closed) unawaited(_readReadyMade());
  }

  Future<void> _readReadyMade() => _reading ??= () async {
    try {
      _readyMade = await _catalogue.catalogue();
    } on Object catch (error, stack) {
      _log.error('companion ready-made sounds', error: error, stack: stack);
      _readyMade = FxCatalogue.empty;
    }
    _changed();
  }();

  /// The ready-made sound [id], or null when there is none or they are not
  /// read yet.
  FxLibraryChoice? readyMade(String id) {
    for (final preset in _readyMade?.presets ?? const <FxPreset>[]) {
      if (preset.id == id) return FxRackChoice(preset);
    }
    return null;
  }

  /// The ready-made or saved sound [id] as it is now, or null when there is
  /// none.
  Future<FxLibraryChoice?> find(String id) async {
    await _readReadyMade();
    if (readyMade(id) case final choice?) return choice;
    final mine = await saved(id);
    return mine == null ? null : FxSavedChoice(mine);
  }

  /// The sound [id] that the player saved, or null when there is none.
  Future<FxUserPreset?> saved(String id) async {
    await _presets.load();
    return _presets.state.where((saved) => saved.id == id).firstOrNull;
  }

  /// What the console calls [chain].
  SoundName nameOf(List<TrackEffect> chain) =>
      SoundName.of(chain, _readyMade ?? FxCatalogue.empty, _presets.state);

  /// The shelf in the language of [l10n], or null until the ready-made sounds
  /// are read.
  ShelfInfo? info(AppLocalizations l10n) {
    final readyMade = _readyMade;
    if (readyMade == null) return null;
    return _infos[l10n] ??= ShelfInfo(
      groups: [
        for (final kind in PedalKind.values)
          PedalGroup(
            name: _kindName(l10n, kind),
            pedals: [
              for (final look in kind.pedals)
                if (shelfPedal(look) case final pedal?)
                  PedalChoice(look: look, name: fxBlockName(l10n, pedal.entry)),
            ],
          ),
      ],
      families: [
        for (final family in readyMade.families)
          SoundFamily(
            name: family.name.replaceFirst(RegExp(r' Rack$'), ''),
            sounds: [
              for (final preset in family.presets)
                _sound(
                  preset.id,
                  preset.name,
                  fxRackEntries(preset, onlyEnabled: true),
                ),
            ],
          ),
      ],
      saved: [
        for (final saved in _presets.state)
          _sound(saved.id, saved.name, saved.entries),
      ],
    );
  }

  static SoundInfo _sound(String id, String name, List<TrackEffect> entries) =>
      SoundInfo(
        id: id,
        name: name.trim(),
        looks: [
          for (final entry in entries)
            LookInfo(look: effectLook(entry), on: entry.effectiveEnabled),
        ],
      );

  static String _kindName(AppLocalizations l10n, PedalKind kind) =>
      switch (kind) {
        PedalKind.drive => l10n.boardDrive,
        PedalKind.reverb => l10n.boardReverb,
        PedalKind.delay => l10n.boardDelay,
        PedalKind.movement => l10n.boardMovement,
        PedalKind.pitch => l10n.boardPitch,
        PedalKind.tone => l10n.boardTone,
        PedalKind.control => l10n.boardControl,
      };

  /// Reads nothing more.
  Future<void> close() async {
    _closed = true;
    await _saves.cancel();
    await _changes.close();
  }
}

/// The name of the drawing of [entry]. The app draws a plain box for one it
/// does not know, which is what a plugin and an effect without a pedal get.
String effectLook(TrackEffect entry) =>
    fxEntryArt(entry, live: false)?.look ?? 'Plugin';
