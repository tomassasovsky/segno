import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:share_client/share_client.dart';
import 'package:share_client/testing.dart';
import 'package:share_plus/share_plus.dart';

class _MockSharePlus extends Mock implements SharePlus;

void main() {
  group(SystemShareClient, () {
    late _MockSharePlus system;
    late SystemShareClient sheet;

    setUpAll(() => registerFallbackValue(ShareParams(text: '')));

    setUp(() {
      system = _MockSharePlus();
      sheet = SystemShareClient(sheet: system);
    });

    test(
      'shows the sheet with the files, also when nothing is chosen',
      () async {
        when(() => system.share(any())).thenAnswer(
          (_) async => const ShareResult('', ShareResultStatus.dismissed),
        );

        await sheet.share(const ['/drums.wav', '/bass.wav']);

        final params =
            verify(() => system.share(captureAny())).captured.single
                as ShareParams;
        expect(params.files!.map((file) => file.path), [
          '/drums.wav',
          '/bass.wav',
        ]);
      },
    );

    test('throws a $ShareException when the sheet cannot be shown', () {
      when(() => system.share(any()))
          .thenThrow(PlatformException(code: 'Share failed'));

      expect(
        sheet.share(const ['/song.wav']),
        throwsA(
          isA<ShareException>().having((e) => '$e', 'text', 'ShareException'),
        ),
      );
    });

    test('takes the sheet of the system on its own', () {
      TestWidgetsFlutterBinding.ensureInitialized();

      // No test has a system behind the plugin.
      expect(
        SystemShareClient().share(const ['/song.wav']),
        throwsA(isA<ShareException>()),
      );
    });
  });

  group(FakeShareClient, () {
    test('remembers what was shared', () async {
      final sheet = FakeShareClient();

      await sheet.share(const ['/drums.wav', '/bass.wav']);

      expect(sheet.shared, [
        ['/drums.wav', '/bass.wav'],
      ]);
    });
  });
}
