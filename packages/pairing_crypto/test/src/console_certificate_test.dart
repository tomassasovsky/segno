import 'dart:convert';
import 'dart:io';

import 'package:pairing_crypto/pairing_crypto.dart';
import 'package:test/test.dart';

void main() {
  group(ConsoleCertificate, () {
    late ConsoleCertificate certificate;

    setUp(() => certificate = ConsoleCertificate.generate());

    group('generate', () {
      test('makes another certificate and key each time', () {
        final other = ConsoleCertificate.generate();

        expect(other.der, isNot(certificate.der));
        expect(other.privateKeyPem, isNot(certificate.privateKeyPem));
      });

      test(
        'makes one that a TLS 1.3 server shows and a device receives',
        () async {
          final server = await SecureServerSocket.bind(
            InternetAddress.loopbackIPv4,
            0,
            SecurityContext()
              ..useCertificateChainBytes(ascii.encode(certificate.pem))
              ..usePrivateKeyBytes(ascii.encode(certificate.privateKeyPem))
              ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3,
          );
          addTearDown(server.close);
          server.listen((socket) => socket.write('hello'));
          X509Certificate? seen;

          final socket = await SecureSocket.connect(
            server.address,
            server.port,
            context: SecurityContext(),
            onBadCertificate: (shown) {
              seen = shown;
              return true;
            },
          );
          addTearDown(socket.destroy);

          expect(utf8.decode(await socket.first), 'hello');
          expect(seen?.der, certificate.der);
          expect(seen?.subject, '/CN=Segno');
          expect(seen?.issuer, '/CN=Segno');
        },
      );

      test('makes one that is valid whatever a console says the time is', () {
        final text = utf8.decode(certificate.der, allowMalformed: true);

        expect(text, contains('200101000000Z'));
        expect(text, contains('99991231235959Z'));
      });
    });

    test('is the same one when it was saved and read again', () {
      final read = ConsoleCertificate(
        pem: certificate.pem,
        privateKeyPem: certificate.privateKeyPem,
      );

      expect(read, certificate);
      expect(read.der, certificate.der);
    });

    test('keeps its private key out of its text', () {
      expect('$certificate', isNot(contains('PRIVATE KEY')));
    });
  });
}
