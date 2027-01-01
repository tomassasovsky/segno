import 'dart:convert';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';

import '../helpers/take_console.dart';

const _access = ConsoleAccess(
  address: ConsoleAddress('segno.local', 7346),
  consoleId: 'console-1',
  token: 'secret-token',
);

LocalTake _take({
  TakeBalance balance = const TakeBalance(),
  TakeStretch trim = const TakeStretch(from: 48000, to: 480000),
  Set<int> dry = const {},
}) => LocalTake(
  id: 'take-1',
  folder: TakeFolder(
    path: '/takes/take-1',
    files: TakeFiles.everyTrack,
    name: 'Paper Lanterns',
    at: DateTime.utc(2026, 12, 20),
    sampleRate: 48000,
    frames: 960000,
    dry: dry,
  ),
  trim: trim,
  balance: balance,
);

void main() {
  group(LocalTake, () {
    test('is another one when its trim, balance or files differ', () {
      expect(_take(), _take());
      expect(
        _take(balance: const TakeBalance(inputs: {1: 0.5})),
        isNot(_take(balance: const TakeBalance(tracks: {1: 0.5}))),
      );
      expect(_take(), isNot(_take(dry: {0})));
      expect(
        _take(),
        isNot(_take(trim: const TakeStretch(from: 0, to: 480000))),
      );
    });
  });

  group(TakeDownload, () {
    test('is another one when nothing comes any more', () {
      TakeDownload download({DownloadHalt? halt}) => TakeDownload(
        takeId: 'take-1',
        files: TakeFiles.mix,
        bytes: 1024,
        total: 4096,
        halt: halt,
      );

      expect(download(), download());
      expect(download(), isNot(download(halt: DownloadHalt.console)));
    });
  });

  group(TakesRepository, () {
    late Directory root;
    late TakeConsole console;
    late _Documents documents;
    late FakeShareClient sheet;
    late TakesRepository takes;

    /// The repository of the app when it is started, or started again.
    TakesRepository start() => TakesRepository(
      link: console,
      documents: documents,
      player: FakeTakePlayer(),
      sharing: sheet,
    );

    setUp(() async {
      root = Directory.systemTemp.createTempSync('takes');
      console = await TakeConsole.at('${root.path}/console');
      documents = _Documents(root: '${root.path}/device');
      sheet = FakeShareClient();
      takes = start();
    });

    tearDown(() => root.deleteSync(recursive: true));

    Future<void> get(String id) => takes.get(
      id,
      access: _access,
      files: TakeFiles.everyTrack,
      name: 'Paper Lanterns',
      at: DateTime.utc(2026, 12, 20),
    );

    Future<LocalTake> take(String id) async =>
        (await takes.local.first).firstWhere((take) => take.id == id);

    group('local', () {
      test('keeps what the player did to a take', () async {
        const trim = TakeStretch(from: 800, to: 4000);
        const balance = TakeBalance(tracks: {0: 0.5}, inputs: {0: 0});
        await get('take-1');
        await takes.setTrim('take-1', trim);
        await takes.setBalance('take-1', balance);
        await takes.setKept('take-1', kept: true);
        final before = await take('take-1');

        takes = start();

        final after = await take('take-1');
        expect(after, before);
        expect(after.trim, trim);
        expect(after.balance, balance);
        expect(after.kept, isTrue);
        expect(after.folder!.files, TakeFiles.everyTrack);
      });

      test('has a star of a take that is not here', () async {
        await takes.setKept('take-1', kept: true);
        expect((await take('take-1')).folder, isNull);

        await takes.setKept('take-1', kept: false);
        expect(await takes.local.first, isEmpty);
      });

      test('keeps a star that comes while the folder is looked up', () async {
        var asked = 0;
        documents.onFolder = (name) async {
          if (name != 'take-take-1') return;
          // First the download asks, and then the take that it finished.
          if (++asked == 2) await takes.setKept('take-1', kept: true);
        };

        await get('take-1');

        expect(asked, 2);
        final after = await take('take-1');
        expect(after.kept, isTrue);
        expect(after.folder, isNotNull);
      });

      test('says each change to everyone', () async {
        final first = expectLater(
          takes.local.map((takes) => takes.length),
          emitsInOrder([0, 1, 2]),
        );
        await takes.setKept('take-1', kept: true);
        final second = expectLater(
          takes.local.map((takes) => takes.length),
          emitsInOrder([1, 2]),
        );
        await pumpEventQueue();
        await takes.setKept('take-2', kept: true);

        await first;
        await second;
      });

      test('finds the folder where it is now', () async {
        await get('take-1');
        final text = documents.documents['takes']!;
        expect(text, isNot(contains(root.path)));

        final moved = Directory('${root.path}/device')
            .renameSync('${root.path}/after the update');
        documents = _Documents(root: moved.path)..documents['takes'] = text;
        takes = start();

        expect((await take('take-1')).folder!.path, startsWith(moved.path));
      });

      test('starts empty when nobody can read what it kept', () async {
        documents.documents['takes'] = '{"takes": ';

        expect(await takes.local.first, isEmpty);
        await takes.setKept('take-1', kept: true);

        expect(documents.aside['takes'], '{"takes": ');
        takes = start();
        expect(await takes.local.first, hasLength(1));
      });

      test('starts empty also when that cannot be put aside', () async {
        documents
          ..documents['takes'] = '{"takes": '
          ..broken.addAll({'aside'});

        expect(await takes.local.first, isEmpty);
      });

      test('leaves out what is not as it should be', () async {
        documents.documents['takes'] = jsonEncode({
          'takes': {
            'none': 5,
            'odd': {
              'files': {'events.log': 'first'},
              'content': {'files': 'mix'},
              'trim': [1],
              'tracks': {'0': 'loud', 'x': 1, '2': 0.5},
              'inputs': <Object?>[],
              'kept': 'yes',
            },
            'bare': {
              'content': {
                'files': 'mix',
                'name': 'Paper Lanterns',
                'sampleRate': 800,
                'frames': 5400,
              },
            },
          },
          'download': {'takeId': 5},
        });

        expect(await takes.local.first, hasLength(2));
        final odd = await take('odd');
        expect(odd.folder, isNull);
        expect(odd.trim, isNull);
        expect(odd.balance, const TakeBalance(tracks: {2: 0.5}));
        expect(odd.kept, isFalse);
        final bare = (await take('bare')).folder!;
        expect(bare.at, isNull);
        expect(bare.dry, isEmpty);
        expect(await takes.download.first, isNull);
      });

      test('goes on when this device is full', () async {
        documents.broken.add('write');
        await takes.setKept('take-1', kept: true);
        expect((await take('take-1')).kept, isTrue);

        // The next one writes all of it.
        documents.broken.clear();
        await takes.setKept('take-2', kept: true);
        takes = start();
        expect(await takes.local.first, hasLength(2));
      });

      test('has no files while there is no folder', () async {
        await get('take-1');
        await takes.setKept('take-1', kept: true);
        documents.broken.add('folder');

        takes = start();
        expect((await take('take-1')).folder, isNull);

        documents.broken.clear();
        takes = start();
        expect((await take('take-1')).folder, isNotNull);
      });
    });

    group('peaks', () {
      test('come from the console once', () async {
        final peaks = await takes.peaks('take-1', access: _access);
        expect(peaks, hasLength(kPeakCount));

        console.refusal = const NoConsole();
        expect(await takes.peaks('take-1', access: _access), peaks);
        expect(await takes.peaks('take-2', access: _access), isNull);
      });

      test('come without a console when they were here before', () async {
        final peaks = await takes.peaks('take-1', access: _access);

        expect(await takes.peaks('take-1', access: null), peaks);
        expect(await takes.peaks('take-2', access: null), isNull);
      });

      test('come from the console again when they were cut short', () async {
        final folder = await documents.folder('peaks');
        File('$folder/take-1').writeAsBytesSync([1, 2, 3]);

        expect(
          await takes.peaks('take-1', access: _access),
          hasLength(kPeakCount),
        );
      });

      test('come from the console again when the mix is another one', () async {
        await takes.peaks('take-1', access: _access);
        await get('take-1');
        expect(await takes.peaks('take-1', access: null), everyElement(0));

        console
          ..tags['master-001.wav'] = 'copy'
          ..peak = 200;
        await get('take-1');

        expect(await takes.peaks('take-1', access: null), everyElement(200));
      });

      test('stay when only a stem is another one', () async {
        await get('take-1');
        await takes.peaks('take-1', access: _access);

        console
          ..tags['stems/wet/track1-lane0.wav'] = 'second'
          ..peak = 200;
        await get('take-1');

        expect(await takes.peaks('take-1', access: null), everyElement(0));
      });

      test('come also when this device cannot keep them', () async {
        final folder = await documents.folder('peaks');
        Directory('$folder/take-1').createSync();
        expect(
          await takes.peaks('take-1', access: _access),
          hasLength(kPeakCount),
        );

        documents.broken.add('folder');
        expect(
          await takes.peaks('take-1', access: _access),
          hasLength(kPeakCount),
        );
      });
    });

    test('cannot say how much of a take is to come while there is no '
        'folder', () async {
      await get('take-1');
      documents.broken.add('folder');

      expect(
        await takes.bytesOf(
          'take-1',
          access: _access,
          files: TakeFiles.everyTrack,
        ),
        isNull,
      );
    });

    test('hands files to the share sheet', () async {
      final folder = await takes.sendFolder();
      await takes.share(['$folder/song.wav']);

      expect(sheet.shared, [
        ['$folder/song.wav'],
      ]);
    });

    test('keeps no copy of what was sent before', () async {
      final folder = await takes.sendFolder();
      File('$folder/song.wav').writeAsStringSync('mix');
      File('$folder/tracks/1.wav').createSync(recursive: true);

      expect(await takes.sendFolder(), folder);
      expect(Directory(folder).listSync(), isEmpty);
    });
  });
}

/// Documents of a device where some calls fail.
class _Documents extends FakeDocumentStore {
  new({required super.root});

  /// The calls that fail: `write`, `aside`, `folder`.
  final Set<String> broken = {};

  /// What happens while a folder is asked for.
  Future<void> Function(String name)? onFolder;

  Future<T> _answer<T>(String call, String name, Future<T> Function() answer) =>
      broken.contains(call)
      ? Future.error(DocumentStoreException(name))
      : answer();

  @override
  Future<void> write(String name, Map<String, Object?> json) =>
      _answer('write', name, () => super.write(name, json));

  @override
  Future<void> setAside(String name) =>
      _answer('aside', name, () => super.setAside(name));

  @override
  Future<String> folder(String name) async {
    await onFolder?.call(name);
    return await _answer('folder', name, () => super.folder(name));
  }
}
