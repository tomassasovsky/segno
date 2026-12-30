import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:instrument_repository/src/ableton_racks.dart';
import 'package:instrument_repository/src/models/ableton_library.dart';

/// Lists every preset file under a folder (`PresetLibrary.scan`). It
/// stops, throwing, once `stopped` says so or `stopRequested` completes,
/// and calls `filesRead` once it has read the last file.
typedef PresetScan = Future<PresetLibrary> Function(
  Directory root, {
  required bool Function() stopped,
  Future<void>? stopRequested,
  void Function()? filesRead,
  LiveWavetables? wavetablesInto,
  LiveSamples? samplesInto,
  bool Function(AbletonPreset rack)? keepsRack,
});

/// Where Internal's library is saved once read, or null to read it each time.
typedef SavedLibrary = Future<LibraryIndex?> Function();

/// Runs `work` and answers with its result: `Isolate.run`, or in place.
typedef WorkRunner = Future<R> Function<R>(FutureOr<R> Function() work);

Future<R> _inPlace<R>(FutureOr<R> Function() work) async => await work();

/// Where Live's wavetables are kept: those found on a drive are copied
/// there, and Wavetable reads them from there.
typedef KeptWavetables = Future<LiveWavetables> Function();

/// The wavetables Internal keeps, under its presets ([internalRoot], the
/// one the library is read with).
KeptWavetables internalWavetablesFolder(
  Future<String> Function() internalRoot,
) =>
    () async => LiveWavetables(Directory('${await internalRoot()}/Wavetables'));

/// Reads the wavetables [kept] holds, for `InstrumentRepository`'s
/// `wavetables`.
Future<Float32List?> Function(String name) internalWavetables(
  KeptWavetables kept,
) =>
    (name) async => await (await kept()).read(name);

/// Where the samples Live's presets play are kept: those a drive's presets
/// name are copied there, and Simpler and Sampler read them from there.
typedef KeptSamples = Future<LiveSamples> Function();

/// The samples Internal keeps: at their places in Live's Core Library
/// (`Samples/...`) under Internal's presets ([internalRoot], the one the
/// library is read with).
KeptSamples internalSamplesFolder(Future<String> Function() internalRoot) =>
    () async => LiveSamples(Directory(await internalRoot()));

/// Reads the samples [kept] holds, for `InstrumentRepository`'s `samples`.
Future<LiveSample?> Function(String place) internalSamples(KeptSamples kept) =>
    (place) async => await (await kept()).read(place);

/// A read of one drive that gives way to its eject: `stopRequested`
/// completes when the eject (or the drive going) asks the read to stop, and
/// `release` ends it. The storage owner's read that gives way.
typedef PresetDriveRead = ({
  Future<void> stopRequested,
  void Function() release,
});

/// Begins a [PresetDriveRead] of drive `generation`, or null when that
/// drive cannot be read now (being ejected, gone).
typedef BeginPresetDriveRead = PresetDriveRead? Function(int generation);

/// The Ableton section of the instruments' sound library (SEG-109): the Live
/// presets on Internal and on every mounted USB drive, read with [PresetScan]
/// and listed device, Live folder, preset.
///
/// Internal is read when the repository starts and on [rescan]; a drive
/// when it is mounted. A drive is read under a read that gives way to its
/// eject ([BeginPresetDriveRead]): an eject never fails because of it, the
/// walk stops as soon as the eject asks (or the drive leaves `drives`) and
/// lets go of the drive. A drive that goes takes its presets out of the
/// listing at once; an instrument that plays one of them keeps its values
/// and plays on. A read that fails lists no presets for that place and is
/// logged.
class AbletonLibraryRepository {
  /// Reads Internal's presets under `internalRoot` and those of each drive
  /// [drives] lists (the readable mounted drives, on every change).
  /// Each drive is read under a read [_beginDriveRead] begins; [_log]
  /// receives one line for each read that failed. Internal's presets are
  /// read and typed by [_runElsewhere], which `scan` must be able to go to,
  /// and saved in [_saved]: they are read again when one has changed.
  new({
    required this._scan,
    required this._internalRoot,
    required Stream<List<DrivePresets>> drives,
    required this._beginDriveRead,
    this._log,
    this._wavetables,
    this._samples,
    this._saved,
    this._runElsewhere = _inPlace,
  }) {
    _drives = drives.listen(_onDrives);
    unawaited(_read(const _Internal()));
  }

  final PresetScan _scan;
  final Future<String> Function() _internalRoot;
  final BeginPresetDriveRead _beginDriveRead;
  final void Function(String message)? _log;
  final KeptWavetables? _wavetables;
  final KeptSamples? _samples;
  final SavedLibrary? _saved;
  final WorkRunner _runElsewhere;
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

  /// Reads Internal and every mounted drive again (presets were copied in),
  /// whatever was saved of them.
  Future<void> rescan() => Future.wait([
    _read(const _Internal(), again: true),
    for (final drive in _mounted.values) _read(drive),
  ]);

  /// Where a drive's wavetables are copied; null when none are kept, or
  /// when Internal cannot be found (the drive is still listed).
  Future<LiveWavetables?> _keptWavetables() async {
    try {
      return await _wavetables?.call();
    } on FileSystemException {
      return null;
    }
  }

  /// Where a drive's samples are copied; null when none are kept, or when
  /// Internal cannot be found (the drive is still listed).
  Future<LiveSamples?> _keptSamples() async {
    try {
      return await _samples?.call();
    } on FileSystemException {
      return null;
    }
  }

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
    for (final drive in added) {
      unawaited(_read(drive));
    }
  }

  Future<void> _read(Object place, {bool again = false}) async {
    final key = switch (place) {
      DrivePresets(:final generation) => generation,
      _ => place,
    };
    final read = ++_readCount;
    _reads[key] = read;
    _publish();
    bool current() => !_disposed && _reads[key] == read;
    PresetDriveRead? hold;
    var stopAsked = false;
    try {
      if (place is DrivePresets) {
        hold = _beginDriveRead(place.generation);
        // Being ejected or gone: it leaves the listing on its own.
        if (hold == null) return;
        unawaited(hold.stopRequested.then((_) => stopAsked = true));
      }
      if (place is! DrivePresets) {
        final found = await _runElsewhere(
          _internalWork(
            _scan,
            InternalPresets(await _internalRoot()),
            await _saved?.call(),
            again: again,
          ),
        );
        if (current()) _entries[key] = found;
        return;
      }
      // The drive is let go once its last file is read, while the last
      // batch is still decoded, or once its samples are copied.
      final found = await _scan(
        Directory(place.path),
        stopped: () => stopAsked || !current(),
        stopRequested: hold?.stopRequested,
        filesRead: hold?.release,
        wavetablesInto: await _keptWavetables(),
        samplesInto: await _keptSamples(),
        keepsRack: playsRack,
      );
      if (!current()) return;
      final entries = <AbletonPresetEntry>[];
      for (final entry in found.entries) {
        final preset = entry.preset;
        if (preset == null) continue;
        entries.add(_entryOf(entry, preset, place));
        // A whole library takes long enough to hold up the screen: frames
        // and taps get their turn after each preset it types.
        if (abletonDevices.containsKey(preset.device) || preset.rack != null) {
          await Future<void>.delayed(Duration.zero);
          if (!current()) return;
        }
      }
      _entries[key] = entries;
    } on PresetScanStopped {
      // Asked to stop: an eject, the drive going, or a newer read.
    } on Object catch (error) {
      if (current()) {
        _entries.remove(key);
        _log?.call('Ableton presets: reading ${_nameOf(place)} failed: $error');
      }
    } finally {
      hold?.release();
      if (_reads[key] == read) _reads.remove(key);
      _publish();
    }
  }

  /// Reads and types every preset under [where]. The console keeps a whole
  /// library there, which held up the screen for its first ten seconds when
  /// it was typed beside it (SEG-251), so what comes of it is saved in
  /// [index], and used unless [again] asks for the files. Kept apart from
  /// [_read], so the work sent to another isolate holds these and nothing
  /// else.
  static Future<List<AbletonPresetEntry>> Function() _internalWork(
    PresetScan scan,
    InternalPresets where,
    LibraryIndex? index, {
    required bool again,
  }) => () async {
    final root = Directory(where.path);
    final files = index == null ? null : LibraryIndex.stamp(root);
    if (files != null && !again) {
      final saved = _entriesOf(index!.read(files), where);
      if (saved != null) return saved;
    }
    final found = await scan(root, stopped: () => false, keepsRack: playsRack);
    final entries = [
      for (final entry in found.entries)
        if (entry.preset case final preset?) _entryOf(entry, preset, where),
    ];
    // A file that could not be read this time may be next time.
    if (files != null &&
        !found.entries.any(
          (each) => each.error?.failure == PresetFailure.file,
        )) {
      index!.write(files, [for (final entry in entries) entry.toJson()]);
    }
    return entries;
  };

  /// The entries saved as [json], or null when it does not hold them.
  static List<AbletonPresetEntry>? _entriesOf(
    Object? json,
    InternalPresets where,
  ) {
    if (json is! List) return null;
    try {
      return [
        for (final entry in json)
          AbletonPresetEntry.fromJson(
            entry is Map<String, dynamic>
                ? entry
                : throw FormatException('Malformed preset', entry),
            where,
          ),
      ];
    } on FormatException {
      return null;
    }
  }

  static String _nameOf(Object place) => switch (place) {
    DrivePresets(:final generation) => 'drive $generation',
    _ => 'Internal',
  };

  static AbletonPresetEntry _entryOf(
    LibraryEntry entry,
    AbletonPreset preset,
    PresetPlace where,
  ) {
    final table = abletonDevices[preset.device];
    final rack = preset.kind == PresetKind.rack;
    final sound = rack ? soundOfRack(preset) : table?.soundOf(preset);
    return AbletonPresetEntry(
      name: entry.name,
      device: preset.device,
      folderPath: entry.folderPath,
      place: where,
      path: entry.path,
      sound: sound,
      unplayable: sound != null
          ? null
          : rack
          ? PresetUnplayable.rackNotSupported
          : table == null
          ? PresetUnplayable.deviceNotSupported
          : table.needsUnplayed(preset)
          ? PresetUnplayable.partNotSupported
          : PresetUnplayable.valuesUnreadable,
    );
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
        SavedPresets() => -2,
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
              playable:
                  abletonDevices.containsKey(device) ||
                  folders.values.any((each) => each.any((e) => e.playable)),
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
          return abletonDeviceName(a.device)
              .compareTo(abletonDeviceName(b.device));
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
