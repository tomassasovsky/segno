import 'package:equatable/equatable.dart';
import 'package:instrument_repository/src/models/saved_sound.dart';
import 'package:instrument_repository/src/models/sound.dart';

/// A place the library reads Live presets from.
sealed class PresetPlace extends Equatable {
  const new(this.path);

  /// The folder walked.
  final String path;
}

/// The console's own storage.
final class InternalPresets extends PresetPlace {
  /// Internal's presets folder at [path].
  const new(super.path);

  @override
  List<Object?> get props => [path];
}

/// The sounds saved from the instrument editor (Save as sound): kept in the
/// settings, not as files.
final class SavedPresets extends PresetPlace {
  /// The saved sounds' place.
  const new() : super('');

  @override
  List<Object?> get props => const [];
}

/// A mounted USB drive, walked from its root.
final class DrivePresets extends PresetPlace {
  /// The drive of attach [generation], labelled [label], mounted at [path].
  const new({
    required this.generation,
    required this.label,
    required String path,
  }) : super(path);

  /// The drive's attach generation: a replug is a new drive.
  final int generation;

  /// The label the user gave the drive (may be empty).
  final String label;

  @override
  List<Object?> get props => [generation, label, path];
}

/// The name Live shows for the device whose element in a preset is [device]
/// (`UltraAnalog` is Analog); the element's own name when it has no other.
String abletonDeviceName(String device) => switch (device) {
  'AudioEffectGroupDevice' => 'Audio Effect Rack',
  'DrumGroupDevice' => 'Drum Rack',
  'InstrumentGroupDevice' => 'Instrument Rack',
  'InstrumentImpulse' => 'Impulse',
  'InstrumentMeld' => 'Meld',
  'InstrumentVector' => 'Wavetable',
  'LoungeLizard' => 'Electric',
  'MidiEffectGroupDevice' => 'MIDI Effect Rack',
  'MultiSampler' => 'Sampler',
  'OriginalSimpler' => 'Simpler',
  'StringStudio' => 'Tension',
  'UltraAnalog' => 'Analog',
  _ => device,
};

/// Why an instrument cannot play a preset.
enum PresetUnplayable {
  /// This build does not play its device yet: "This device is not supported
  /// yet".
  deviceNotSupported,

  /// It is a rack holding a device this build does not play, or playing
  /// several side by side.
  rackNotSupported,

  /// Its device plays, but the preset uses a part of it this build does not
  /// have (Operator's older filters).
  partNotSupported,

  /// Its device plays, but the preset does not store every parameter in a
  /// form this build reads.
  valuesUnreadable,
}

/// One preset file the library found.
class AbletonPresetEntry extends Equatable {
  /// Creates an [AbletonPresetEntry].
  const new({
    required this.name,
    required this.device,
    required this.folderPath,
    required this.place,
    required this.path,
    this.sound,
    this.unplayable,
  }) : assert(
         (sound == null) != (unplayable == null),
         'a preset either plays or says why not',
       );

  /// Decodes [json], a preset found in [place]; throws [FormatException]
  /// when it is malformed.
  factory fromJson(Map<String, dynamic> json, PresetPlace place) {
    final why = json['unplayable'];
    final unplayable = PresetUnplayable.values.asNameMap()[why];
    if (json
        case {
          'name': final String name,
          'device': final String device,
          'folders': final List<dynamic> folders,
          'path': final String path,
        }
        when folders.every((folder) => folder is String)) {
      final sound = json['sound'];
      if ((sound is Map<String, dynamic>) != (unplayable == null)) {
        throw FormatException('Malformed preset', json);
      }
      return AbletonPresetEntry(
        name: name,
        device: device,
        folderPath: List.unmodifiable(folders.cast<String>()),
        place: place,
        path: path,
        sound: sound is Map<String, dynamic>
            ? AbletonSound.fromJson(sound)
            : null,
        unplayable: unplayable,
      );
    }
    throw FormatException('Malformed preset', json);
  }

  /// The JSON form, without [place].
  Map<String, dynamic> toJson() => {
    'name': name,
    'device': device,
    'folders': folderPath,
    'path': path,
    'sound': ?sound?.toJson(),
    'unplayable': ?unplayable?.name,
  };

  /// The preset's name as Live's browser shows it.
  final String name;

  /// Its device's element name (`Drift`; the rack's own for a rack).
  final String device;

  /// The folders between [place]'s root and the file, outermost first.
  final List<String> folderPath;

  /// Live's folder it sits in (`Bass`): the innermost of [folderPath], or
  /// empty at the place's root.
  String get folder => folderPath.isEmpty ? '' : folderPath.last;

  /// Where it was found.
  final PresetPlace place;

  /// The file.
  final String path;

  /// What an instrument plays from it, or null when this build cannot play
  /// it (a device it does not have, in a rack or on its own, or a preset
  /// missing a parameter). An instrument keeps these values: it plays on
  /// after the drive is removed.
  final AbletonSound? sound;

  /// Why an instrument cannot play it; null when it can.
  final PresetUnplayable? unplayable;

  /// Whether an instrument can play it.
  bool get playable => sound != null;

  @override
  List<Object?> get props => [
    name,
    device,
    folderPath,
    place,
    path,
    sound,
    unplayable,
  ];
}

/// One of Live's folders within a device: its presets, by name.
class AbletonFolder extends Equatable {
  /// Creates an [AbletonFolder].
  const new({required this.name, required this.presets, this.saved = false});

  /// The folder's name; empty for presets at a place's root, and
  /// [savedFolder] for the saved sounds.
  final String name;

  /// Whether it holds the sounds saved from the editor.
  final bool saved;

  /// The saved sounds' folder name: no folder Live writes starts with `:`.
  static const savedFolder = ':saved';

  /// Its presets from every place, by name, Internal's before a drive's.
  final List<AbletonPresetEntry> presets;

  @override
  List<Object?> get props => [name, presets, saved];
}

/// One device's presets, by Live folder.
class AbletonDeviceGroup extends Equatable {
  /// Creates an [AbletonDeviceGroup].
  const new({
    required this.device,
    required this.playable,
    required this.folders,
  });

  /// The device's element name (`Drift`); [abletonDeviceName] is the one to
  /// show.
  final String device;

  /// Whether this build plays the device; for racks, whether it plays any
  /// of these.
  final bool playable;

  /// Its folders, by name.
  final List<AbletonFolder> folders;

  @override
  List<Object?> get props => [device, playable, folders];
}

/// The Ableton section of the sound library: every preset found on Internal
/// and the mounted drives, device then Live folder then preset.
class AbletonLibrary extends Equatable {
  /// Creates an [AbletonLibrary].
  const new({this.devices = const [], this.scanning = false});

  /// The devices with presets: those this build plays first, each part by
  /// the name Live shows.
  final List<AbletonDeviceGroup> devices;

  /// Whether a place is being read; what it holds appears when it is done.
  final bool scanning;

  /// The group of [device], or null when no preset of it was found.
  AbletonDeviceGroup? byDevice(String device) =>
      devices.where((d) => d.device == device).firstOrNull;

  /// This library with [saved] listed too: each in a Saved folder first in
  /// its device, newest first; a device with only saved sounds is listed
  /// as one that plays.
  AbletonLibrary withSaved(List<SavedSound> saved) {
    if (saved.isEmpty) return this;
    final byDevice = <String, List<AbletonPresetEntry>>{};
    for (final s in saved.reversed) {
      (byDevice[s.sound.device] ??= []).add(s.entry);
    }
    AbletonFolder folderOf(List<AbletonPresetEntry> entries) => AbletonFolder(
      name: AbletonFolder.savedFolder,
      presets: List.unmodifiable(entries),
      saved: true,
    );
    final merged = [
      for (final group in devices)
        if (byDevice.remove(group.device) case final entries?)
          AbletonDeviceGroup(
            device: group.device,
            playable: group.playable,
            folders: [folderOf(entries), ...group.folders],
          )
        else
          group,
    ];
    return AbletonLibrary(
      devices: List.unmodifiable([
        for (final MapEntry(key: device, value: entries) in byDevice.entries)
          AbletonDeviceGroup(
            device: device,
            playable: true,
            folders: [folderOf(entries)],
          ),
        ...merged,
      ]),
      scanning: scanning,
    );
  }

  @override
  List<Object?> get props => [devices, scanning];
}
