import 'dart:convert';
import 'dart:io';

import 'package:ableton_preset/src/preset_library.dart';
import 'package:path/path.dart' as p;

/// What was made of a library of presets, saved so the presets need not be
/// read again while none of their files has changed.
///
/// Reading a whole library takes the console half a minute of one core; the
/// saved form takes it a moment.
final class LibraryIndex {
  /// The index saved at [path] by the app of [version]. One another version
  /// saved is not used: that version may have read a preset differently.
  const new({required this.path, required this.version});

  /// The file it is saved in.
  final String path;

  /// The app's version.
  final String version;

  /// Every preset file under [root] with its size and time of change, in
  /// path order, or null when a folder or a file cannot be looked at.
  static List<String>? stamp(Directory root) {
    final files = <String>[];
    void folder(Directory directory) {
      for (final child in directory.listSync(followLinks: false)) {
        final base = p.basename(child.path);
        if (base.startsWith('.')) continue;
        if (child is Directory) {
          if (PresetLibrary.systemFolders.contains(base.toLowerCase())) {
            continue;
          }
          folder(child);
        } else if (child is File && PresetLibrary.isPreset(base)) {
          final stat = child.statSync();
          files.add(
            '${p.relative(child.path, from: root.path)}|${stat.size}|'
            '${stat.modified.microsecondsSinceEpoch}',
          );
        }
      }
    }

    try {
      folder(root);
    } on FileSystemException {
      return null;
    }
    return files..sort();
  }

  /// What was saved for exactly [files] by this version, or null.
  Object? read(List<String> files) {
    try {
      final saved = jsonDecode(File(path).readAsStringSync());
      if (saved is! Map || saved['version'] != version) return null;
      final from = saved['files'];
      if (from is! List || from.length != files.length) return null;
      for (var i = 0; i < files.length; i++) {
        if (from[i] != files[i]) return null;
      }
      return saved['library'];
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Saves [library], a JSON value made from [files]. When the file cannot be
  /// written, the presets are only read again next time.
  void write(List<String> files, Object library) {
    try {
      // Written beside it and renamed, so a cut-short one never stands in.
      File('$path.part')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({'version': version, 'files': files, 'library': library}),
          flush: true,
        )
        ..renameSync(path);
    } on FileSystemException {
      return;
    }
  }
}
