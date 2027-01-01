import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:boring/boring.dart';
import 'package:pairing_crypto/pairing_crypto.dart';
import 'package:test/test.dart';

/// Both sides after their exchange.
typedef _Both = ({PairingProofs app, PairingProofs console});

void main() {
  group(PairingExchange, () {
    final certificate = utf8.encode('the certificate of the console');
    final otherCertificate = utf8.encode('the certificate of somebody else');

    PairingExchange begin(
      PairingSide side, {
      String code = '042917',
      List<int>? seen,
    }) =>
        PairingExchange(side, code: code, certificateDer: seen ?? certificate);

    _Both exchange(PairingExchange app, PairingExchange console) => (
      app: app.finish(console.message),
      console: console.finish(app.message),
    );

    test('ends with proofs that both sides accept for the same code', () {
      final both = exchange(begin(.app), begin(.console));

      expect(both.console.isTheirs(both.app.mine), isTrue);
      expect(both.app.isTheirs(both.console.mine), isTrue);
    });

    // An installed app and a newer console only pair while all of this stays.
    test('agrees with a console written out by hand over BoringSSL', () {
      final app = begin(.app);

      final console = _consoleByHand('042917', certificate, app.message);
      final proofs = app.finish(console.message);

      expect(proofs.mine, console.appProof);
      expect(proofs.isTheirs(console.consoleProof), isTrue);
    });

    test('ends with proofs that neither side accepts for a wrong code', () {
      final both = exchange(begin(.app, code: '042918'), begin(.console));

      expect(both.console.isTheirs(both.app.mine), isFalse);
      expect(both.app.isTheirs(both.console.mine), isFalse);
    });

    test('ends with proofs that neither side accepts when somebody in between '
        'shows the app another certificate', () {
      final both = exchange(
        begin(.app, seen: otherCertificate),
        begin(.console),
      );

      expect(both.console.isTheirs(both.app.mine), isFalse);
      expect(both.app.isTheirs(both.console.mine), isFalse);
    });

    test('does not accept a proof that is sent back', () {
      final both = exchange(begin(.app), begin(.console));

      expect(both.app.isTheirs(both.app.mine), isFalse);
      expect(both.console.isTheirs(both.console.mine), isFalse);
    });

    test('does not accept a proof of an earlier exchange', () {
      final earlier = exchange(begin(.app), begin(.console));
      final both = exchange(begin(.app), begin(.console));

      expect(both.console.isTheirs(earlier.app.mine), isFalse);
    });

    test('does not accept a proof that is cut, too long or empty', () {
      final both = exchange(begin(.app), begin(.console));
      final proof = both.app.mine;

      expect(both.console.isTheirs(proof.sublist(1)), isFalse);
      expect(both.console.isTheirs([...proof, 0]), isFalse);
      expect(both.console.isTheirs([]), isFalse);
    });

    test('shows nothing by which a recording tells the right code', () {
      final app = begin(.app);
      final console = begin(.console);
      final both = exchange(app, console);

      // Whoever recorded it can only play a side again, the right code
      // included, and compare.
      for (final code in ['042917', '042918', '000000']) {
        final asConsole = begin(.console, code: code).finish(app.message);
        final asApp = begin(.app, code: code).finish(console.message);
        expect(asConsole.isTheirs(both.app.mine), isFalse);
        expect(asApp.isTheirs(both.console.mine), isFalse);
      }
    });

    test('sends another message each time', () {
      expect(begin(.app).message, isNot(begin(.app).message));
    });

    group('finish', () {
      test('throws a $FormatException for what is no message', () {
        for (final wrong in [
          <int>[],
          [1, 2, 3],
          List.filled(33, 7),
          // As long as one, but no point of the curve.
          List.filled(32, 2),
        ]) {
          expect(() => begin(.console).finish(wrong), throwsFormatException);
        }
      });

      test('throws a $StateError the second time', () {
        final console = begin(.console)..finish(begin(.app).message);

        expect(() => console.finish(begin(.app).message), throwsStateError);
      });
    });
  });
}

({Uint8List message, Uint8List appProof, Uint8List consoleProof})
_consoleByHand(String code, List<int> certificate, List<int> appMessage) =>
    BoringArena.using((arena) {
      final mine = [...ascii.encode('segno console '), ...certificate];
      final theirs = ascii.encode('segno app');
      final context = arena.register(
        SPAKE2_CTX_new(
          spake2_role_t.spake2_role_bob,
          arena.copyBytes(mine),
          mine.length,
          arena.copyBytes(theirs),
          theirs.length,
        ),
        SPAKE2_CTX_free,
      );
      final length = arena<Size>();
      final message = arena<Uint8>(32);
      final key = arena<Uint8>(64);
      final password = ascii.encode(code);
      SPAKE2_generate_msg(
        context,
        message,
        length,
        32,
        arena.copyBytes(password),
        password.length,
      );
      SPAKE2_process_msg(
        context,
        key,
        length,
        64,
        arena.copyBytes(appMessage),
        appMessage.length,
      );
      Uint8List proof(String label) {
        final out = arena<Uint8>(32);
        HMAC(
          EVP_sha256(),
          key.cast(),
          64,
          arena.copyBytes(ascii.encode(label)),
          label.length,
          out,
          nullptr,
        );
        return Uint8List.fromList(out.asTypedList(32));
      }

      return (
        message: Uint8List.fromList(message.asTypedList(32)),
        appProof: proof('segno pairing app'),
        consoleProof: proof('segno pairing console'),
      );
    });
