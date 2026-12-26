import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion/app/app_version.dart';
import 'package:companion/takes/cubit/balance_cubit.dart';
import 'package:companion/takes/cubit/send_cubit.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:screen_client/testing.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';
import 'package:token_store_client/testing.dart';
import 'package:wav_codec/wav_codec.dart';

import '../helpers/helpers.dart';

/// Opens whatever file is there.
class _Player extends FakeTakePlayer {
  @override
  Future<PlayerSource> load(String path) async => File(path).existsSync()
      ? PlayerSource(path: path, length: const Duration(seconds: 20))
      : throw TakePlayerException(path);
}

void main() {
  test('a take of the pretend console comes to this device and plays there, '
      'with its picture', () async {
    final root = Directory.systemTemp.createTempSync('takes');
    addTearDown(() => root.deleteSync(recursive: true));
    final documents = FakeDocumentStore(root: root.path);
    final player = _Player();
    final console = pretendConsole();
    addTearDown(console.close);
    final takes = TakesRepository(
      link: PretendConsoleLinkClient(),
      documents: documents,
      player: player,
      sharing: FakeShareClient(),
    );
    final edits = EditRepository(documents: documents, player: player);
    final online = console.states.firstWhere(
      (state) => state.link == ConsoleLinkStatus.online,
    );
    await console.connect(ConsoleAddress.pretend);
    await online;

    final list = TakesCubit(console: console, takes: takes, edits: edits);
    addTearDown(list.close);
    await pumpEventQueue();
    final take = list.state.takes.first;
    expect(take.here, isNull);

    final listening = ListeningCubit(
      console: console,
      takes: takes,
      edits: edits,
      takeId: take.id,
    );
    final known = listening.stream.firstWhere(
      (state) => state.picture != null && state.bytes != null,
    );
    expect((await known).picture, hasLength(kPeakCount));

    final playing = listening.stream.firstWhere((state) => state.isPlaying);
    await listening.listen(name: take.name, at: take.at);
    await playing;
    while (player.voices.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(list.state.takes.first.here, TakeFiles.mix);
    expect(list.state.takes.first.name, take.name);

    await listening.close();
    expect(player.voices, isEmpty);
  });

  group('With every track of a pretend take', () {
    late Directory root;
    late PretendConsoleLinkClient link;
    late ConsoleRepository console;
    late TakesRepository takes;
    late EditRepository edits;
    late FakeShareClient sharing;
    late DownloadCubit downloads;
    late String id;

    setUp(() async {
      root = Directory.systemTemp.createTempSync('takes');
      final documents = FakeDocumentStore(root: root.path);
      final player = _Player();
      link = PretendConsoleLinkClient();
      sharing = FakeShareClient();
      console = ConsoleRepository(
        link: link,
        discovery: FakeDiscoveryClient(),
        tokens: FakeTokenStore(),
        documents: documents,
        version: kAppVersion,
        language: () => 'en',
      );
      takes = TakesRepository(
        link: link,
        documents: documents,
        player: player,
        sharing: sharing,
      );
      edits = EditRepository(documents: documents, player: player);
      final online = console.states.firstWhere(
        (state) => state.link == ConsoleLinkStatus.online,
      );
      await console.connect(ConsoleAddress.pretend);
      await online;
      id = console.value<TakesInfo>(StateKeys.takes)!.items.first.id;
      downloads = DownloadCubit(console: console, takes: takes);
    });

    tearDown(() async {
      await downloads.close();
      await console.close();
      root.deleteSync(recursive: true);
    });

    Future<TakeFolder> folder() async =>
        (await takes.local.first).firstWhere((take) => take.id == id).folder!;

    test('a download that is cut in the middle goes on by itself, and is '
        'whole', () async {
      final cut = downloads.stream.firstWhere(
        (state) => (state.download?.bytes ?? 0) > 1000000,
      );
      final halted = downloads.stream.firstWhere(
        (state) => state.download?.halt == DownloadHalt.console,
      );
      final finished = downloads.stream.firstWhere(
        (state) => state.finished == id,
      );
      unawaited(downloads.getTracks(id));
      final before = (await cut).download!.bytes;
      link
        ..refusal = const NoConsole()
        ..endLink();
      expect((await halted).download!.bytes, greaterThanOrEqualTo(before));

      // The phone is unlocked again.
      link.refusal = null;
      await console.resumed();
      await finished;
      final TakeFolder(:path, :files) = await folder();
      expect(files, TakeFiles.everyTrack);
      final reply = await link.takeFiles(console.access!, id);
      for (final file in reply.files) {
        if (file.name.startsWith('stems/dry')) continue;
        expect(File('$path/${file.name}').lengthSync(), file.bytes);
      }
    });

    test('its loops and its inputs have a picture and a fader', () async {
      await downloads.getTracks(id);
      final balance = BalanceCubit(takes: takes, edits: edits, takeId: id);
      addTearDown(balance.close);
      final drawn = await balance.stream.firstWhere(
        (state) => state.pictures != null,
      );
      expect(drawn.take!.tracks, isNotEmpty);
      expect(drawn.pictures, hasLength(drawn.take!.tracks.length));
      for (final picture in drawn.pictures!) {
        expect(picture, hasLength(kPeakCount));
        expect(picture, contains(greaterThan(0)));
      }
    });

    test('it is sent as one file without a seam between its two parts, as long '
        'as it was trimmed', () async {
      await downloads.getTracks(id);
      final TakeFolder(:path, :frames, :sampleRate) = await folder();
      final parts = [
        for (final part in ['master-001.wav', 'master-002.wav'])
          WavCodec.decodeFloat32(File('$path/$part').readAsBytesSync()),
      ];
      final seam = parts.first.frames;
      expect(seam + parts.last.frames, frames);
      final from = seam - sampleRate;
      await takes.setTrim(id, TakeStretch(from: from, to: seam + sampleRate));

      final send = SendCubit(
        takeId: id,
        name: 'Rehearsal at home',
        at: null,
        console: console,
        takes: takes,
        edits: edits,
        screen: ScreenRepository(screen: FakeScreenClient()),
      );
      addTearDown(send.close);
      await pumpEventQueue();
      final done = send.stream.firstWhere(
        (state) => state.step == SendStep.done,
      );
      await send.send();
      await done;

      final file = File(sharing.shared.single.single);
      expect(file.path, endsWith('/Rehearsal at home.wav'));
      final (:rate, :channels, :samples) = _read24(file.readAsBytesSync());
      expect((rate, channels), (sampleRate, 2));
      expect(samples.length, 2 * 2 * sampleRate);
      final played = [for (final part in parts) ...part.samples];
      // The first and the last moment are ramped: they are cut.
      final ramp = sampleRate ~/ 50 * 2;
      for (var at = ramp; at < samples.length - ramp; at++) {
        expect(samples[at], closeTo(played[from * 2 + at], 2 / 0x7fffff));
      }
    });
  });
}

/// A file of 24-bit samples, which are its last chunk.
({int rate, int channels, List<double> samples}) _read24(Uint8List wav) {
  final data = ByteData.sublistView(wav);
  var chunk = 12;
  while (String.fromCharCodes(wav, chunk, chunk + 4) != 'data') {
    chunk += 8 + data.getUint32(chunk + 4, Endian.little);
  }
  final start = chunk + 8;
  return (
    rate: data.getUint32(24, Endian.little),
    channels: data.getUint16(22, Endian.little),
    samples: [
      for (var at = start; at + 2 < wav.length; at += 3)
        ((data.getInt8(at + 2) << 16) | data.getUint16(at, Endian.little)) /
            0x800000,
    ],
  );
}
