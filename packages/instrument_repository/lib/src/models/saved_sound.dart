import 'dart:convert';

import 'package:equatable/equatable.dart';
import 'package:instrument_repository/src/models/ableton_library.dart';
import 'package:instrument_repository/src/models/sound.dart';

/// A sound saved from the instrument editor (Save as sound): a copy of what
/// an instrument played, listed in Choose a sound's Saved folder.
class SavedSound extends Equatable {
  /// Creates a [SavedSound].
  const new({required this.id, required this.name, required this.sound});

  /// Decodes [json]; throws [FormatException] when it is malformed.
  factory fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final sound = json['sound'];
    if (id is! String || name is! String || sound is! Map<String, dynamic>) {
      throw const FormatException('A saved sound needs an id, name and sound');
    }
    return SavedSound(id: id, name: name, sound: AbletonSound.fromJson(sound));
  }

  /// Its identity, kept when it is renamed.
  final String id;

  /// Its name in the list.
  final String name;

  /// What it plays.
  final AbletonSound sound;

  /// Its row in the library: the Saved folder's, at path `saved:<id>`.
  AbletonPresetEntry get entry => AbletonPresetEntry(
    name: name,
    device: sound.device,
    folderPath: const [AbletonFolder.savedFolder],
    place: const SavedPresets(),
    path: 'saved:$id',
    sound: sound,
  );

  /// Its stored form.
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'sound': sound.toJson(),
  };

  @override
  List<Object?> get props => [id, name, sound];
}

/// [sounds] as the settings store them.
String encodeSavedSounds(List<SavedSound> sounds) =>
    jsonEncode([for (final s in sounds) s.toJson()]);

/// The saved sounds in [record], oldest first; none for an absent record.
/// Throws [FormatException] when it is malformed.
List<SavedSound> decodeSavedSounds(String? record) {
  if (record == null) return const [];
  final list = jsonDecode(record);
  if (list is! List) {
    throw const FormatException('Saved sounds are a list');
  }
  return List.unmodifiable([for (final item in list) _savedSoundOf(item)]);
}

SavedSound _savedSoundOf(Object? item) {
  if (item is! Map<String, dynamic>) {
    throw const FormatException('A saved sound is an object');
  }
  return SavedSound.fromJson(item);
}
