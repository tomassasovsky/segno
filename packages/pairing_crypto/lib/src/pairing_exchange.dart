import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:boring/boring.dart';
import 'package:pairing_crypto/src/boring_checks.dart';

/// The two sides of a [PairingExchange].
enum PairingSide {
  /// The device on which the player types the code.
  app,

  /// The console that shows the code.
  console,
}

/// One side of one exchange, in which the app and the console find out whether
/// they have the same code, without sending anything it can be worked out of.
///
/// It is SPAKE2, bound to the certificate that each side sees. With somebody in
/// between who shows their own certificate, the two sides see two, and neither
/// accepts the proof of the other. Whoever does not know the code can try one
/// code for each exchange.
class PairingExchange {
  /// Begins the exchange as [_side], with the [code] of the player and the
  /// certificate of the connection in [certificateDer].
  new(this._side, {required String code, required List<int> certificateDer}) {
    BoringArena.using((arena) {
      final app = utf8.encode('segno app');
      final console = [...utf8.encode('segno console '), ...certificateDer];
      final (role, mine, theirs) = switch (_side) {
        .app => (spake2_role_t.spake2_role_alice, app, console),
        .console => (spake2_role_t.spake2_role_bob, console, app),
      };
      final context = checked(
        SPAKE2_CTX_new(
          role,
          arena.copyBytes(mine),
          mine.length,
          arena.copyBytes(theirs),
          theirs.length,
        ),
      );
      // It frees itself when the other side never answers.
      _context = NativeHandle(context, addresses.SPAKE2_CTX_free);
      final password = utf8.encode(code);
      final out = arena<Uint8>(_messageBytes);
      final length = arena<Size>();
      check(
        SPAKE2_generate_msg(
          context,
          out,
          length,
          _messageBytes,
          arena.copyBytes(password),
          password.length,
        ),
      );
      message = Uint8List.fromList(out.asTypedList(length.value));
    });
  }

  final PairingSide _side;
  late final NativeHandle<SPAKE2_CTX> _context;

  /// What the other side needs. Anybody may see it.
  late final Uint8List message;

  /// Ends the exchange with the [message] of the other side. It can be called
  /// once.
  ///
  /// Throws a [FormatException] when [theirs] is no such message. A wrong code
  /// throws nothing: it shows in the proofs.
  PairingProofs finish(List<int> theirs) {
    try {
      return _context.use((context) => _finish(context, theirs));
    } finally {
      _context.dispose();
    }
  }

  PairingProofs _finish(Pointer<SPAKE2_CTX> context, List<int> theirs) =>
      BoringArena.using((arena) {
        final out = arena<Uint8>(_keyBytes);
        final length = arena<Size>();
        final isMessage = SPAKE2_process_msg(
          context,
          out,
          length,
          _keyBytes,
          arena.copyBytes(theirs),
          theirs.length,
        );
        if (isMessage != 1) {
          ERR_clear_error();
          throw const FormatException('Not a message of a pairing exchange');
        }
        Uint8List proofOf(PairingSide side) {
          final label = utf8.encode('segno pairing ${side.name}');
          final proof = arena<Uint8>(_proofBytes);
          checked(
            HMAC(
              EVP_sha256(),
              out.cast(),
              length.value,
              arena.copyBytes(label),
              label.length,
              proof,
              nullptr,
            ),
          );
          return Uint8List.fromList(proof.asTypedList(_proofBytes));
        }

        return PairingProofs._(
          mine: proofOf(_side),
          theirs: proofOf(_side == .app ? .console : .app),
        );
      });
}

/// The most that BoringSSL writes, its SPAKE2_MAX_MSG_SIZE and
/// SPAKE2_MAX_KEY_SIZE, and the length of a SHA-256.
const int _messageBytes = 32;
const int _keyBytes = 64;
const int _proofBytes = 32;

/// What each side of a [PairingExchange] sends to show that it had the same
/// code and saw the same certificate.
class PairingProofs {
  new _({required this.mine, required this._theirs});

  /// The proof for the other side. The app sends its own first. The console
  /// answers only when that is right, so it notices every wrong try and can
  /// end the exchange before it gives a proof.
  final Uint8List mine;

  final Uint8List _theirs;

  /// Whether [proof] is the one that the other side sends when it had the same
  /// code and saw the same certificate.
  bool isTheirs(List<int> proof) =>
      proof.length == _proofBytes &&
      BoringArena.using(
        (arena) =>
            CRYPTO_memcmp(
              arena.copyBytes(proof),
              arena.copyBytes(_theirs),
              _proofBytes,
            ) ==
            0,
      );
}
