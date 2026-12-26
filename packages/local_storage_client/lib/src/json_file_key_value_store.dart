import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:local_storage_client/src/key_value_store.dart';
import 'package:path_provider/path_provider.dart';

/// The [KeyValueStore] on Linux: the JSON file `shared_preferences` keeps
/// there, in the same place and format, written so that it is never lost.
///
/// `shared_preferences_linux` rewrites that file in place, so a full drive or
/// a power cut leaves it empty or cut short, and it drops the write error.
/// Here a write goes to a second file, which replaces the first in one step
/// once it is on the drive.
///
/// A change holds at once and never fails for the drive's sake. It is written
/// within [writeDelay], and with the next change or every [retryDelay] while
/// the drive takes nothing.
///
/// Only one store may be open on a file at a time.
class JsonFileKeyValueStore extends KeyValueStore {
  /// Creates a [JsonFileKeyValueStore].
  ///
  /// `syncDirectory` makes a directory's entries durable, off this isolate.
  /// `log` is told of an unreadable file and of failing writes. `directory`
  /// replaces the application support directory in tests.
  new({
    required Future<void> Function(String path) syncDirectory,
    required this._log,
    Future<Directory> Function()? directory,
    // The parameter keeps its public name.
    // ignore: prefer_initializing_formals
  }) : _syncDirectory = syncDirectory,
       _directory = directory ?? getApplicationSupportDirectory;

  /// How long a change waits for others to share its write. A fader makes
  /// many a second, and each write waits for the drive.
  static const Duration writeDelay = Duration(milliseconds: 100);

  /// How long after a failed write the next try is, with no change before it.
  static const Duration retryDelay = Duration(seconds: 5);

  /// How long [save] and [flush] wait. A drive that hangs past it counts as
  /// one that refuses.
  static const Duration waitLimit = Duration(seconds: 4);

  /// The file's name without `.json`, as `shared_preferences_linux` has it.
  static const String _name = 'shared_preferences';

  final Future<void> Function(String path) _syncDirectory;
  final void Function(String message) _log;
  final Future<Directory> Function() _directory;

  File? _path;

  /// What the file holds; null until it has been read.
  Map<String, Object?>? _saved;
  Future<Map<String, Object?>>? _loading;

  /// The changes over [_saved] that are not on the drive; null removes a key.
  final Map<String, Object?> _unsaved = {};

  /// The [save] each key's value came from, while it can be refused.
  final Map<String, _Save> _from = {};

  /// The saves the drive has not answered.
  final Set<_Save> _saves = {};

  /// Whether the file's content is unreadable and still in its place.
  bool _damaged = false;

  /// Whether the last write failed. A full drive fails every one of them, so
  /// only the first is logged.
  bool _failing = false;

  /// The next write, and the next try after a failed one.
  Timer? _next;
  Timer? _retry;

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
  Future<void> setInt(String key, int value) => setAll({key: value});

  @override
  Future<void> setString(String key, String value) => setAll({key: value});

  @override
  Future<void> setBool(String key, {required bool value}) =>
      setAll({key: value});

  @override
  Future<void> setDouble(String key, double value) => setAll({key: value});

  @override
  Future<void> remove(String key) => setAll({key: null});

  /// Removes all values. Throws while the file cannot be read.
  @override
  Future<void> clear() async => await setAll({
    for (final key in {...(await _load()).keys, ..._unsaved.keys}) key: null,
  });

  @override
  Future<void> setAll(Map<String, Object?> values) async {
    for (final MapEntry(:key, :value) in values.entries) {
      // JSON has no such value, and every later write would fail with it.
      if (value is double && !value.isFinite ||
          value is! num? && value is! bool && value is! String) {
        throw ArgumentError.value(value, key, 'cannot be stored');
      }
    }
    values.keys.forEach(_from.remove);
    _change(values);
  }

  void _change(Map<String, Object?> values) {
    _unsaved.addAll(values);
    _next ??= Timer(writeDelay, () => _written().ignore());
  }

  /// Of saves that overlap on a key, a refused one leaves the value of the
  /// last that was not. A write that ends after its save was given up is
  /// followed by one with what the store has then.
  @override
  Future<void> save(Map<String, Object?> values) async {
    if (_saved == null) await _inTime(_load());
    // From here to the flush nothing else runs, so this is what it replaces.
    final save = _Save({
      for (final key in values.keys) key: (value: _now(key), from: _from[key]),
    });
    final changed = setAll(values);
    _saves.add(save);
    for (final key in values.keys) {
      _from[key] = save;
    }
    try {
      await changed;
      await flush();
    } on Object catch (error) {
      // What the file held already is saved, whatever failed beside it.
      if (error is KeyValueStoreException &&
          !values.keys.any(_unsaved.containsKey)) {
        return;
      }
      _putBack(save);
      rethrow;
    } finally {
      _saves.remove(save);
      _from.removeWhere((_, from) => from == save);
    }
  }

  /// Takes a refused [save]'s values out. A later change of a key stays, and
  /// a later save of it no longer has the refused value to go back to.
  void _putBack(_Save save) {
    final back = <String, Object?>{};
    for (final MapEntry(:key, value: old) in save.before.entries) {
      for (final later in _saves) {
        if (later.before[key]?.from == save) later.before[key] = old;
      }
      if (_from[key] != save) continue;
      back[key] = old.value;
      if (old.from case final from? when _saves.contains(from)) {
        _from[key] = from;
      }
    }
    if (back.isNotEmpty) _change(back);
  }

  @override
  Future<void> flush() => _inTime(_written());

  /// [answer], or a failure once the drive has had [waitLimit].
  Future<T> _inTime<T>(Future<T> answer) => answer.timeout(
    waitLimit,
    onTimeout: () => throw KeyValueStoreException(
      'the drive did not answer',
      TimeoutException(null, waitLimit),
    ),
  );

  /// Ends when every change made so far is in the file, or throws.
  Future<void> _written() {
    final write = _writes.then((_) => _write());
    _writes = write.then((_) {}, onError: (_) {});
    return write;
  }

  Future<Object?> _get(String key) async {
    if (!_unsaved.containsKey(key)) await _load();
    return _now(key);
  }

  Object? _now(String key) =>
      _unsaved.containsKey(key) ? _unsaved[key] : _saved?[key];

  /// Puts every change made so far in the file, or throws and tries again
  /// later.
  Future<void> _write() async {
    _next?.cancel();
    _retry?.cancel();
    _next = _retry = null;
    if (_unsaved.isEmpty) return;
    try {
      final saved = await _load();
      _unsaved.removeWhere((key, value) => _same(saved[key], value));
      if (_unsaved.isEmpty) return;
      final changes = {..._unsaved};
      await _replace(
        {...saved, ...changes}..removeWhere((_, value) => value == null),
      );
      _unsaved.removeWhere(
        (key, value) => changes.containsKey(key) && _same(changes[key], value),
      );
      if (_failing) _log('settings: saved again');
      _failing = false;
    } on Object catch (error, stack) {
      if (!_failing) _log('settings: not saved: $error');
      _failing = true;
      _retry = Timer(retryDelay, () => _written().ignore());
      Error.throwWithStackTrace(
        error is KeyValueStoreException
            ? error
            : KeyValueStoreException('the settings were not saved', error),
        stack,
      );
    }
  }

  /// An int and the double equal to it are two values in the file.
  static bool _same(Object? a, Object? b) => a == b && (a is int) == (b is int);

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
    return _path = File('${(await _directory()).path}/$_name.json');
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
    } on Exception catch (error, stack) {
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

/// A [JsonFileKeyValueStore.save] and what each key held before it, with the
/// save that value came from.
class _Save {
  new(this.before);

  final Map<String, ({Object? value, _Save? from})> before;
}
