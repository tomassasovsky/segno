import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ableton_preset/src/ableton_preset.dart';
import 'package:ableton_preset/src/drum_sampler_schema.dart';
import 'package:ableton_preset/src/hybrid_responses.dart';
import 'package:ableton_preset/src/impulse_schema.dart';
import 'package:ableton_preset/src/live_samples.dart';
import 'package:ableton_preset/src/live_wavetables.dart';
import 'package:ableton_preset/src/preset_reader.dart';
import 'package:ableton_preset/src/sampler_schema.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// One preset file in a library.
final class LibraryEntry {
  /// An entry for the file at [path].
  const new({
    required this.path,
    required this.name,
    required this.folderPath,
    this.preset,
    this.error,
  });

  /// The file's path.
  final String path;

  /// The preset's name (the file name without its extension).
  final String name;

  /// The folders between the library's root and the file, outermost first.
  final List<String> folderPath;

  /// The preset as read; null when the file could not be read. A rack is
  /// only named: its [AbletonPreset.rack] is null.
  final AbletonPreset? preset;

  /// Why the file could not be read; null when [preset] was read.
  final AbletonPresetException? error;

  /// The preset's device; null when unreadable.
  String? get device => preset?.device;

  /// Whether the preset is one device or a rack; null when unreadable.
  PresetKind? get kind => preset?.kind;
}

/// Thrown by [PresetLibrary.scan] when it was asked to stop: nothing it
/// read is returned.
final class PresetScanStopped implements Exception {
  /// A stopped scan.
  const new();
}

/// The presets under one folder (a USB drive, Internal, or Live's own
/// `Ableton Live Devices`).
final class PresetLibrary {
  /// A library of [entries].
  const new(this.entries);

  /// Folders a drive's or a system's own housekeeping keeps, never presets:
  /// Windows' recycle bins and restore data, and the folder `fsck` fills.
  /// Matched without regard to case.
  static const Set<String> systemFolders = {
    r'$recycle.bin',
    'recycler',
    'recycled',
    'system volume information',
    'lost+found',
    'found.000',
  };

  /// Whether the file named [name] is a preset.
  static bool isPreset(String name) =>
      const {'.adv', '.adg'}.contains(p.extension(name).toLowerCase());

  /// Walks [root] and reads every `.adv` and `.adg` under it, each file
  /// once. With [wavetablesInto], each of Live's wavetables found on the
  /// way ([LiveWavetables.nameOf]) is copied there ([LiveWavetables.keep]).
  /// With [samplesInto], each sample a preset found names
  /// ([AbletonPreset.sampleParts]) is copied there ([LiveSamples.keep])
  /// from the first folder of the walk that holds it at that place: one
  /// with a `Samples` folder in it (a copy of Live's Core Library), or
  /// [root].
  /// Hidden files and folders (names starting with `.`, such as the
  /// `._` files macOS leaves on FAT drives), [systemFolders], links,
  /// folders that cannot be listed, and entries a listing reports as an
  /// error are skipped; the rest of that folder is still walked. Entries
  /// come in path order.
  ///
  /// Each file is open only while its bytes are read, on this isolate; the
  /// bytes are unzipped and parsed on another, a batch at a time. [stopped]
  /// is asked before each listing, each file and each batch: once it says
  /// true the walk lets go of the folder it lists and throws
  /// [PresetScanStopped], holding nothing open. [stopRequested] completing
  /// does the same at once, even while a batch is being decoded: that
  /// batch's result is dropped. [filesRead] is called once the last file
  /// has been read, before the last batch is decoded, so the caller can let
  /// go of the folder's volume early; with [samplesInto], once the samples
  /// are copied.
  ///
  /// A rack is only named ([AbletonPreset.rack] is null), unless [keepsRack]
  /// says yes to what it holds: a library's racks hold over a million
  /// values. It is asked where the batch is decoded, so it must be able to
  /// go to another isolate.
  ///
  /// [runElsewhere] runs a batch's decoding; a new isolate unless a test
  /// gives another.
  static Future<PresetLibrary> scan(
    Directory root, {
    bool Function()? stopped,
    Future<void>? stopRequested,
    void Function()? filesRead,
    LiveWavetables? wavetablesInto,
    LiveSamples? samplesInto,
    bool Function(AbletonPreset rack)? keepsRack,
    @visibleForTesting DecodeRunner runElsewhere = _onNewIsolate,
  }) async {
    var asked = false;
    unawaited(stopRequested?.then((_) => asked = true));
    final walk = _Walk(
      () => asked || (stopped?.call() ?? false),
      stopRequested,
      runElsewhere,
      wavetablesInto,
      keepsRack,
    );
    await walk.folder(root, const []);
    if (samplesInto == null) {
      filesRead?.call();
      await walk.flush();
    } else {
      // The samples are copied from the folder once every preset is read.
      await walk.flush();
      await walk.keepSamples(root, samplesInto);
      filesRead?.call();
    }
    return PresetLibrary(List.unmodifiable(walk.entries));
  }

  /// Every preset file found, in path order.
  final List<LibraryEntry> entries;

  /// The readable entries grouped by device, each group in path order (so
  /// Live's folders stay together).
  Map<String, List<LibraryEntry>> get byDevice {
    final groups = <String, List<LibraryEntry>>{};
    for (final entry in entries) {
      final device = entry.device;
      if (device != null) (groups[device] ??= []).add(entry);
    }
    return groups;
  }
}

/// Runs [decode], a batch's decoding, away from the caller's isolate.
typedef DecodeRunner = Future<List<LibraryEntry>> Function(
  List<LibraryEntry> Function() decode,
);

Future<List<LibraryEntry>> _onNewIsolate(
  List<LibraryEntry> Function() decode,
) => Isolate.run(decode);

/// One file read, waiting to be decoded: its bytes, or why they could not
/// be read.
typedef _Read = ({
  String path,
  String name,
  List<String> folders,
  Uint8List? bytes,
  AbletonPresetException? error,
});

/// One walk of a library: what was found so far, and the files read but
/// not yet decoded.
final class _Walk {
  new(
    this._stopped,
    this._stopRequested,
    this._runElsewhere,
    this._wavetablesInto,
    this._keepsRack,
  );

  final bool Function() _stopped;
  final Future<void>? _stopRequested;
  final DecodeRunner _runElsewhere;
  final LiveWavetables? _wavetablesInto;
  final bool Function(AbletonPreset rack)? _keepsRack;
  final entries = <LibraryEntry>[];

  /// The folders of the walk that hold a `Samples` folder, in walk order.
  final _libraries = <Directory>[];
  final _pending = <_Read>[];
  var _pendingBytes = 0;

  /// The most files, and bytes, decoded in one batch.
  static const _batchFiles = 64;
  static const int _batchBytes = 8 << 20;

  void _check() {
    if (_stopped()) throw const PresetScanStopped();
  }

  Future<void> folder(Directory directory, List<String> folders) async {
    _check();
    // A listing reports a folder it cannot open, or an entry it cannot
    // stat, as an error event and goes on; the entries it did list are
    // walked. A stop ends the listing, which closes the folder.
    final children = <FileSystemEntity>[];
    await directory
        .list(followLinks: false)
        .handleError(
          (Object _) {},
          test: (error) => error is FileSystemException,
        )
        .takeWhile((_) => !_stopped())
        .forEach(children.add);
    _check();
    children.sort((a, b) => a.path.compareTo(b.path));
    if (children.any(
      (child) => child is Directory && p.basename(child.path) == 'Samples',
    )) {
      _libraries.add(directory);
    }
    for (final child in children) {
      final base = p.basename(child.path);
      if (base.startsWith('.')) continue;
      if (child is Directory) {
        if (PresetLibrary.systemFolders.contains(base.toLowerCase())) continue;
        // Shared by every entry in that folder, so no one can change it.
        await folder(child, List.unmodifiable([...folders, base]));
      } else if (child is File) {
        if (_wavetablesInto case final into?
            when LiveWavetables.nameOf(base) != null) {
          _check();
          await into.keep(child);
          continue;
        }
        if (!PresetLibrary.isPreset(base)) continue;
        await _file(child, folders);
      }
    }
  }

  Future<void> _file(File file, List<String> folders) async {
    _check();
    Uint8List? bytes;
    AbletonPresetException? error;
    try {
      bytes = await AbletonPresetReader.load(file);
    } on AbletonPresetException catch (failure) {
      error = failure;
    }
    _pending.add((
      path: file.path,
      name: p.basenameWithoutExtension(file.path),
      folders: folders,
      bytes: bytes,
      error: error,
    ));
    _pendingBytes += bytes?.length ?? 0;
    if (_pending.length >= _batchFiles || _pendingBytes >= _batchBytes) {
      await flush();
    }
  }

  /// Copies into [into] each sample the presets found name, from the first
  /// of the walk's libraries, or [root], that holds it.
  Future<void> keepSamples(Directory root, LiveSamples into) async {
    final places = <String>{
      for (final entry in entries)
        if (entry.preset case final preset?)
          for (final device in _devicesOf(preset)) ...[
            for (final part in device.sampleParts) ?part[samplerZonePlace]?.raw,
            for (final slot in [
              ...impulseSamples(device),
              ...drumSamplerSamples(device),
            ])
              ?slot[samplerZonePlace]?.raw,
            for (final place in hybridResponsePlaces)
              ?device.values[place]?.raw,
          ],
    };
    final libraries = [
      ..._libraries,
      if (!_libraries.any((library) => library.path == root.path)) root,
    ];
    for (final place in places) {
      final parts = LiveSamples.partsOf(place);
      if (parts == null) continue;
      for (final library in libraries) {
        _check();
        final file = File(p.joinAll([library.path, ...parts]));
        if (file.existsSync() && await into.keep(file, place)) break;
      }
    }
  }

  /// Decodes the files read so far, off this isolate.
  Future<void> flush() async {
    _check();
    if (_pending.isEmpty) return;
    final batch = List.of(_pending);
    _pending.clear();
    _pendingBytes = 0;
    final decoded = _decodeElsewhere(batch, _runElsewhere, _keepsRack);
    final stop = _stopRequested;
    // A stop does not wait for the batch: its result is dropped.
    entries.addAll(
      stop == null
          ? await decoded
          : await Future.any([
              decoded,
              stop.then<List<LibraryEntry>>(
                (_) => throw const PresetScanStopped(),
              ),
            ]),
    );
    _check();
  }
}

/// [batch] decoded by [run]. Kept apart from the walk, so the closure sent
/// to another isolate holds the batch and nothing else.
Future<List<LibraryEntry>> _decodeElsewhere(
  List<_Read> batch,
  DecodeRunner run,
  bool Function(AbletonPreset rack)? keepsRack,
) => run(() => [for (final read in batch) _decode(read, keepsRack)]);

/// [preset], or every device of a rack, racks inside it included.
Iterable<AbletonPreset> _devicesOf(AbletonPreset preset) sync* {
  final rack = preset.rack;
  if (rack == null) {
    yield preset;
    return;
  }
  for (final chain in [...rack.chains, ...rack.returns]) {
    for (final device in chain.devices) {
      yield* _devicesOf(device);
    }
  }
}

LibraryEntry _decode(_Read read, bool Function(AbletonPreset rack)? keepsRack) {
  if (read.bytes case final bytes?) {
    try {
      final preset = AbletonPresetReader.decode(
        bytes,
        name: read.name,
        folderPath: read.folders,
        rackContents: keepsRack != null,
      );
      return LibraryEntry(
        path: read.path,
        name: read.name,
        folderPath: read.folders,
        preset: preset.rack == null || (keepsRack?.call(preset) ?? false)
            ? preset
            : AbletonPreset(
                device: preset.device,
                kind: preset.kind,
                name: preset.name,
                folderPath: preset.folderPath,
                values: preset.values,
                unread: preset.unread,
              ),
      );
    } on AbletonPresetException catch (error) {
      return LibraryEntry(
        path: read.path,
        name: read.name,
        folderPath: read.folders,
        error: error,
      );
    }
  }
  return LibraryEntry(
    path: read.path,
    name: read.name,
    folderPath: read.folders,
    error: read.error,
  );
}
