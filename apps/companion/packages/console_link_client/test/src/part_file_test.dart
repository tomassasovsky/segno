import 'dart:async';
import 'dart:io';

import 'package:console_link_client/console_link_client.dart';
import 'package:console_link_client/src/part_file.dart';
import 'package:test/test.dart';

void main() {
  group('downloadPart', () {
    late Directory folder;

    setUp(() async {
      folder = await Directory.systemTemp.createTemp('part');
    });

    tearDown(() => folder.delete(recursive: true));

    for (final error in [
      TimeoutException('no bytes'),
      const SocketException('gone'),
    ]) {
      test('finds $NoConsole after a ${error.runtimeType}, and keeps what '
          'came', () async {
        final to = '${folder.path}/file';
        final progress = downloadPart(
          to: to,
          ask: (_) async => (
            etag: '"1"',
            from: 0,
            total: 9,
            bytes: () async* {
              yield const [1, 2, 3];
              throw error;
            }(),
          ),
          stop: () {},
        );

        await expectLater(
          progress,
          emitsInOrder([0, 3, emitsError(isA<NoConsole>()), emitsDone]),
        );
        expect(await File('$to.part').readAsBytes(), [1, 2, 3]);
      });
    }
  });
}
