import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:settings_repository/settings_repository.dart';

/// The tuner's appliance preferences: the A4 reference and the input it
/// listens to. Not Session state: loading a Session keeps them (#1229).
class TunerPreferences extends Equatable {
  /// Creates a set of tuner preferences.
  const new({
    this.referenceHz = SettingsRepository.tunerReferenceDefaultHz,
    this.input = -1,
  });

  /// Concert A in Hz, within 420–460.
  final int referenceHz;

  /// The stored hardware input, or `-1` for the first one available.
  final int input;

  /// Whether a step of the reference would leave the 420–460 Hz range.
  bool atLimit(int delta) {
    final next = referenceHz + delta;
    return next < SettingsRepository.tunerReferenceMinHz ||
        next > SettingsRepository.tunerReferenceMaxHz;
  }

  /// Returns a copy with the given fields replaced.
  TunerPreferences copyWith({int? referenceHz, int? input}) => TunerPreferences(
    referenceHz: referenceHz ?? this.referenceHz,
    input: input ?? this.input,
  );

  @override
  List<Object?> get props => [referenceHz, input];
}

/// Owns the tuner preferences for the reading (`TunerCubit`) and the foot
/// Tuner (Control): one live value, written through. Changes that arrive
/// during a write are written together after it, and a failed write restores
/// the value that is stored.
class TunerSettings {
  /// Creates the owner over [_settings].
  new({required this._settings});

  final SettingsRepository _settings;
  final _changes = StreamController<TunerPreferences>.broadcast(sync: true);
  TunerPreferences _live = const TunerPreferences();
  bool _closed = false;

  late final _reference = _StoredValue(
    _live.referenceHz,
    read: () => _live.referenceHz,
    write: (hz) => _set(_live.copyWith(referenceHz: hz)),
    save: _settings.saveTunerReferenceHz,
  );
  late final _input = _StoredValue(
    _live.input,
    read: () => _live.input,
    write: (input) => _set(_live.copyWith(input: input)),
    save: _settings.saveTunerInput,
  );

  /// The current preferences: the stored ones once [load] has run, else the
  /// defaults.
  TunerPreferences get live => _live;

  /// Every change of [live], including a restore after a failed write.
  Stream<TunerPreferences> get changes => _changes.stream;

  /// Reads the stored preferences once.
  Future<void> load() async {
    final reference = await _settings.loadTunerReferenceHz();
    final input = await _settings.loadTunerInput();
    _reference.stored = reference;
    _input.stored = input;
    _set(TunerPreferences(referenceHz: reference, input: input));
  }

  /// Sets the A4 reference, clamped to 420–460 Hz. Completes false, with the
  /// stored value restored, when the write fails.
  Future<bool> setReference(int hz) async =>
      !_closed &&
      await _reference.set(
        hz.clamp(
          SettingsRepository.tunerReferenceMinHz,
          SettingsRepository.tunerReferenceMaxHz,
        ),
      );

  /// Sets the input the tuner listens to (`-1` for the first available).
  /// Completes false, with the stored value restored, when the write fails.
  Future<bool> setInput(int input) async =>
      !_closed && await _input.set(input < 0 ? -1 : input);

  void _set(TunerPreferences next) {
    if (_closed || next == _live) return;
    _live = next;
    _changes.add(next);
  }

  /// Stops publishing changes.
  Future<void> close() {
    _closed = true;
    return _changes.close();
  }
}

/// One stored number behind a live one.
class _StoredValue {
  new(
    this.stored, {
    required this.read,
    required this.write,
    required this.save,
  });

  /// What the store holds.
  int stored;

  final int Function() read;
  final void Function(int value) write;
  final Future<void> Function(int value) save;

  Future<bool>? _saving;

  /// Makes [value] live and stores it. A change during a save joins it: the
  /// latest value is written next, and all of them complete with one answer.
  Future<bool> set(int value) {
    write(value);
    if (_saving case final saving?) return saving;
    if (value == stored) return Future.syncValue(true);
    return _saving = _save().whenComplete(() => _saving = null);
  }

  Future<bool> _save() async {
    try {
      while (read() != stored) {
        final next = read();
        await save(next);
        stored = next;
      }
      return true;
    } on Object {
      write(stored);
      return false;
    }
  }
}
