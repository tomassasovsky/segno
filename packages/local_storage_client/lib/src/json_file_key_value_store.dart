import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:local_storage_client/src/key_value_store.dart';
import 'package:path_provider_linux/path_provider_linux.dart';

/// One change: `key` set to `value`, or removed when that is null. A null
/// `key` removes every value.
typedef _Change = ({String? key, Object? value, Completer<void> done});

/// The [KeyValueStore] on Linux: the JSON file `shared_preferences` keeps
/// there, in the same place and format, written so that it is never lost.
///
/// `shared_preferences_linux` rewrites that file in place, so a full drive or
/// a power cut leaves it empty or cut short, and it drops the write error.
/// Here a write goes to a second file, which replaces the first in one step
/// once it is on the drive, and a change that is not saved throws a
/// [KeyValueStoreException].
///
/// Only one store may be open on a file at a time.
class JsonFileKeyValueStore implements KeyValueStore {
  /// Creates a [JsonFileKeyValueStore].
  ///
  /// `syncDirectory` makes a directory's entries durable, off this isolate.
  /// `log` is told of an unreadable file and of failing writes. `directory`
  /// replaces the application support directory in tests.
  new({
    required Future<void> Function(String path) syncDirectory,
    required this._log,
    Future<String?> Function()? directory,
    // The parameter keeps its public name.
    // ignore: prefer_initializing_formals
  }) : _syncDirectory = syncDirectory,
       _directory = directory ?? PathProviderLinux().getApplicationSupportPath;

  /// The file's name without `.json`, as `shared_preferences_linux` has it.
  static const String _name = 'shared_preferences';

  final Future<void> Function(String path) _syncDirectory;
  final void Function(String message) _log;
  final Future<String?> Function() _directory;

  File? _path;

  /// What the file holds; null until it has been read.
  Map<String, Object?>? _saved;
  Future<Map<String, Object?>>? _loading;

  /// Whether the file's content is unreadable and still in its place.
  bool _damaged = false;

  /// Whether the last write failed. A full drive fails every one of them, so
  /// only the first is logged.
  bool _failing = false;

  /// The changes the next write takes.
  List<_Change> _waiting = [];

  /// Ends with the last write asked for so far, and never fails.
  Future<void> _writes = Future.value();

  @override
  Future<int?> getInt(String key) async => await _get(key) as int?;

  @override
  Future<String?> getString(String key) async => await _get(key) as String?;

  @override
  Future<bool?> getBool(String key) async => await _get(key) as bool?;

  @override
  Future<double?> getDouble(String key) async =>
      (await _get(key) as num?)?.toDouble();

  @override
  Future<void> setInt(String key, int value) => _change(key, value);

  @override
  Future<void> setString(String key, String value) => _change(key, value);

  @override
  Future<void> setBool(String key, {required bool value}) =>
      _change(key, value);

  @override
  Future<void> setDouble(String key, double value) async {
    // JSON has no such number, and the changes sharing the write would fail
    // with this one.
    if (!value.isFinite) throw ArgumentError.value(value, key, 'not finite');
    await _change(key, value);
  }

  @override
  Future<void> remove(String key) => _change(key, null);

  @override
  Future<void> clear() => _change(null, null);

  /// The value at [key], after the changes asked for before this.
  Future<Object?> _get(String key) async {
    await _writes;
    return (await _load())[key];
  }

  /// Adds a change to the next write. Changes asked for while one write runs
  /// share the one after it, so a dragged fader never queues up writes.
  Future<void> _change(String? key, Object? value) {
    final change = (key: key, value: value, done: Completer<void>());
    _waiting.add(change);
    if (_waiting.length == 1) _writes = _writes.then((_) => _write());
    return change.done.future;
  }

  Future<void> _write() async {
    var saved = const <String, Object?>{};
    // A change the file already holds is saved, whatever happens to the
    // others. Callers put the old value back after a failed save, and on a
    // full drive that must not fail too: the mix would stop the audio.
    bool holds(_Change change) => switch (change) {
      (key: null, value: _, done: _) => saved.isEmpty,
      (:final key?, value: null, done: _) => saved[key] == null,
      (:final key?, :final value?, done: _) =>
        saved[key] == value && (saved[key] is int) == (value is int),
    };

    var changes = const <_Change>[];
    try {
      try {
        saved = await _load();
      } finally {
        changes = _waiting;
        _waiting = [];
      }
      if (!changes.every(holds)) {
        final next = {...saved};
        for (final (:key, :value, done: _) in changes) {
          if (key == null) {
            next.clear();
          } else if (value == null) {
            next.remove(key);
          } else {
            next[key] = value;
          }
        }
        await _replace(next);
        if (_failing) _log('settings: saved again');
        _failing = false;
      }
      for (final change in changes) {
        change.done.complete();
      }
    } on Object catch (error, stack) {
      if (!_failing) _log('settings: not saved: $error');
      _failing = true;
      final failure = error is KeyValueStoreException
          ? error
          : KeyValueStoreException('the settings were not saved', error);
      for (final change in changes) {
        if (_saved != null && holds(change)) {
          change.done.complete();
        } else {
          change.done.completeError(failure, stack);
        }
      }
    }
  }

  /// Makes [next] the file's content, or throws and leaves the file as it was.
  Future<void> _replace(Map<String, Object?> next) async {
    final file = await _file();
    if (_damaged) await _setAside(file);
    final part = File('${file.path}.part');
    try {
      await part.writeAsBytes(utf8.encode(jsonEncode(next)), flush: true);
      await part.rename(file.path);
    } on Object {
      try {
        await part.delete();
      } on FileSystemException {
        // Never created, or it stays until the next write replaces it.
      }
      rethrow;
    }
    _saved = next;
    try {
      await _syncDirectory(file.parent.path);
    } on Object {
      // The rename stands; the filesystem commits it on its own.
    }
  }

  Future<File> _file() async {
    if (_path case final path?) return path;
    final directory = await _directory();
    if (directory == null) {
      throw const FileSystemException('there is no folder for the settings');
    }
    return _path = File('$directory/$_name.json');
  }

  /// What the file holds. A read that fails is tried again by the next call.
  Future<Map<String, Object?>> _load() async =>
      _saved ??
      await (_loading ??= _read().whenComplete(() => _loading = null));

  Future<Map<String, Object?>> _read() async {
    try {
      final file = await _file();
      try {
        return _saved = _decode(await file.readAsBytes());
      } on PathNotFoundException {
        return _saved = {};
      } on FormatException catch (error) {
        _log('settings: the file cannot be read, starting without it: $error');
        _damaged = true;
        try {
          await _setAside(file);
        } on FileSystemException catch (error) {
          // It stays where it is, and no write replaces it before it moved.
          _log('settings: the unreadable file could not be moved: $error');
        }
        return _saved = {};
      }
    } on FileSystemException catch (error, stack) {
      // The file may be good, so this is not an empty store.
      Error.throwWithStackTrace(
        KeyValueStoreException('the settings could not be read', error),
        stack,
      );
    }
  }

  static Map<String, Object?> _decode(List<int> bytes) =>
      switch (jsonDecode(utf8.decode(bytes))) {
        final Map<String, Object?> values => values,
        _ => throw const FormatException('not a map of settings'),
      };

  /// Renames the unreadable [file] to a name nothing has.
  Future<void> _setAside(File file) async {
    var number = 1;
    String aside() => '${file.parent.path}/$_name.unreadable-$number.json';
    while (FileSystemEntity.typeSync(aside(), followLinks: false) !=
        FileSystemEntityType.notFound) {
      number++;
    }
    await file.rename(aside());
    _damaged = false;
    _log('settings: the unreadable file is kept as ${aside()}');
  }
}
