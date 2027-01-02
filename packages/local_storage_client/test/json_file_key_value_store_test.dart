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

/// Where a write hangs: before each step, and at the folder entry, when the
/// new file is in place already.
enum _Hang { create, write, flush, rename, folder }

/// The drive under the store: real files, with failures on request.
final class _Drive extends IOOverrides {
  _Step? failAt;

  /// Fails reads without touching the content.
  bool failReads = false;

  /// Holds each write until completed.
  Completer<void>? gate;
  int writes = 0;

  /// The step that does not end, until [answer].
  _Hang? hangAt;
  Completer<void>? _hanging;

  /// Whether a write hangs now.
  bool get hangs => _hanging != null;

  Future<void> reach(_Hang step) async {
    if (hangAt == step) await (_hanging ??= Completer()).future;
  }

  void answer() {
    hangAt = null;
    _hanging?.complete();
    _hanging = null;
  }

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
    await _drive.reach(_Hang.create);
    _drive.check(_Step.create, path);
    if (_drive.failAt == _Step.write) {
      await _file.writeAsBytes(bytes.sublist(0, bytes.length ~/ 2));
    }
    _drive.check(_Step.write, path);
    if (_drive.hangAt == _Hang.write) {
      await _file.writeAsBytes(bytes.sublist(0, bytes.length ~/ 2));
      await _drive.reach(_Hang.write);
    }
    await _file.writeAsBytes(bytes, flush: flush);
    await _drive.reach(_Hang.flush);
    _drive.check(_Step.flush, path);
    return this;
  }

  @override
  Future<File> rename(String newPath) async {
    _drive.check(_Step.rename, path);
    await _drive.reach(_Hang.rename);
    return await _file.rename(newPath);
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _file.delete(recursive: recursive);
}

/// A timer that ends only when it is told to.
class _Wait implements Timer {
  new(this._run);

  final void Function() _run;

  @override
  bool isActive = true;

  void run() {
    isActive = false;
    _run();
  }

  @override
  void cancel() => isActive = false;

  @override
  int get tick => 0;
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

  JsonFileKeyValueStore open() {
    // A store that outlives its test must not write in the next one's folder.
    final directory = root;
    return JsonFileKeyValueStore(
      directory: () async => directory,
      syncDirectory: (path) async {
        synced.add(path);
        await drive.reach(_Hang.folder);
      },
      log: log.add,
    );
  }

  Future<T> onDrive<T>(Future<T> Function() body) =>
      IOOverrides.runWithIOOverrides(body, drive);

  /// Runs [body] with a function that waits for the drive to hang and ends
  /// every wait for it, as time does. Nothing else happens by time.
  Future<void> withoutTime(
    Future<void> Function(Future<void> Function() giveUp) body,
  ) async {
    final waits = <_Wait>[];
    Future<void> giveUp() async {
      while (!drive.hangs) {
        await Future<void>.delayed(Duration.zero);
      }
      for (final wait in [...waits]) {
        if (wait.isActive) wait.run();
      }
      waits.clear();
      await pumpEventQueue();
    }

    await runZoned(
      () => body(giveUp),
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, delay, run) {
          if (delay == Duration.zero) {
            return parent.createTimer(zone, delay, run);
          }
          final wait = _Wait(run);
          if (delay == JsonFileKeyValueStore.waitLimit) waits.add(wait);
          return wait;
        },
      ),
    );
  }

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
      await store.flush();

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
      await store.flush();

      expect(await open().getInt('value'), 1);
    });

    test('remove and clear', () async {
      final store = open();
      await store.setInt('a', 1);
      await store.setInt('b', 2);

      await store.remove('a');
      await store.flush();
      expect(await open().getInt('a'), isNull);
      expect(await open().getInt('b'), 2);

      await store.clear();
      await store.flush();
      expect(await open().getInt('b'), isNull);
    });

    test('a number JSON cannot hold fails alone', () async {
      final store = open();
      final bad = store.setDouble('bad', double.nan);
      final good = store.setInt('good', 1);

      await expectLater(bad, throwsArgumentError);
      await good;
      await store.flush();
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
      await store.flush();
      await store.remove('bool');
      await store.flush();

      expect(file.readAsBytesSync(), before);
    });

    test('is read by the plugin after a rollback', () async {
      final store = openDefault(paths: segno);
      await store.setInt('int', 480);
      await store.setDouble('double', 2);
      await store.setBool('bool', value: true);
      await store.setString('string', 'ñ 🎸');
      await store.flush();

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

  group('a change', () {
    test('holds before the drive has it, and is there soon', () async {
      await onDrive(() async {
        drive.gate = Completer();
        final store = open();
        await store.setInt('a', 1);
        expect(await store.getInt('a'), 1);
        await store.remove('a');
        expect(await store.getInt('a'), isNull);
        await store.setInt('a', 2);

        drive.gate!.complete();
        // No flush: it gets there unasked, on a busy machine a little later.
        final waited = Stopwatch()..start();
        while (await open().getInt('a') != 2 &&
            waited.elapsed < const Duration(seconds: 10)) {
          await Future<void>.delayed(JsonFileKeyValueStore.writeDelay);
        }
        expect(await open().getInt('a'), 2);
        expect(drive.writes, 1);
      });
    });

    test('shares its write with those made meanwhile', () async {
      await onDrive(() async {
        final store = open();
        drive.gate = Completer();
        await store.setInt('first', 0);
        final first = store.flush();
        while (drive.writes == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        for (var i = 0; i < 100; i++) {
          await store.setInt('fader', i);
        }
        await store.setInt('first', 5);
        final rest = store.flush();
        expect(await store.getInt('fader'), 99);

        drive.gate!.complete();
        await first;
        await rest;

        expect(drive.writes, 2);
        expect(synced, [root.path, root.path]);
        expect(await open().getInt('first'), 5);
        expect(await open().getInt('fader'), 99);
      });
    });

    test('back to what the file holds, during a write, is kept', () async {
      await onDrive(() async {
        final store = open();
        await store.save({'a': 0});
        drive.gate = Completer();
        await store.setInt('a', 1);
        final first = store.flush();
        while (drive.writes == 1) {
          await Future<void>.delayed(Duration.zero);
        }
        await store.setInt('a', 0);
        drive.gate!.complete();
        await first;
        await store.flush();
        expect(await open().getInt('a'), 0);
      });
    });
  });

  test('changes made together never reach the drive apart', () async {
    await onDrive(() async {
      final store = open();
      await store.save({'old': 1, 'rate': 48000});
      await store.setAll({'old': null, 'rate': 96000, 'device': 'x'});
      drive.failAt = _Step.write;
      await expectLater(store.flush(), _notSaved);
      expect(jsonDecode(file.readAsStringSync()), {'old': 1, 'rate': 48000});

      drive.failAt = null;
      await store.flush();
      expect(jsonDecode(file.readAsStringSync()), {
        'rate': 96000,
        'device': 'x',
      });
    });
  });

  group('a drive that takes nothing', () {
    for (final step in _Step.values) {
      test('at ${step.name} loses neither the file nor a change', () async {
        await onDrive(() async {
          final store = open();
          await store.setAll({'kept': 1, 'name': 'old', 'gone': true});
          await store.flush();
          final before = file.readAsBytesSync();

          drive.failAt = step;
          await store.setString('name', 'new');
          await expectLater(store.flush(), _notSaved);
          await store.remove('gone');
          await expectLater(store.flush(), _notSaved);
          expect(file.readAsBytesSync(), before);
          expect(names(), ['shared_preferences.json']);
          expect(await store.getString('name'), 'new');
          expect(await store.getBool('gone'), isNull);

          drive.failAt = null;
          await store.flush();
          expect(jsonDecode(file.readAsStringSync()), {
            'kept': 1,
            'name': 'new',
          });
        });
      });
    }

    test('gets the last values once it takes writes, unasked', () async {
      await onDrive(() async {
        final timers = <(Duration, void Function())>[];
        await runZoned(
          () async {
            final store = open();
            drive.failAt = _Step.write;
            await store.setInt('a', 1);
            expect(timers.single.$1, JsonFileKeyValueStore.writeDelay);
            timers.removeLast().$2();
            await store.setInt('a', 2);
            await expectLater(store.flush(), _notSaved);
            expect(timers.last.$1, JsonFileKeyValueStore.retryDelay);

            drive.failAt = null;
            timers.last.$2();
            timers.clear();
            await store.flush();
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, run) {
              if (duration == Duration.zero ||
                  duration == JsonFileKeyValueStore.waitLimit) {
                return parent.createTimer(zone, duration, run);
              }
              timers.add((duration, run));
              return parent.createTimer(zone, duration, () {})..cancel();
            },
          ),
        );
        expect(drive.writes, 3);
        expect(await open().getInt('a'), 2);
        expect(timers, isEmpty);
      });
    });

    test('is a folder in the way of the second file', () async {
      final store = open();
      await store.save({'a': 1});
      // A real failure to create it.
      final inTheWay = Directory('${file.path}.part')..createSync();
      File('${inTheWay.path}/x').createSync();

      await expectLater(store.save({'a': 2}), _notSaved);
      expect(await store.getInt('a'), 1);
      expect(await open().getInt('a'), 1);
    });

    test('is logged once until it takes a write', () async {
      await onDrive(() async {
        final store = open();
        drive.failAt = _Step.write;
        await store.setInt('a', 1);
        await expectLater(store.flush(), _notSaved);
        await expectLater(store.flush(), _notSaved);
        expect(log, [contains('No space left on device')]);

        drive.failAt = null;
        await store.flush();
        expect(log, hasLength(2));
      });
    });

    test('that fails only at the folder entry has the change', () async {
      final store = JsonFileKeyValueStore(
        directory: () async => root,
        syncDirectory: (path) async => throw FileSystemException('no', path),
        log: log.add,
      );
      await store.save({'a': 1});

      expect(await open().getInt('a'), 1);
    });
  });

  group('a refused save', () {
    test('has the old values back, and is never written', () async {
      await onDrive(() async {
        final store = open();
        await store.save({'name': 'old', 'size': 2});
        drive.failAt = _Step.flush;
        await expectLater(
          store.save({'name': 'new', 'size': 2, 'added': true}),
          _notSaved,
        );
        expect(await store.getString('name'), 'old');
        expect(await store.getBool('added'), isNull);

        drive.failAt = null;
        await store.flush();
        expect(jsonDecode(file.readAsStringSync()), {'name': 'old', 'size': 2});
      });
    });

    test('leaves other changes waiting, and a later one of its own', () async {
      await onDrive(() async {
        final store = open();
        await store.save({'name': 'old'});
        drive.failAt = _Step.flush;
        await store.setDouble('fader', 0.5);
        final refused = store.save({'name': 'new'});
        await pumpEventQueue(times: 1);
        await store.setString('name', 'later');
        await expectLater(refused, _notSaved);

        drive.failAt = null;
        await store.flush();
        expect(jsonDecode(file.readAsStringSync()), {
          'name': 'later',
          'fader': 0.5,
        });
      });
    });

    test('leaves the last value not refused to the ones over it', () async {
      await onDrive(() async {
        final store = open();
        await store.save({'name': 'old', 'size': 1});
        drive.failAt = _Step.flush;
        final refused = [
          for (final name in ['one', 'two', 'three'])
            expectLater(store.save({'name': name}), _notSaved),
        ];
        await Future.wait(refused);
        expect(await store.getString('name'), 'old');

        // A change between two saves is what the later one goes back to.
        final first = expectLater(store.save({'name': 'one'}), _notSaved);
        await store.setString('name', 'chosen');
        final second = expectLater(store.save({'name': 'two'}), _notSaved);
        await first;
        await second;
        expect(await store.getString('name'), 'chosen');

        drive.failAt = null;
        await store.flush();
        expect(jsonDecode(file.readAsStringSync()), {
          'name': 'chosen',
          'size': 1,
        });
      });
    });

    test('for a value that cannot be stored leaves the save under it '
        'as it was', () async {
      await onDrive(() async {
        final store = open();
        await store.save({'name': 'old'});
        drive.failAt = _Step.flush;
        final under = expectLater(store.save({'name': 'one'}), _notSaved);
        await expectLater(
          store.save({'name': double.nan}),
          throwsArgumentError,
        );
        await under;
        expect(await store.getString('name'), 'old');
      });
    });

    test('is none when the file held the values already', () async {
      await onDrive(() async {
        final store = open();
        await store.save({'name': 'old'});
        drive.failAt = _Step.flush;
        await store.setDouble('fader', 0.5);
        await store.save({'name': 'old', 'absent': null});
      });
    });
  });

  group('a drive that hangs', () {
    for (final step in _Hang.values) {
      test('at ${step.name} refuses a save, and its late write does not '
          'stand', () async {
        await onDrive(
          () => withoutTime((giveUp) async {
            final store = open();
            await store.save({'name': 'old'});
            drive.hangAt = step;
            final refused = [
              for (final name in ['one', 'two'])
                expectLater(store.save({'name': name}), _notSaved),
            ];
            await giveUp();
            await Future.wait(refused);
            expect(await store.getString('name'), 'old');

            drive.answer();
            await store.flush();
            expect(jsonDecode(file.readAsStringSync()), {'name': 'old'});
          }),
        );
      });
    }

    test('ends a flush, and gets the changes when it answers', () async {
      await onDrive(
        () => withoutTime((giveUp) async {
          final store = open();
          drive.hangAt = _Hang.flush;
          await store.setInt('fader', 1);
          final refused = expectLater(store.flush(), _notSaved);
          await giveUp();
          await refused;
          await store.setInt('fader', 2);
          expect(await store.getInt('fader'), 2);

          drive.answer();
          await store.flush();
          expect(jsonDecode(file.readAsStringSync()), {'fader': 2});
        }),
      );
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

        await store.save({'a': 2});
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
        await store.setInt('a', 1);
        await expectLater(store.flush(), _notSaved);
        expect(file.readAsStringSync(), '{cut');

        drive.failAt = null;
        await store.flush();
        expect(names(), [
          'shared_preferences.json',
          'shared_preferences.unreadable-1.json',
        ]);
      });
    });
  });

  test('a read error is not an empty store, and the file stays', () async {
    await onDrive(() async {
      await open().save({'a': 1});
      final before = file.readAsBytesSync();

      drive.failReads = true;
      final store = open();
      await expectLater(store.getInt('a'), _notSaved);
      await store.setInt('b', 2);
      expect(await store.getInt('b'), 2);
      await expectLater(store.flush(), _notSaved);
      expect(file.readAsBytesSync(), before);
      expect(names(), ['shared_preferences.json']);

      drive.failReads = false;
      expect(await store.getInt('a'), 1);
      await store.flush();
      expect(jsonDecode(file.readAsStringSync()), {'a': 1, 'b': 2});
    });
  });

  test('the file is always a state the store was in', () async {
    await onDrive(
      () => withoutTime((giveUp) async {
        final random = Random(303);
        var store = open();
        var now = <String, Object?>{};
        var saved = <String, Object?>{};
        var refusals = 0;
        var hangs = 0;

        Map<String, Object?> changes(int round) => {
          for (var k = 0; k <= random.nextInt(3); k++)
            'key${random.nextInt(6)}': switch (random.nextInt(5)) {
              0 => null,
              1 => round,
              2 => round / 4,
              3 => true,
              _ => 'v${random.nextInt(3)}',
            },
        };

        for (var round = 0; round < 600; round++) {
          // A restart, or a power cut: what was not on the drive is lost.
          if (random.nextInt(20) == 0) {
            store = open();
            now = {...saved};
          }
          // Read first, so a save made below holds from its call on.
          await store.getInt('absent');

          final trouble = random.nextInt(4);
          drive
            ..failAt = trouble == 0
                ? _Step.values[random.nextInt(_Step.values.length)]
                : null
            ..hangAt = trouble == 1
                ? _Hang.values[random.nextInt(_Hang.values.length)]
                : null;

          // Changes and saves over each other, none waited for. A refused
          // save is as if it had never been.
          final made = <(Map<String, Object?>, Future<bool>)>[];
          for (var i = 0; i <= random.nextInt(6); i++) {
            final values = changes(round);
            if (random.nextBool()) {
              made.add((values, store.setAll(values).then((_) => true)));
            } else {
              made.add((
                values,
                store
                    .save(values)
                    .then(
                      (_) => true,
                      onError: (Object error) {
                        expect(error, isA<KeyValueStoreException>());
                        return false;
                      },
                    ),
              ));
            }
            if (random.nextBool()) await pumpEventQueue(times: 3);
          }
          final flushed = store.flush().then(
            (_) => true,
            onError: (Object _) => false,
          );
          var ended = false;
          final all = Future.wait([for (final (_, done) in made) done, flushed])
              .whenComplete(() => ended = true);
          while (!ended) {
            if (drive.hangs) {
              hangs++;
              await giveUp();
            }
            await Future<void>.delayed(Duration.zero);
          }
          final kept = await all;
          for (final (i, (values, _)) in made.indexed) {
            if (kept[i]) {
              now = {...now, ...values}
                ..removeWhere((_, value) => value == null);
            } else {
              refusals++;
              expect(trouble, lessThan(2), reason: 'round $round');
            }
          }

          for (var i = 0; i < 6; i++) {
            final key = 'key$i';
            final read = switch (now[key]) {
              int() => await store.getInt(key),
              double() => await store.getDouble(key),
              bool() => await store.getBool(key),
              _ => await store.getString(key),
            };
            expect(read, now[key], reason: 'round $round, $key');
          }

          // Whatever a late write left in the file, the next one agrees with
          // the store.
          drive.answer();
          if (trouble == 1 || kept.last) {
            await store.flush();
            saved = {...now};
          }
          final onDisk = file.existsSync()
              ? jsonDecode(file.readAsStringSync())
              : <String, Object?>{};
          expect(onDisk, saved, reason: 'round $round');
        }
        expect(refusals, greaterThan(100));
        expect(hangs, greaterThan(50));
        expect(log.where((line) => line.contains('unreadable')), isEmpty);
      }),
    );
  });
}
