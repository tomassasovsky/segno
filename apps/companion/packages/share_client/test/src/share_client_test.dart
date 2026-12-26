import 'package:flutter_test/flutter_test.dart';
import 'package:share_client/share_client.dart';
import 'package:share_client/testing.dart';

void main() {
  group(SystemShareClient, () {
    test('says that it has no share sheet for now', () {
      expect(
        SystemShareClient().share(const ['/song.wav']),
        throwsA(
          isA<ShareException>().having((e) => '$e', 'text', 'ShareException'),
        ),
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
