import 'package:companion/app/font_licenses.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  group('registerFontLicenses', () {
    setUp(LicenseRegistry.reset);
    tearDown(LicenseRegistry.reset);

    test('lists every font of the app with its own licence', () async {
      registerFontLicenses();

      final entries = await LicenseRegistry.licenses.toList();
      expect(
        [for (final entry in entries) ...entry.packages],
        [for (final (font, _) in bundledFontLicenses) font],
      );
      for (final entry in entries) {
        final text = entry.paragraphs.map((each) => each.text).join(' ');
        expect(text, contains('SIL OPEN FONT LICENSE'), reason: '$entry');
      }
    });

    test(
      'reports a licence that cannot be read and lists the others',
      () async {
        final (font, missing) = bundledFontLicenses.first;
        final messenger = binding.defaultBinaryMessenger;
        final bundle = messenger.allMessagesHandler;
        messenger.allMessagesHandler = (channel, handler, message) async {
          final isMissing =
              channel == 'flutter/assets' &&
              const StringCodec().decodeMessage(message) ==
                  Uri.encodeFull(missing);
          return isMissing ? null : await handler?.call(message);
        };
        addTearDown(() => messenger.allMessagesHandler = bundle);
        final reported = <FlutterErrorDetails>[];
        final onError = FlutterError.onError;
        FlutterError.onError = reported.add;
        addTearDown(() => FlutterError.onError = onError);
        registerFontLicenses();

        final entries = await LicenseRegistry.licenses.toList();
        expect(entries, hasLength(bundledFontLicenses.length - 1));
        expect(
          entries.expand((entry) => entry.packages),
          isNot(contains(font)),
        );
        expect(reported, hasLength(1));
      },
    );
  });
}
