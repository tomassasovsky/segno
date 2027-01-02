import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

void main() {
  group(PairingLink, () {
    final id = 'a1' * 32;
    final link = PairingLink(
      consoleId: id,
      code: '058213',
      addresses: const [
        (host: '192.168.1.20', port: 7346),
        (host: 'segno.local', port: 80),
      ],
    );
    final text =
        'segno:pair?v=1&id=$id&code=058213'
        '&at=192.168.1.20:7346&at=segno.local:80';

    test('writes what the QR code says, and reads it again', () {
      expect(link.text, text);
      expect(PairingLink.tryParse(text), link);
    });

    test('reads what another program escaped or put in another order', () {
      expect(
        PairingLink.tryParse(
          'segno:pair?at=192.168.1.20%3A7346&at=segno.local%3A80'
          '&code=058213&id=$id&v=1&more=yes',
        ),
        link,
      );
    });

    for (final (name, other) in [
      ('nothing', ''),
      ('a web page', 'https://example.com/?v=1&id=a&code=058213'),
      ('the code of a Wi-Fi', 'WIFI:S:Stage;T:WPA;P:secret;;'),
      ('another link of this app', text.replaceFirst('pair', 'song')),
      ('escapes that are no text', 'segno:pair?v=%FF'),
      ('broken escapes', 'segno:pair?v=%'),
      ('another version', text.replaceFirst('v=1', 'v=2')),
      ('no version', text.replaceFirst('v=1&', '')),
      ('two codes', '$text&code=111111'),
      ('a short id', text.replaceFirst('id=a1', 'id=')),
      ('a code of five digits', text.replaceFirst('058213', '58213')),
      ('a code of letters', text.replaceFirst('058213', '05821a')),
      ('no address', text.substring(0, text.indexOf('&at='))),
      ('an address without a port', '$text&at=192.168.1.20'),
      ('a port that is none', '$text&at=192.168.1.20:70000'),
      ('port zero', '$text&at=192.168.1.20:0'),
      ('an address with a path', '$text&at=192.168.1.20:80/x'),
    ]) {
      test('does not read $name', () {
        expect(PairingLink.tryParse(other), isNull);
      });
    }

    test('tells the link of a newer console from any other text', () {
      expect(PairingLink.isNewer('segno:pair?v=2&what=changed'), isTrue);
      expect(PairingLink.isNewer(text), isFalse);
      expect(PairingLink.isNewer('segno:pair?v=next'), isFalse);
      expect(PairingLink.isNewer('segno:pair'), isFalse);
      expect(PairingLink.isNewer('https://example.com/?v=2'), isFalse);
    });

    test('keeps the code and the id out of its text', () {
      expect('$link', 'PairingLink(addresses: 2)');
    });
  });
}
