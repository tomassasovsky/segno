import 'dart:io';

import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';

import '../helpers/quick_timers.dart';
import '../helpers/take_console.dart';

const _access = ConsoleAccess(
  address: ConsoleAddress('segno.local', 7346),
  consoleId: 'console-1',
  token: 'secret-token',
);
const _newAccess = ConsoleAccess(
  address: ConsoleAddress('10.0.0.7', 7346),
  consoleId: 'console-1',
  token: 'secret-token',
);
const _mix = [
  'events.log',
  'master-001.wav',
  'master-002.wav',
  'performance.json',
  'stems/stems.json',
];

void main() {
  group(TakesRepository, () {
    late Directory root;
    late TakeConsole console;
    late FakeDocumentStore documents;
    late TakesRepository takes;

    /// The repository of the app when it is started, or started again.
    TakesRepository start() => TakesRepository(
      link: console,
      documents: documents,
      player: FakeTakePlayer(),
      sharing: FakeShareClient(),
    );

    setUp(() async {
      root = Directory.systemTemp.createTempSync('takes');
      console = await TakeConsole.at('${root.path}/console');
      documents = FakeDocumentStore(root: '${root.path}/device');
      takes = start();
    });

    tearDown(() => root.deleteSync(recursive: true));

    Future<void> get(TakeFiles files, {String id = 'take-1'}) => takes.get(
      id,
      access: _access,
      files: files,
      name: 'Paper Lanterns',
      at: DateTime.utc(2026, 12, 20),
    );

    Future<TakeFolder?> folder() async =>
        (await takes.local.first).single.folder;

    group('get', () {
      test('brings the mix, whole', () async {
        await get(TakeFiles.mix);

        final here = (await folder())!;
        expect(here.files, TakeFiles.mix);
        expect(here.name, 'Paper Lanterns');
        expect(here.at, DateTime.utc(2026, 12, 20));
        expect(here.sampleRate, 800);
        expect(
          here.frames,
          console.files
              .where((file) => file.name.startsWith('master'))
              .fold<int>(0, (frames, file) => frames + file.frames!),
        );
        expect(console.names, _mix);
        for (final name in _mix) {
          expect(
            File('${here.path}/$name').readAsBytesSync(),
            File('${console.folder.path}/$name').readAsBytesSync(),
          );
        }
        expect(await takes.download.first, isNull);
      });

      test('brings every track and heard input, and no dry stem', () async {
        await get(TakeFiles.everyTrack);

        expect((await folder())!.files, TakeFiles.everyTrack);
        expect(
          console.names,
          unorderedEquals([
            ..._mix,
            'input-0-001.wav',
            'stems/wet/track0-lane0.wav',
            'stems/wet/track1-lane0.wav',
          ]),
        );
      });

      test('brings what was heard of a track with pedals of its own in place '
          'of its lanes', () async {
        console = await TakeConsole.at(
          '${root.path}/pedals',
          bassHasPedals: true,
        );
        takes = start();

        await get(TakeFiles.everyTrack);

        expect(
          console.names,
          unorderedEquals([
            ..._mix,
            'input-0-001.wav',
            'stems/wet/track0-lane0.wav',
            'stems/heard/track1.wav',
          ]),
        );
      });

      test('brings only what is not here', () async {
        await get(TakeFiles.mix);
        console.asked.clear();

        await get(TakeFiles.everyTrack);
        expect(console.names, isNot(contains('master-001.wav')));

        // The console rendered a stem again, and nothing is taken away.
        console.asked.clear();
        console.tags['stems/wet/track1-lane0.wav'] = 'second';
        await get(TakeFiles.everyTrack);
        expect(console.names, ['stems/wet/track1-lane0.wav']);

        console.asked.clear();
        await get(TakeFiles.mix);
        expect(console.names, isEmpty);
        expect((await folder())!.files, TakeFiles.everyTrack);
      });

      test('brings a file again that went missing or was cut short', () async {
        await get(TakeFiles.everyTrack);
        final path = (await folder())!.path;
        const lost = 'stems/wet/track0-lane0.wav';
        const cut = 'stems/wet/track1-lane0.wav';
        File('$path/$lost').deleteSync();
        File('$path/$cut').writeAsBytesSync([1, 2, 3]);

        expect(await takes.isWhole('take-1'), isFalse);
        await takes.lacksTracks('take-1');
        expect((await folder())!.files, TakeFiles.mix);
        expect(
          await takes.bytesOf(
            'take-1',
            access: _access,
            files: TakeFiles.everyTrack,
          ),
          console.files
              .where((file) => file.name == lost || file.name == cut)
              .fold<int>(0, (bytes, file) => bytes + file.bytes),
        );
        console.asked.clear();
        await get(TakeFiles.everyTrack);

        expect(console.names, unorderedEquals([lost, cut]));
        expect((await folder())!.files, TakeFiles.everyTrack);
        expect(
          File('$path/$cut').readAsBytesSync(),
          File('${console.folder.path}/$cut').readAsBytesSync(),
        );
        expect(await takes.isWhole('take-1'), isTrue);
      });

      test('brings the dry stems that it had again with every track', () async {
        await get(TakeFiles.everyTrack);
        await takes.getDry('take-1', access: _access, channel: 1);
        final TakeFolder(:path, :dry) = (await folder())!;
        expect(dry, {1});
        const lost = 'stems/dry/track1-lane0.wav';
        File('$path/$lost').deleteSync();
        // Also after the app was closed.
        takes = start();
        expect(await takes.isWhole('take-1'), isFalse);

        await takes.lacksTracks('take-1');
        expect(
          await takes.bytesOf(
            'take-1',
            access: _access,
            files: TakeFiles.everyTrack,
          ),
          File('${console.folder.path}/$lost').lengthSync(),
        );
        console.asked.clear();
        await get(TakeFiles.everyTrack);

        expect(console.names, [lost]);
        expect((await folder())!.dry, {1});
        expect(await takes.isWhole('take-1'), isTrue);
      });

      test('does not miss a file that the console has no more', () async {
        await get(TakeFiles.everyTrack);
        await takes.getDry('take-1', access: _access, channel: 1);
        final path = (await folder())!.path;
        const lost = 'stems/dry/track1-lane0.wav';
        for (final folder in [path, console.folder.path]) {
          File('$folder/$lost').deleteSync();
        }

        await takes.lacksTracks('take-1');
        await get(TakeFiles.everyTrack);

        expect((await folder())!.dry, isEmpty);
        expect(await takes.isWhole('take-1'), isTrue);
      });

      test('has only the mix of a take without stems', () async {
        console.coming.add('stems/');

        await get(TakeFiles.everyTrack);

        expect((await folder())!.files, TakeFiles.mix);
        expect(console.names, isNot(contains('input-0-001.wav')));
      });

      test('takes no file that is not one of a take', () async {
        console.strangers.addAll([
          '../../evil.wav',
          '/etc/passwd',
          'stems/wet/../../../track0-lane0.wav',
          r'stems\wet\track0-lane0.wav',
          'master-001.wav/../../x',
          'performance.json.sh',
        ]);

        await get(TakeFiles.everyTrack);

        expect(await takes.download.first, isNull);
        expect(
          console.names.toSet().intersection(console.strangers.toSet()),
          isEmpty,
        );
      });

      test('makes no path of an id', () async {
        await get(TakeFiles.mix, id: '../a/ñ');

        final path = (await folder())!.path;
        expect(File(path).parent.path, documents.root);
        expect(path, endsWith('take-_2e__2e__2f_a_2f__f1_'));
      });

      test('says how far it is', () async {
        final said = <TakeDownload?>[];
        final hearing = takes.download.listen(said.add);

        await get(TakeFiles.mix);
        await hearing.cancel();

        final total = console.files
            .where((file) => _mix.contains(file.name))
            .fold<int>(0, (bytes, file) => bytes + file.bytes);
        final coming = said.nonNulls.toList();
        expect(said.first, isNull);
        expect(said.last, isNull);
        expect(coming.first.total, 0);
        expect(coming.last.bytes, total);
        expect(coming.last.total, total);
        for (var i = 1; i < coming.length; i++) {
          expect(coming[i].bytes, greaterThanOrEqualTo(coming[i - 1].bytes));
        }
      });

      test('ends another download, which leaves what came', () async {
        console.stuck.add('master-002.wav');
        final first = get(TakeFiles.mix);
        await _until(() => console.names.contains('master-002.wav'));
        console.stuck.clear();

        await get(TakeFiles.mix, id: 'take-2');
        await first;

        expect(console.ended, ['master-002.wav']);
        expect((await folder())!.path, endsWith('take-take-2'));

        console.asked.clear();
        await get(TakeFiles.mix);
        expect(console.names, isNot(contains('master-001.wav')));
        expect(await takes.local.first, hasLength(2));
      });

      test('gives way to the last of two at once', () async {
        await Future.wait([
          get(TakeFiles.mix),
          get(TakeFiles.mix, id: 'take-2'),
        ]);

        expect((await takes.local.first).single.id, 'take-2');
        expect(await takes.download.first, isNull);
      });
    });

    group('a download', () {
      Future<DownloadHalt?> halt() async => (await takes.download.first)?.halt;

      test('waits through a lost link and goes on with the next '
          'access', () async {
        console.failures['master-002.wav'] = const NoConsole();
        await get(TakeFiles.mix);

        final waiting = (await takes.download.first)!;
        expect(waiting.halt, DownloadHalt.console);
        expect(waiting.takeId, 'take-1');
        expect(waiting.bytes, inExclusiveRange(0, waiting.total));
        expect(await takes.local.first, isEmpty);

        console
          ..failures.clear()
          ..asked.clear();
        await takes.resume(_newAccess);

        expect(console.names.first, 'master-002.wav');
        expect(console.asked.map((file) => file.access).toSet(), {_newAccess});
        expect((await folder())!.files, TakeFiles.mix);
        expect(await takes.download.first, isNull);
      });

      test('goes on after the app was closed', () async {
        console.failures['master-002.wav'] = const NoConsole();
        await get(TakeFiles.everyTrack);

        takes = start();
        expect(
          await takes.download.first,
          const TakeDownload(
            takeId: 'take-1',
            files: TakeFiles.everyTrack,
            bytes: 0,
            total: 0,
            halt: DownloadHalt.console,
          ),
        );
        console
          ..failures.clear()
          ..asked.clear();
        await takes.resume(_newAccess);

        final here = (await folder())!;
        expect(console.names, isNot(contains('master-001.wav')));
        expect(here.files, TakeFiles.everyTrack);
        expect(here.name, 'Paper Lanterns');
        expect(here.at, DateTime.utc(2026, 12, 20));
      });

      test('goes on by itself after a recording', () async {
        console.failures['master-001.wav'] = const TakeRunning();
        final halts = <DownloadHalt?>[];
        final hearing = takes.download.listen((download) {
          if (halts.lastOrNull != download?.halt) halts.add(download?.halt);
          if (halts.length > 2) console.failures.clear();
        });

        final waits = await withQuickTimers(() => get(TakeFiles.mix));
        await hearing.cancel();

        expect(waits, contains(const Duration(seconds: 5)));
        expect(halts, contains(DownloadHalt.recording));
        expect(halts.last, isNull);
        expect((await folder())!.files, TakeFiles.mix);
      });

      test('brings every part in one version when the console changes them '
          'meanwhile', () async {
        final original = File('${console.folder.path}/master-001.wav')
            .lengthSync();
        console.onAsked = (name) {
          if (name != 'master-002.wav') return;
          console.onAsked = null;
          for (final part in ['master-001.wav', 'master-002.wav']) {
            console.tags[part] = 'copy';
            final file = File('${console.folder.path}/$part');
            file.writeAsBytesSync(file.readAsBytesSync().sublist(8));
          }
        };

        await get(TakeFiles.mix);

        expect(console.names.where((name) => name.startsWith('master')), [
          'master-001.wav',
          'master-002.wav',
          'master-001.wav',
          'master-002.wav',
        ]);
        final path = (await folder())!.path;
        expect(File('$path/master-001.wav').lengthSync(), original - 8);
        expect(await takes.isWhole('take-1'), isTrue);
        console.asked.clear();
        await get(TakeFiles.mix);
        expect(console.asked, isEmpty);
      });

      test('waits when the files change each time it lists them', () async {
        var version = 0;
        console.onAsked = (name) => console.tags[name] = 'v${version++}';

        await get(TakeFiles.mix);

        expect(await halt(), DownloadHalt.console);
        expect(console.names, hasLength(3));
      });

      test('says why nothing comes any more', () async {
        for (final (refusal, why) in [
          (const NoSpace(), DownloadHalt.space),
          (const NotFound(), DownloadHalt.gone),
          (const UnknownDevice(), DownloadHalt.console),
          (const BadReply(), DownloadHalt.console),
        ]) {
          console.refusal = refusal;
          await get(TakeFiles.mix);
          expect(await halt(), why);
        }
      });

      test('says that this device is full when it cannot write', () async {
        final folder = await documents.folder('take-take-1');
        File('$folder/stems').writeAsStringSync('in the way');

        await get(TakeFiles.everyTrack);

        expect(await halt(), DownloadHalt.space);
      });

      test('ends when it is stopped, also while it waits', () async {
        console.stuck.add('master-001.wav');
        final coming = get(TakeFiles.mix);
        await _until(() => console.names.contains('master-001.wav'));
        await takes.stopDownload();
        await coming;
        expect(await takes.download.first, isNull);
        expect(console.ended, ['master-001.wav']);

        console
          ..stuck.clear()
          ..failures['master-001.wav'] = const TakeRunning();
        final waiting = get(TakeFiles.mix);
        await takes.download.firstWhere(
          (download) => download?.halt == DownloadHalt.recording,
        );
        await takes.stopDownload();
        await waiting;
        expect(await takes.download.first, isNull);

        console.asked.clear();
        await takes.resume(_access);
        expect(console.asked, isEmpty);
      });
    });

    group('getDry', () {
      test('adds the dry stems of one track', () async {
        await get(TakeFiles.everyTrack);
        console.asked.clear();

        await takes.getDry('take-1', access: _access, channel: 1);

        expect(console.names, ['stems/dry/track1-lane0.wav']);
        final here = (await folder())!;
        expect(here.dry, {1});
        expect(here.files, TakeFiles.everyTrack);

        // They stay when the rest is asked for again.
        await get(TakeFiles.everyTrack);
        expect((await folder())!.dry, {1});
      });

      test('goes on after the app was closed', () async {
        await get(TakeFiles.everyTrack);
        console.failures['stems/dry/track0-lane0.wav'] = const NoConsole();
        await takes.getDry('take-1', access: _access, channel: 0);
        console.failures.clear();

        takes = start();
        await takes.resume(_access);

        expect((await folder())!.dry, {0});
      });

      test('finds none of a track that did not play', () async {
        await get(TakeFiles.everyTrack);

        await takes.getDry('take-1', access: _access, channel: 5);

        expect((await folder())!.dry, isEmpty);
      });

      test('does nothing for a take that is not here', () async {
        await takes.setKept('take-1', kept: true);

        await takes.getDry('take-1', access: _access, channel: 0);
        await takes.getDry('take-2', access: _access, channel: 0);

        expect(console.asked, isEmpty);
      });
    });

    group('bytesOf', () {
      int bytesOf(bool Function(String name) which) => console.files
          .where((file) => which(file.name))
          .fold(0, (bytes, file) => bytes + file.bytes);

      Future<int?> bytes(TakeFiles files) =>
          takes.bytesOf('take-1', access: _access, files: files);

      test('counts what is still to come', () async {
        final mix = bytesOf(_mix.contains);
        final all = bytesOf((name) => !name.startsWith('stems/dry'));
        expect(await bytes(TakeFiles.mix), mix);
        expect(await bytes(TakeFiles.everyTrack), all);

        await get(TakeFiles.mix);

        expect(await bytes(TakeFiles.mix), 0);
        expect(await bytes(TakeFiles.everyTrack), all - mix);
      });

      test('does not know without a console', () async {
        console.refusal = const NoConsole();

        expect(await bytes(TakeFiles.mix), isNull);
      });
    });

    test('keeps a take that the console deleted', () async {
      await get(TakeFiles.everyTrack);
      final before = await folder();
      console.refusal = const NotFound();

      await get(TakeFiles.everyTrack);
      expect(await folder(), before);
      expect((await takes.download.first)!.halt, DownloadHalt.gone);

      takes = start();
      expect(await folder(), before);
      expect(File('${before!.path}/master-001.wav').existsSync(), isTrue);
    });
  });
}

Future<void> _until(bool Function() done) async {
  while (!done()) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}
