import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('a console goes by the SHA-256 of its certificate', () {
    // The digest of "abc" in FIPS 180-2.
    expect(
      consoleIdOf([0x61, 0x62, 0x63]),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });
}
