import 'dart:io';

import 'package:ableton_preset/src/ableton_preset.dart';
import 'package:ableton_preset/src/preset_reader.dart';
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

  /// The preset as read; null when the file could not be read.
  final AbletonPreset? preset;

  /// Why the file could not be read; null when [preset] was read.
  final AbletonPresetException? error;

  /// The preset's device; null when unreadable.
  String? get device => preset?.device;

  /// Whether the preset is one device or a rack; null when unreadable.
  PresetKind? get kind => preset?.kind;
}

/// The presets under one folder (a USB drive, Internal, or Live's own
/// `Ableton Live Devices`).
final class PresetLibrary {
  /// A library of [entries].
  const new(this.entries);

  /// Walks [root] and reads every `.adv` and `.adg` under it, each file
  /// once. Hidden files and folders (names starting with `.`, such as the
  /// `._` files macOS leaves on FAT drives) are skipped, and so are links,
  /// folders that cannot be listed, and entries a listing reports as an
  /// error; the rest of that folder is still walked. Entries come in path
  /// order.
  static Future<PresetLibrary> scan(Directory root) async {
    final entries = <LibraryEntry>[];
    await _walk(root, const [], entries);
    return PresetLibrary(entries);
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

  static Future<void> _walk(
    Directory directory,
    List<String> folders,
    List<LibraryEntry> entries,
  ) async {
    // A listing reports a folder it cannot open, or an entry it cannot
    // stat, as an error event and goes on; the entries it did list are
    // walked.
    final children = <FileSystemEntity>[];
    await directory
        .list(followLinks: false)
        .handleError(
          (Object _) {},
          test: (error) => error is FileSystemException,
        )
        .forEach(children.add);
    children.sort((a, b) => a.path.compareTo(b.path));
    for (final child in children) {
      final base = p.basename(child.path);
      if (base.startsWith('.')) continue;
      if (child is Directory) {
        // Shared by every entry in that folder, so no one can change it.
        await _walk(child, List.unmodifiable([...folders, base]), entries);
      } else if (child is File) {
        final extension = p.extension(base).toLowerCase();
        if (extension != '.adv' && extension != '.adg') continue;
        entries.add(await _entry(child, folders));
      }
    }
  }

  static Future<LibraryEntry> _entry(File file, List<String> folders) async {
    final name = p.basenameWithoutExtension(file.path);
    try {
      final preset = await AbletonPresetReader.read(file, folderPath: folders);
      return LibraryEntry(
        path: file.path,
        name: name,
        folderPath: folders,
        preset: preset,
      );
    } on AbletonPresetException catch (error) {
      return LibraryEntry(
        path: file.path,
        name: name,
        folderPath: folders,
        error: error,
      );
    }
  }
}
