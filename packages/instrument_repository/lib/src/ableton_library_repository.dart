import 'dart:async';
import 'dart:io';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:instrument_repository/src/models/ableton_library.dart';

/// Lists every preset file under a folder (`PresetLibrary.scan`).
typedef PresetScan = Future<PresetLibrary> Function(Directory root);

/// The Ableton section of the instruments' sound library (SEG-109): the Live
/// presets on Internal and on every mounted USB drive, read with [PresetScan]
/// and listed device, Live folder, preset.
///
/// Internal is read when the repository starts and on [rescan]; a drive
/// when it is mounted. A drive that goes takes its presets out of the
/// listing at once; an instrument that plays one of them keeps its values
/// and plays on.
class AbletonLibraryRepository {
  /// Reads Internal's presets under `internalRoot` and those of each drive
  /// [drives] lists (the readable mounted drives, on every change).
  new({
    required this._scan,
    required this._internalRoot,
    required Stream<List<DrivePresets>> drives,
  }) {
    _drives = drives.listen(_onDrives);
    unawaited(_read(const _Internal()));
  }

  final PresetScan _scan;
  final Future<String> Function() _internalRoot;
  late final StreamSubscription<List<DrivePresets>> _drives;
  final _libraries = StreamController<AbletonLibrary>.broadcast();

  /// The entries read from each place, by its key.
  final _entries = <Object, List<AbletonPresetEntry>>{};

  /// The mounted drives, by generation.
  var _mounted = <int, DrivePresets>{};

  /// Each place's latest read: an older one that finishes later is dropped.
  final _reads = <Object, int>{};
  var _readCount = 0;
  var _library = const AbletonLibrary();
  bool _disposed = false;

  /// The library now.
  AbletonLibrary get library => _library;

  /// Every change of [library].
  Stream<AbletonLibrary> get libraries => _libraries.stream;

  /// Reads Internal and every mounted drive again (presets were copied in).
  Future<void> rescan() => Future.wait([
    _read(const _Internal()),
    for (final drive in _mounted.values) _read(drive),
  ]);

  /// Stops following the drives.
  Future<void> dispose() async {
    _disposed = true;
    await _drives.cancel();
    await _libraries.close();
  }

  void _onDrives(List<DrivePresets> drives) {
    final next = {for (final d in drives) d.generation: d};
    final gone = _mounted.keys.where((g) => next[g] != _mounted[g]).toList();
    final added = [
      for (final d in drives)
        if (_mounted[d.generation] != d) d,
    ];
    _mounted = next;
    for (final generation in gone) {
      _entries.remove(generation);
      _reads.remove(generation);
    }
    if (gone.isNotEmpty) _publish();
    added.forEach(_read);
  }

  Future<void> _read(Object place) async {
    final key = switch (place) {
      DrivePresets(:final generation) => generation,
      _ => place,
    };
    final read = ++_readCount;
    _reads[key] = read;
    _publish();
    final where = place is DrivePresets
        ? place
        : InternalPresets(await _internalRoot());
    final found = await _scan(Directory(where.path));
    if (_disposed || _reads[key] != read) return;
    _reads.remove(key);
    _entries[key] = [
      for (final entry in found.entries)
        if (entry.preset case final preset?)
          AbletonPresetEntry(
            name: entry.name,
            device: preset.device,
            folderPath: entry.folderPath,
            place: where,
            path: entry.path,
            sound: abletonDevices[preset.device]?.soundOf(preset),
          ),
    ];
    _publish();
  }

  void _publish() {
    if (_disposed) return;
    final byDevice = <String, Map<String, List<AbletonPresetEntry>>>{};
    for (final entries in _entries.values) {
      for (final entry in entries) {
        ((byDevice[entry.device] ??= {})[entry.folder] ??= []).add(entry);
      }
    }
    int byPlace(AbletonPresetEntry a, AbletonPresetEntry b) {
      int rank(PresetPlace place) => switch (place) {
        InternalPresets() => -1,
        DrivePresets(:final generation) => generation,
      };
      final byName = a.name.compareTo(b.name);
      if (byName != 0) return byName;
      final byRank = rank(a.place).compareTo(rank(b.place));
      return byRank != 0 ? byRank : a.path.compareTo(b.path);
    }

    final devices =
        [
          for (final MapEntry(key: device, value: folders) in byDevice.entries)
            AbletonDeviceGroup(
              device: device,
              playable: abletonDevices.containsKey(device),
              folders: [
                for (final name in folders.keys.toList()..sort())
                  AbletonFolder(
                    name: name,
                    presets: List.unmodifiable(folders[name]!..sort(byPlace)),
                  ),
              ],
            ),
        ]..sort((a, b) {
          if (a.playable != b.playable) return a.playable ? -1 : 1;
          return a.device.compareTo(b.device);
        });
    final next = AbletonLibrary(
      devices: List.unmodifiable(devices),
      scanning: _reads.isNotEmpty,
    );
    if (next == _library) return;
    _library = next;
    _libraries.add(next);
  }
}

/// Internal's key among the places read.
final class _Internal {
  const new();
}
