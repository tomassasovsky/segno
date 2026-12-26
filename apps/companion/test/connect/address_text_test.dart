import 'package:companion/connect/address_text.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('consoleAddressOf', () {
    const port = kCompanionPort;
    for (final (text, address) in const [
      ('segno.local', ConsoleAddress('segno.local', port)),
      (' 192.168.1.20 ', ConsoleAddress('192.168.1.20', port)),
      ('192.168.1.20:8000', ConsoleAddress('192.168.1.20', 8000)),
      ('fd00::12', ConsoleAddress('fd00::12', port)),
      ('[fd00::12]:8000', ConsoleAddress('fd00::12', 8000)),
    ]) {
      test('reads "$text"', () => expect(consoleAddressOf(text), address));
    }

    for (final text in const [
      '',
      ' ',
      'my segno',
      'segno.local/hello',
      'http://segno.local',
      'me@segno.local',
      'segno.local:99999',
      'segno.local:port',
    ]) {
      test('takes "$text" for no address', () {
        expect(consoleAddressOf(text), isNull);
      });
    }
  });
}
