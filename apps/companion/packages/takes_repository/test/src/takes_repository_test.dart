import 'dart:io';

import 'package:console_link_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';

const _access = ConsoleAccess(
  address: ConsoleAddress('segno.local', 7346),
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
    late FakeTakePlayer player;
    late FakeShareClient sheet;
    late FakeDocumentStore documents;
    late TakesRepository takes;

    setUp(() {
      player = FakeTakePlayer();
      sheet = FakeShareClient();
      documents = FakeDocumentStore();
      takes = TakesRepository(
        link: FakeConsoleLinkClient(),
        documents: documents,
        player: player,
        sharing: sheet,
      );
    });

    test('has no take and no download for now', () async {
      await takes.get('take-1', access: _access, files: TakeFiles.mix);
      await takes.getDry('take-1', access: _access, channel: 0);
      await takes.resume(_access);
      await takes.stopDownload();

      expect(await takes.local.first, isEmpty);
      expect(await takes.download.first, isNull);
      expect(await takes.peaks('take-1', access: _access), isNull);
      expect(
        await takes.bytesOf('take-1', access: _access, files: TakeFiles.mix),
        isNull,
      );
    });

    test('plays, keeps and shares nothing for now', () async {
      await takes.listen('take-1');
      await takes.pause();
      await takes.setTrim('take-1', const TakeStretch(from: 0, to: 48000));
      await takes.setBalance('take-1', const TakeBalance(tracks: {0: 0.5}));
      await takes.setKept('take-1', kept: true);
      await takes.share(const ['/song.wav']);

      await expectLater(takes.position, emitsDone);
      expect(player.voices, isEmpty);
      expect(documents.documents, isEmpty);
      expect(sheet.shared, isEmpty);
    });

    test('makes a folder for what is made to be shared', () async {
      final root = await Directory.systemTemp.createTemp('takes');
      addTearDown(() => root.delete(recursive: true));
      final takes = TakesRepository(
        link: FakeConsoleLinkClient(),
        documents: FakeDocumentStore(root: root.path),
        player: player,
        sharing: sheet,
      );

      final folder = await takes.sendFolder('take-1');

      expect(Directory(folder).existsSync(), isTrue);
      expect(await takes.sendFolder('take-1'), folder);
    });
  });
}
