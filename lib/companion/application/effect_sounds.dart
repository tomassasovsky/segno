import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/shelf_pedal.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:settings_repository/settings_repository.dart';

/// The pedals and the sounds a board can get: the ready-made ones and those
/// the player saved.
class EffectSounds {
  /// Creates [EffectSounds]. It reads nothing before [follow] or [find].
  new({required this._settings, required this._catalogue, required this._log});

  /// How long after something was shown the saved sounds are read again.
  /// Nothing says that they changed, and reading them is a look in memory.
  static const _again = Duration(seconds: 1);

  final SettingsRepository _settings;
  final FxCatalogueRepository _catalogue;
  final LogSink _log;

  final _changes = StreamController<void>.broadcast();
  final _infos = <AppLocalizations, ShelfInfo>{};

  /// The ready-made sounds, or null until they are read.
  FxCatalogue? _readyMade;
  Future<void>? _reading;
  String? _savedText;
  List<FxUserPreset> _saved = const [];
  bool _failed = false;
  bool _following = false;
  Timer? _next;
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

  /// Reads the ready-made sounds once, and the saved ones now and a moment
  /// after each call.
  void follow() {
    if (_closed) return;
    if (!_following) {
      _following = true;
      unawaited(_readReadyMade());
      unawaited(_readSaved());
    }
    _next ??= Timer(_again, () {
      _next = null;
      unawaited(_readSaved());
    });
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

  Future<void> _readSaved() async {
    try {
      final text = await _settings.loadFxUserPresets();
      if (text == _savedText) return;
      _savedText = text;
      _saved = FxUserPreset.decodeAll(text);
      _changed();
    } on Object catch (error, stack) {
      // It is tried again each second.
      if (!_failed) {
        _log.error('companion saved sounds', error: error, stack: stack);
      }
      _failed = true;
    }
  }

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
    await _readSaved();
    for (final saved in _saved) {
      if (saved.id == id) return FxSavedChoice(saved);
    }
    return null;
  }

  /// What the console calls [chain].
  SoundName nameOf(List<TrackEffect> chain) =>
      SoundName.of(chain, _readyMade ?? FxCatalogue.empty, _saved);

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
        for (final saved in _saved) _sound(saved.id, saved.name, saved.entries),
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
    _next?.cancel();
    await _changes.close();
  }
}

/// The name of the drawing of [entry]. The app draws a plain box for one it
/// does not know, which is what a plugin and an effect without a pedal get.
String effectLook(TrackEffect entry) =>
    fxEntryArt(entry, live: false)?.look ?? 'Plugin';
