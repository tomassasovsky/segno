import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/both_ends.dart';

const _name = 'stems/wet/Voz baja #1.wav';

void main() {
  group('The files of a take', () {
    late BothEnds ends;
    late Device tablet;
    late Directory folder;
    late File onConsole;
    late File here;
    late ConsoleAccess access;

    /// Writes [megabytes] of noise as the take's one file.
    Future<Uint8List> write(int megabytes, {int seed = 7}) async {
      final random = Random(seed);
      final words = Uint32List.fromList([
        for (var i = 0; i < megabytes * 1024 * 256; i++)
          random.nextInt(0xFFFFFFFF),
      ]);
      final bytes = words.buffer.asUint8List();
      // As a new file: the console never writes into one that it lists.
      await onConsole.parent.delete(recursive: true);
      await onConsole.parent.create(recursive: true);
      await onConsole.writeAsBytes(bytes);
      ends.console.takes['take-1'] = ServedTake(
        files: [
          ServedFile(
            name: _name,
            path: onConsole.path,
            bytes: bytes.length,
            etag: '"${bytes.length}-$seed"',
            frames: 256,
          ),
        ],
        sampleRate: 48000,
      );
      return bytes;
    }

    Stream<int> download(TakeFileInfo file) => tablet.client.download(
      access,
      takeId: 'take-1',
      file: file,
      to: here.path,
    );

    Future<TakeFileInfo> theFile() async =>
        (await tablet.client.takeFiles(access, 'take-1')).files.single;

    setUp(() async {
      ends = await BothEnds.start();
      tablet = await ends.linked('tablet');
      access = tablet.app.access!;
      folder = await Directory.systemTemp.createTemp('segno-end-to-end-');
      addTearDown(() => folder.delete(recursive: true));
      onConsole = File('${folder.path}/console/$_name');
      await onConsole.parent.create(recursive: true);
      here = File('${folder.path}/tablet/$_name');
    });

    test('come whole over a network that cuts them twice', () async {
      final bytes = await write(3);
      final file = await theFile();
      expect(file.name, _name);
      expect(file.frames, 256);

      var from = 0;
      for (var cut = 0; cut < 2; cut++) {
        ends.network.cutAfter = 1024 * 1024;
        final heard = <int>[];
        await expectLater(
          download(file).forEach(heard.add),
          throwsA(isA<NoConsole>()),
        );
        expect(heard.first, from);
        from = heard.last;
        expect(from, inExclusiveRange(0, bytes.length));
        expect(here.existsSync(), isFalse);
      }

      expect(await download(file).first, from);
      expect(await download(file).last, bytes.length);
      expect(await here.readAsBytes(), bytes);

      // The control of the console came back by itself.
      await tablet.online();
      await ends.expectSame([tablet]);
    });

    test('start again when the console made them anew meanwhile', () async {
      await write(3);
      ends.network.cutAfter = 1024 * 1024;
      await expectLater(
        download(await theFile()).last,
        throwsA(isA<NoConsole>()),
      );

      final bytes = await write(2, seed: 8);
      final heard = await download(await theFile()).toList();
      expect(heard.first, 0);
      expect(await here.readAsBytes(), bytes);
    });

    test('go on while the console still sends the download that died, and the '
        'control goes on as well', () async {
      final bytes = await write(24);
      final file = await theFile();
      final died = expectLater(download(file).last, throwsA(isA<NoConsole>()));
      await until(
        () => File('${here.path}.part').existsSync(),
        what: 'the first bytes',
      );
      ends.network.stall();
      // The app is closed and opened, and nothing tells the console.
      final again = File('${folder.path}/again.wav');
      expect(
        await tablet.client
            .download(access, takeId: 'take-1', file: file, to: again.path)
            .last,
        bytes.length,
      );
      expect(await again.readAsBytes(), bytes);

      await tablet.online();
      await ends.expectSame([tablet]);
      ends.network.cut();
      await died;
    });

    test('wait while the console records, and come after it', () async {
      final bytes = await write(8);
      final file = await theFile();
      final cut = expectLater(download(file).last, throwsA(isA<NoConsole>()));
      await until(
        () => File('${here.path}.part').existsSync(),
        what: 'the first bytes',
      );
      ends.console.armed = true;
      await cut;
      await expectLater(download(file).last, throwsA(isA<TakeRunning>()));
      expect(
        await tablet.app.send(const SetTrackLevel(channel: 0, gain: .5)),
        const CommandAnswer.ok(),
      );

      ends.console.armed = false;
      await pumpEventQueue();
      expect(await download(file).last, bytes.length);
      expect(await here.readAsBytes(), bytes);
    });

    test('have a picture, also one that the console takes long to '
        'make', () async {
      await write(1);
      // It reads the whole recording for it, which can be an hour long.
      ends.console.onPeaks = () =>
          Future.delayed(const Duration(milliseconds: 5500));

      final peaks = await tablet.client.takePeaks(access, 'take-1');

      expect(peaks[3], 200);
      expect(peaks, hasLength(kPeakCount));
    });

    test('are gone with the take', () async {
      await write(1);
      final file = await theFile();
      ends.console.takes.clear();

      for (final asked in [
        () => tablet.client.takeFiles(access, 'take-1'),
        () => tablet.client.takePeaks(access, 'take-1'),
        () => download(file).last,
      ]) {
        await expectLater(asked(), throwsA(isA<NotFound>()));
      }
    });
  });
}
