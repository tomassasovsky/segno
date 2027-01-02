@Tags(['fuzz'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:companion_repository/system.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/companion/application/takes_area.dart';

import '../helpers/companion_rig.dart';

/// Keeps the devices of one console.
class _Store implements CompanionDeviceStore {
  CompanionSettings _saved = const CompanionSettings();

  @override
  Future<CompanionSettings> load() async => _saved;

  @override
  Future<void> save(CompanionSettings settings) async => _saved = settings;
}

void main() {
  group('$TakesArea over the native engine', () {
    late CompanionRig rig;

    setUp(() async {
      // Widget tests in the same run answer every request with 400.
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      rig = await CompanionRig.boot();
    });

    TakesInfo? shown() =>
        rig.bridge.view(
              boards: const {},
              language: 'en',
              shelf: false,
            )[StateKeys.takes]
            as TakesInfo?;

    /// Records a take of about [length] and gives it as the console has it.
    Future<CaptureSummary> take([
      Duration length = const Duration(milliseconds: 200),
    ]) async {
      expect(await rig.performance.arm(), EngineResult.ok);
      await Future<void>.delayed(length);
      await rig.performance.disarmAndFinalize();
      await rig.until(
        () => rig.performance.renderingTake == null,
        what: 'end of the stems',
      );
      return (await rig.performance.listCaptures()).first;
    }

    /// Waits until a phone is shown exactly the takes with [names].
    Future<TakesInfo> listed(List<String> names) async {
      bool isThere() =>
          shown()?.items.map((item) => item.name).join('|') == names.join('|');
      await rig.until(isThere, what: 'takes $names');
      return shown()!;
    }

    test('lists the takes, the newest first, as they come and go', () async {
      expect((await listed([])).items, isEmpty);
      final first = await take();
      final info = await listed([first.name]);
      final item = info.items.single;
      expect(item.id, first.takeId);
      // A slow machine records for longer than it was asked to, never for much
      // less.
      expect(item.seconds, greaterThan(.05));
      expect(
        item.seconds,
        closeTo(first.durationFrames / first.sampleRate, .001),
      );
      expect(item.bytes, first.bytes);
      expect(item.stems, StemsStatus.ready);
      // Without its zone the time means another moment on another device.
      expect(item.at!.isUtc, isTrue);
      expect(item.at!.isAtSameMomentAs(first.startedAt!), isTrue);

      final renamed = await rig.performance.renameCapture(first, 'Rehearsal');
      expect((await listed(['Rehearsal'])).items.single.id, first.takeId);
      // The time in a take's folder has whole seconds.
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      final second = await take();
      await listed([second.name, 'Rehearsal']);
      await rig.performance.deleteCapture(renamed);
      await listed([second.name]);
    });

    test('says while the stems are made', () async {
      await rig.record(0);
      expect(await rig.performance.arm(), EngineResult.ok);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      // They can be made before the takes are listed.
      rig.engine.holdStems = true;
      await rig.performance.disarmAndFinalize();
      StemsStatus? stems() => shown()?.items.firstOrNull?.stems;
      await rig.until(() => stems() != null, what: 'take');
      expect(stems(), StemsStatus.coming);

      rig.engine.makeStems();
      await rig.until(() => stems() == StemsStatus.ready, what: 'stems');
    });

    test('serves the files of a take, and none of one that is gone', () async {
      final made = await take();
      final served = (await rig.bridge.takeFiles(made.takeId))!;
      expect(served.sampleRate, made.sampleRate);
      expect([
        for (final file in served.files) file.name,
      ], rig.performance.companionFiles(made).map((file) => file.name));
      for (final file in served.files) {
        expect(file.bytes, File(file.path).lengthSync());
        expect(file.etag, matches(RegExp(r'^"\d+-\d+"$')));
      }
      final part = made.parts.first;
      expect(
        served.files.firstWhere((file) => file.name == part.file).frames,
        part.frames,
      );

      await rig.performance.deleteCapture(made);
      // At once, before the console has said that it is gone.
      expect(await rig.bridge.takeFiles(made.takeId), isNull);
      expect(
        await rig.bridge.takePeaks(made.takeId),
        const PeaksRefused(RouteReason.notFound),
      );
      expect(await rig.bridge.takeFiles('../sessions'), isNull);
    });

    test('a take gets its listening copy, and a phone is told', () async {
      final made = await take();
      final before = (await listed([made.name])).items.single.bytes;

      rig.performance.makeListeningCopies();
      await rig.until(
        () => shown()?.items.single.bytes != before,
        what: 'news of the listening copy',
      );

      final main = made.masterParts.single;
      final served = (await rig.bridge.takeFiles(made.takeId))!.files
          .firstWhere((file) => file.name == main.file);
      expect(served.path, '${made.path}/listening/${main.file}');
      // A header, and 24 bits for each sample of two channels.
      expect(served.bytes, 44 + main.frames * 6);
      expect(File('${made.path}/${main.file}').lengthSync(), main.bytes);
    });

    test('serves the listening copy as the main recording', () async {
      final made = await take();
      final main = made.masterParts.single;
      final copy = File('${made.path}/listening/${main.file}')
        ..createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);
      final again = await rig.performance.renameCapture(made, 'Rehearsal');
      await listed(['Rehearsal']);

      final served = (await rig.bridge.takeFiles(made.takeId))!.files
          .firstWhere((file) => file.name == main.file);

      expect(copy.existsSync(), isFalse);
      expect(served.path, '${again.path}/listening/${main.file}');
      expect(served.bytes, 3);
      expect(served.frames, main.frames);
    });

    test('draws a take only while nothing plays or is recorded', () async {
      final made = await take();
      await rig.record(0);
      expect(
        await rig.bridge.takePeaks(made.takeId),
        const PeaksRefused(RouteReason.playing),
      );
      expect(await rig.performance.arm(), EngineResult.ok);
      expect(
        await rig.bridge.takePeaks(made.takeId),
        const PeaksRefused(RouteReason.takeRunning),
      );
      await rig.performance.disarmAndFinalize();
      expect(await rig.run(const Stop()), const CommandAnswer.ok());
      await rig.until(
        () => rig.performance.renderingTake == null,
        what: 'end of the stems',
      );

      final picture = await rig.bridge.takePeaks(made.takeId);
      expect(picture, isA<PeaksReady>());
      expect((picture as PeaksReady).bytes, isNotEmpty);
      // One that was made is there while the music plays, too.
      await rig.run(const Play());
      await rig.until(() => rig.transport.playing, what: 'music');
      expect(await rig.bridge.takePeaks(made.takeId), picture);
    });

    group('a download', () {
      late CompanionRepository companion;
      late HttpClient http;
      const token = 'token-of-the-phone';

      setUp(() async {
        http = HttpClient()
          // It encrypts every connection, and takes any certificate.
          ..connectionFactory = (uri, _, _) => SecureSocket.startConnect(
            uri.host,
            uri.port,
            onBadCertificate: (_) => true,
          );
        companion = CompanionRepository(
          server: const HttpCompanionServerClient(),
          store: _Store()
            .._saved = CompanionSettings(
              devices: [
                CompanionDevice(
                  id: 'phone',
                  installId: 'phone',
                  name: 'Phone',
                  pairedAt: DateTime(2026),
                  // The SHA-256 of [token].
                  tokenHash:
                      '62eb4fb7ad7cf7c710bca32793cad222'
                      'b99112e64e388687efa0ad54e4dfcef7',
                ),
              ],
            ),
          consoleName: 'Segno',
          log: rig.log.sink.warn,
        )..attach(rig.bridge);
        await companion.setEnabled(enabled: true);
        expect(companion.state.status, CompanionStatus.on);
      });

      tearDown(() async {
        http.close(force: true);
        await companion.close();
      });

      /// A take whose mix takes the server about a second to send.
      Future<({CaptureSummary take, ServedFile mix})> longTake() async {
        final made = await take();
        final name = made.parts.first.file;
        File('${made.path}/$name').openSync(mode: FileMode.append)
          ..truncateSync(16 * 1024 * 1024)
          ..closeSync();
        final served = await rig.bridge.takeFiles(made.takeId);
        return (
          take: made,
          mix: served!.files.firstWhere((file) => file.name == name),
        );
      }

      Future<HttpClientResponse> ask(
        String takeId,
        ServedFile file, {
        int from = 0,
      }) async {
        final request = await http.get(
          '127.0.0.1',
          kCompanionPort,
          '/takes/$takeId/files/${file.name}',
        );
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        if (from > 0) {
          request.headers
            ..set(HttpHeaders.rangeHeader, 'bytes=$from-')
            ..set(HttpHeaders.ifRangeHeader, file.etag);
        }
        return await request.close();
      }

      /// Reads [response] to its end, or to where it was cut, and gives how
      /// many bytes came. When the first are there it takes no more until
      /// [onFirst] is done, so that the rest is still to be sent then.
      Future<int> read(
        HttpClientResponse response, {
        Future<void> Function()? onFirst,
      }) async {
        var bytes = 0;
        try {
          await for (final chunk in response) {
            final isFirst = bytes == 0;
            bytes += chunk.length;
            if (isFirst) await onFirst?.call();
          }
        } on HttpException {
          // It was cut.
        }
        return bytes;
      }

      Future<String> reasonOf(HttpClientResponse response) async =>
          CompanionCodec.decodeBody(
                await utf8.decodeStream(response),
              )['reason']!
              as String;

      test('stops for a take, which nothing refuses, and goes on after '
          'it', () async {
        final (:take, :mix) = await longTake();
        final response = await ask(take.takeId, mix);
        expect(response.statusCode, HttpStatus.ok);
        final got = await read(
          response,
          onFirst: () async =>
              expect(await rig.performance.arm(), EngineResult.ok),
        );
        expect(got, inExclusiveRange(0, mix.bytes));
        expect(rig.performance.armedDirectory, isNotNull);
        expect(
          await reasonOf(await ask(take.takeId, mix, from: got)),
          RouteReason.takeRunning.name,
        );

        await rig.performance.disarmAndFinalize();
        expect(await rig.performance.listCaptures(), hasLength(2));
        final rest = await ask(take.takeId, mix, from: got);
        expect(rest.statusCode, HttpStatus.partialContent);
        expect(got + await read(rest), mix.bytes);
        expect(rig.log.lines, isEmpty);
      });

      test('goes on when the take is renamed, and finds none that was '
          'deleted', () async {
        final (:take, :mix) = await longTake();
        late CaptureSummary renamed;
        final got = await read(
          await ask(take.takeId, mix),
          onFirst: () async =>
              renamed = await rig.performance.renameCapture(take, 'Rehearsal'),
        );
        expect(got, mix.bytes);
        // The rest of one that broke off is found under the new name.
        final rest = await ask(take.takeId, mix, from: got - 10);
        expect(rest.statusCode, HttpStatus.partialContent);
        expect(await read(rest), 10);

        await rig.performance.deleteCapture(renamed);
        final gone = await ask(take.takeId, mix, from: 10);
        expect(gone.statusCode, HttpStatus.notFound);
        expect(await reasonOf(gone), RouteReason.notFound.name);
      });
    });
  });
}
