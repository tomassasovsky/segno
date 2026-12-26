import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/local_storage_client.dart';
import 'package:path_provider_linux/path_provider_linux.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_linux/shared_preferences_linux.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:xdg_directories/xdg_directories.dart';

/// Where a write fails, in the order it goes.
enum _Step { create, write, flush, rename }

/// The drive under the store: real files, with failures on request.
final class _Drive extends IOOverrides {
  _Step? failAt;

  /// Fails reads without touching the content.
  bool failReads = false;

  /// Holds each write until completed.
  Completer<void>? gate;
  int writes = 0;

  void check(_Step step, String path) {
    if (failAt == step) {
      throw FileSystemException(
        '${step.name} failed',
        path,
        const OSError('No space left on device', 28),
      );
    }
  }

  @override
  File createFile(String path) => _DriveFile(this, super.createFile(path));
}

class _DriveFile extends Fake implements File {
  new(this._drive, this._file);

  final _Drive _drive;
  final File _file;

  @override
  String get path => _file.path;

  @override
  Directory get parent => _file.parent;

  @override
  Future<Uint8List> readAsBytes() {
    if (_drive.failReads) {
      throw FileSystemException(
        'read failed',
        path,
        const OSError('Input/output error', 5),
      );
    }
    return _file.readAsBytes();
  }

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    expect(flush, isTrue, reason: 'the bytes must be on the drive');
    _drive.writes++;
    await _drive.gate?.future;
    _drive.check(_Step.create, path);
    if (_drive.failAt == _Step.write) {
      await _file.writeAsBytes(bytes.sublist(0, bytes.length ~/ 2));
    }
    _drive.check(_Step.write, path);
    await _file.writeAsBytes(bytes, flush: flush);
    _drive.check(_Step.flush, path);
    return this;
  }

  @override
  Future<File> rename(String newPath) async {
    _drive.check(_Step.rename, path);
    return await _file.rename(newPath);
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _file.delete(recursive: recursive);
}

final Matcher _notSaved = throwsA(isA<KeyValueStoreException>());

void main() {
  late Directory root;
  late File file;
  late List<String> log;
  late List<String> synced;
  late _Drive drive;

  setUp(() {
    root = Directory.systemTemp.createTempSync('segno_settings');
    file = File('${root.path}/shared_preferences.json');
    log = [];
    synced = [];
    drive = _Drive();
  });

  tearDown(() => root.deleteSync(recursive: true));

  JsonFileKeyValueStore open() => JsonFileKeyValueStore(
    directory: () async => root,
    syncDirectory: (path) async => synced.add(path),
    log: log.add,
  );

  Future<T> onDrive<T>(Future<T> Function() body) =>
      IOOverrides.runWithIOOverrides(body, drive);

  List<String> names() =>
      [for (final entry in root.listSync()) entry.uri.pathSegments.last]
        ..sort();

  group('values', () {
    test('every type survives a new store', () async {
      final store = open();
      await store.setInt('int', 480);
      await store.setDouble('double', -6.5);
      await store.setDouble('whole', 2);
      await store.setBool('bool', value: true);
      await store.setString('string', 'Guitarra ñ "1"\n🎸');

      for (final each in [store, open()]) {
        expect(await each.getInt('int'), 480);
        expect(await each.getDouble('double'), -6.5);
        expect(await each.getDouble('whole'), 2.0);
        expect(await each.getBool('bool'), isTrue);
        expect(await each.getString('string'), 'Guitarra ñ "1"\n🎸');
        expect(await each.getInt('absent'), isNull);
      }
    });

    test('an int reads as a double; other mismatches throw', () async {
      final store = open();
      await store.setInt('value', 3);

      expect(await store.getDouble('value'), 3.0);
      await expectLater(store.getString('value'), throwsA(isA<TypeError>()));
    });

    test('an int over an equal double is stored as an int', () async {
      final store = open();
      await store.setDouble('value', 1);
      await store.setInt('value', 1);

      expect(await open().getInt('value'), 1);
    });

    test('remove and clear', () async {
      final store = open();
      await store.setInt('a', 1);
      await store.setInt('b', 2);

      await store.remove('a');
      expect(await open().getInt('a'), isNull);
      expect(await open().getInt('b'), 2);

      await store.clear();
      expect(await open().getInt('b'), isNull);
    });

    test('a number JSON cannot hold fails alone', () async {
      final store = open();
      final bad = store.setDouble('bad', double.nan);
      final good = store.setInt('good', 1);

      await expectLater(bad, throwsArgumentError);
      await good;
      expect(await open().getInt('good'), 1);
    });
  });

  group('the file of shared_preferences_linux', () {
    late Directory home;
    late SharedPreferencesAsync plugin;
    late SharedPreferencesAsyncLinux platform;

    /// The plugin and the store, both with the plugin's own path logic.
    JsonFileKeyValueStore openDefault({PathProviderLinux? paths}) {
      platform = SharedPreferencesAsyncLinux();
      if (paths != null) platform.pathProvider = paths;
      // As the app registers it on Linux.
      PathProviderPlatform.instance = platform.pathProvider;
      SharedPreferencesAsyncPlatform.instance = platform;
      plugin = SharedPreferencesAsync();
      return JsonFileKeyValueStore(syncDirectory: (_) async {}, log: log.add);
    }

    setUp(() {
      home = Directory('${root.path}/share')..createSync();
      xdgEnvironmentOverride = (name) =>
          name == 'XDG_DATA_HOME' ? home.path : null;
      addTearDown(() => xdgEnvironmentOverride = null);
    });

    final segno = PathProviderLinux.private(
      applicationId: 'segno',
      executableName: 'homescreen',
    );

    test('is read, every type of it', () async {
      final store = openDefault(paths: segno);
      await plugin.setInt('int', 480);
      await plugin.setDouble('double', 2);
      await plugin.setBool('bool', false);
      await plugin.setString('string', 'ñ 🎸');
      await plugin.setStringList('list', ['a', 'b']);

      expect(await store.getInt('int'), 480);
      expect(await store.getDouble('double'), 2.0);
      expect(await store.getBool('bool'), isFalse);
      expect(await store.getString('string'), 'ñ 🎸');
    });

    test('is written byte for byte as the plugin writes it', () async {
      final store = openDefault(paths: segno);
      await plugin.setInt('int', 480);
      await plugin.setDouble('double', 2);
      await plugin.setString('string', 'ñ "🎸"');
      await plugin.setStringList('list', ['a', 'b']);
      final file = File('${home.path}/segno/shared_preferences.json');
      final before = file.readAsBytesSync();

      await store.setBool('bool', value: true);
      await store.remove('bool');

      expect(file.readAsBytesSync(), before);
    });

    test('is read by the plugin after a rollback', () async {
      final store = openDefault(paths: segno);
      await store.setInt('int', 480);
      await store.setDouble('double', 2);
      await store.setBool('bool', value: true);
      await store.setString('string', 'ñ 🎸');

      expect(await plugin.getInt('int'), 480);
      expect(await plugin.getDouble('double'), 2.0);
      expect(await plugin.getBool('bool'), isTrue);
      expect(await plugin.getString('string'), 'ñ 🎸');
    });

    test('is found where the plugin puts it by default', () async {
      final store = openDefault();
      await plugin.setInt('int', 480);

      expect(await store.getInt('int'), 480);
    }, skip: Platform.isLinux ? false : 'the default path is only on Linux');
  });

  group('a failed write', () {
    for (final step in _Step.values) {
      test('at ${step.name} throws and changes nothing', () async {
        await onDrive(() async {
          final store = open();
          await store.setInt('kept', 1);
          await store.setString('name', 'old');
          final before = file.readAsBytesSync();

          drive.failAt = step;
          await expectLater(store.setString('name', 'new'), _notSaved);
          await expectLater(store.setInt('added', 2), _notSaved);
          await expectLater(store.remove('kept'), _notSaved);
          await expectLater(store.clear(), _notSaved);

          expect(file.readAsBytesSync(), before);
          expect(names(), ['shared_preferences.json']);
          expect(await store.getString('name'), 'old');
          expect(await store.getInt('added'), isNull);
          expect(await store.getInt('kept'), 1);

          drive.failAt = null;
          await store.setString('name', 'new');
          expect(await open().getString('name'), 'new');
          expect(await open().getInt('added'), isNull);
        });
      });
    }

    test('on a folder that takes no files', () async {
      final store = open();
      await store.setInt('a', 1);
      // A folder in the way of the second file: a real failure to create it.
      final inTheWay = Directory('${file.path}.part')..createSync();
      File('${inTheWay.path}/x').createSync();

      await expectLater(store.setInt('a', 2), _notSaved);
      expect(await store.getInt('a'), 1);
      expect(await open().getInt('a'), 1);
    });

    test('is logged once until a write succeeds', () async {
      await onDrive(() async {
        final store = open();
        drive.failAt = _Step.write;
        await expectLater(store.setInt('a', 1), _notSaved);
        await expectLater(store.setInt('a', 2), _notSaved);
        expect(log, [contains('No space left on device')]);

        drive.failAt = null;
        await store.setInt('a', 3);
        expect(log, hasLength(2));
      });
    });

    // The mix stops the audio when it cannot put the old value back.
    test('lets the old value be put back', () async {
      await onDrive(() async {
        final store = open();
        await store.setString('mix', 'old');

        drive.failAt = _Step.write;
        await expectLater(store.setString('mix', 'new'), _notSaved);
        await store.setString('mix', 'old');
        await store.remove('absent');

        // Also when it shares its write with a change that fails.
        final other = store.setInt('other', 1);
        final restored = store.setString('mix', 'old');
        await expectLater(other, _notSaved);
        await restored;
      });
    });

    test('of the folder entry does not undo the change', () async {
      final store = JsonFileKeyValueStore(
        directory: () async => root,
        syncDirectory: (path) async => throw FileSystemException('no', path),
        log: log.add,
      );
      await store.setInt('a', 1);

      expect(await store.getInt('a'), 1);
      expect(await open().getInt('a'), 1);
    });
  });

  group('changes at once', () {
    test('share a write, and end when it is on the drive', () async {
      await onDrive(() async {
        final store = open();
        drive.gate = Completer();
        var ended = 0;
        final first = store.setInt('first', 0).then((_) => ended++);
        while (drive.writes == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        final rest = [
          for (var i = 0; i < 100; i++)
            store.setInt('fader', i).then((_) => ended++),
          store.setInt('other', 5).then((_) => ended++),
        ];
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(ended, 0);
        expect(file.existsSync(), isFalse);

        drive.gate!.complete();
        await first;
        await Future.wait(rest);

        expect(drive.writes, 2);
        expect(synced, [root.path, root.path]);
        expect(await open().getInt('first'), 0);
        expect(await open().getInt('fader'), 99);
        expect(await open().getInt('other'), 5);
      });
    });

    test('a read sees the changes asked for before it', () async {
      final store = open();
      final write = store.setInt('a', 1);
      expect(await store.getInt('a'), 1);
      await write;
    });
  });

  group('an unreadable file', () {
    for (final (name, content) in [
      ('cut off', '{"a":1,"b":"tw'),
      ('empty', ''),
      ('a list', '[1,2]'),
      ('not text', '\u0000\u0000'),
    ]) {
      test('that is $name is kept aside', () async {
        file.writeAsStringSync(content);

        final store = open();
        expect(await store.getInt('a'), isNull);
        expect(log.join(), contains('shared_preferences.unreadable-1.json'));

        await store.setInt('a', 2);
        expect(await open().getInt('a'), 2);
        expect(
          File('${root.path}/shared_preferences.unreadable-1.json')
              .readAsStringSync(),
          content,
        );
      });
    }

    test('that is not UTF-8 is kept aside', () async {
      file.writeAsBytesSync([...utf8.encode('{"a":"'), 0xC3]);
      expect(await open().getInt('a'), isNull);
      expect(names(), ['shared_preferences.unreadable-1.json']);
    });

    test('never replaces one kept aside before', () async {
      for (final content in ['{one', '{two', '{three']) {
        file.writeAsStringSync(content);
        await open().getInt('a');
      }
      expect(names(), [
        for (var i = 1; i <= 3; i++) 'shared_preferences.unreadable-$i.json',
      ]);
      expect(
        File('${root.path}/shared_preferences.unreadable-1.json')
            .readAsStringSync(),
        '{one',
      );
    });

    test('that cannot be moved is never written over', () async {
      await onDrive(() async {
        file.writeAsStringSync('{cut');
        drive.failAt = _Step.rename;

        final store = open();
        expect(await store.getInt('a'), isNull);
        await expectLater(store.setInt('a', 1), _notSaved);
        expect(file.readAsStringSync(), '{cut');

        drive.failAt = null;
        await store.setInt('a', 1);
        expect(names(), [
          'shared_preferences.json',
          'shared_preferences.unreadable-1.json',
        ]);
      });
    });
  });

  test('a read error is not an empty store, and the file stays', () async {
    await onDrive(() async {
      await open().setInt('a', 1);
      final before = file.readAsBytesSync();

      drive.failReads = true;
      final store = open();
      await expectLater(store.getInt('a'), _notSaved);
      await expectLater(store.setInt('b', 2), _notSaved);
      expect(file.readAsBytesSync(), before);
      expect(names(), ['shared_preferences.json']);

      drive.failReads = false;
      expect(await store.getInt('a'), 1);
      await store.setInt('b', 2);
      expect(await open().getInt('a'), 1);
    });
  });

  test('a fresh store always reads what was saved', () async {
    await onDrive(() async {
      final random = Random(303);
      final saved = <String, Object>{};
      var store = open();
      var failures = 0;

      for (var round = 0; round < 400; round++) {
        drive.failAt = random.nextInt(3) == 0
            ? _Step.values[random.nextInt(_Step.values.length)]
            : null;
        if (random.nextInt(20) == 0) store = open();

        // The changes of a round are asked for at once. All that change
        // something fail together, or none does.
        final before = Map.of(saved);
        final asked = <(String?, Object?, Future<bool>)>[];
        for (var i = 0; i <= random.nextInt(4); i++) {
          final key = 'key${random.nextInt(6)}';
          final change = switch (random.nextInt(12)) {
            0 => (null, null, store.clear()),
            1 || 2 => (key, null, store.remove(key)),
            final kind => switch (kind % 4) {
              0 => (key, round, store.setInt(key, round)),
              1 => (key, round / 4, store.setDouble(key, round / 4)),
              2 => (key, true, store.setBool(key, value: true)),
              _ => (key, 'v$round', store.setString(key, 'v$round')),
            },
          };
          asked.add((
            change.$1,
            change.$2,
            change.$3.then(
              (_) => true,
              onError: (Object error) {
                expect(error, isA<KeyValueStoreException>());
                return false;
              },
            ),
          ));
        }
        for (final (key, value, done) in asked) {
          if (!await done) {
            failures++;
            continue;
          }
          if (key == null) {
            saved.clear();
          } else if (value == null) {
            saved.remove(key);
          } else {
            saved[key] = value;
          }
        }

        // A round that failed left what was there: what it says it saved was
        // there already.
        if (drive.failAt != null) {
          expect(saved, before, reason: 'round $round');
        }
        final onDisk = file.existsSync()
            ? jsonDecode(file.readAsStringSync())
            : <String, Object?>{};
        expect(onDisk, saved, reason: 'round $round');
        final fresh = open();
        for (var i = 0; i < 6; i++) {
          final key = 'key$i';
          for (final each in [store, fresh]) {
            final read = switch (saved[key]) {
              int() => await each.getInt(key),
              double() => await each.getDouble(key),
              bool() => await each.getBool(key),
              _ => await each.getString(key),
            };
            expect(read, saved[key], reason: 'round $round, $key');
          }
        }
      }
      expect(failures, greaterThan(50));
      expect(log.where((line) => line.contains('unreadable')), isEmpty);
    });
  });
}
