import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:pairing_crypto/pairing_crypto.dart';

/// The codes that the console shows, one after another, while its page is open,
/// and the exchanges in which devices show that they have one.
///
/// Each address on the network may begin one exchange a second, and all of them
/// together [_maxTries]. An exchange is one try of one code. That is 600 of the
/// million codes while one is shown, a chance of 1 in 1,600. A wrong code
/// changes nothing on the console, and one device that sends them all the time
/// keeps no other from pairing.
class PairingCodes {
  /// Creates [PairingCodes] over the time [_now], in µs. [_newId] makes the id
  /// of each exchange, which nobody can guess. [_onChanged] is called for each
  /// new [code].
  new({
    required this._random,
    required this._now,
    required this._newId,
    required this._onChanged,
  });

  static const Duration _lifetime = Duration(minutes: 2);
  static const Duration _exchangeLifetime = Duration(seconds: 30);
  static const Duration _betweenTries = Duration(seconds: 1);
  static const int _maxTries = 5;

  final Random _random;
  final int Function() _now;
  final String Function() _newId;
  final void Function() _onChanged;

  String? _code;
  int? _endsAt;
  Timer? _expiry;

  /// When each address last tried, within [_betweenTries].
  final Map<String, int> _tries = {};

  /// The exchanges by their ids. The limit on tries keeps them few.
  final Map<String, OpenExchange> _exchanges = {};

  /// The code now, or null while the page is closed.
  String? get code => _code;

  /// When [code] ends, in µs.
  int? get endsAt => _endsAt;

  /// Shows a code, unless one is shown already.
  void open() {
    if (_code == null) _renew();
  }

  /// Ends the code and the exchanges.
  void close() {
    _expiry?.cancel();
    _expiry = null;
    _code = null;
    _endsAt = null;
    endExchanges();
    _onChanged();
  }

  /// Ends the exchanges. The code stays.
  void endExchanges() => _exchanges.clear();

  /// Ends the exchange that [installId] paired with.
  void forget(String installId) =>
      _exchanges.removeWhere((_, exchange) => exchange._pairedBy == installId);

  /// Begins an exchange with the device at [address], over a connection that
  /// shows [certificateDer], or says why not.
  PairStartReply start(
    PairStartAsk ask, {
    required String address,
    required List<int> certificateDer,
  }) {
    final code = _code;
    if (code == null) return const PairRefused(.pairingClosed);
    final now = _now();
    _tries.removeWhere((_, at) => now - at >= _betweenTries.inMicroseconds);
    if (_tries.containsKey(address) || _tries.length >= _maxTries) {
      return const PairRefused(.slowDown);
    }
    _tries[address] = now;
    _endOldExchanges();
    final exchange = PairingExchange(
      .console,
      code: code,
      certificateDer: certificateDer,
    );
    final PairingProofs proofs;
    try {
      proofs = exchange.finish(ask.message);
    } on FormatException {
      return const PairRefused(.badMessage);
    }
    final id = _newId();
    _exchanges[id] = OpenExchange._(
      proofs,
      endsAt: now + _exchangeLifetime.inMicroseconds,
    );
    return PairStarted(exchangeId: id, message: exchange.message);
  }

  /// The exchange of a device that had the code, or null for one that had not.
  /// The first good [ask] of an exchange uses the code up. The same device may
  /// repeat it, because the answer may have been lost on the way.
  OpenExchange? finish(PairFinishAsk ask) {
    _endOldExchanges();
    final exchange = _exchanges[ask.exchangeId];
    if (exchange == null) return null;
    if (!exchange._proofs.isTheirs(ask.proof)) {
      _exchanges.remove(ask.exchangeId);
      return null;
    }
    if (exchange._pairedBy == null) {
      exchange._pairedBy = ask.installId;
      _exchanges.removeWhere((_, other) => other._pairedBy == null);
      _renew();
    }
    return exchange._pairedBy == ask.installId ? exchange : null;
  }

  void _endOldExchanges() {
    final now = _now();
    _exchanges.removeWhere((_, exchange) => now >= exchange._endsAt);
  }

  void _renew() {
    _code = '${_random.nextInt(1000000)}'.padLeft(6, '0');
    _endsAt = _now() + _lifetime.inMicroseconds;
    _expiry?.cancel();
    _expiry = Timer(_lifetime, _renew);
    _onChanged();
  }
}

/// An exchange that has begun.
class OpenExchange {
  new _(this._proofs, {required this._endsAt});

  final PairingProofs _proofs;

  /// When it ends, in µs.
  final int _endsAt;

  /// The install id of the device that it paired, or null before that.
  String? _pairedBy;

  /// What the device got. Every repeat gets the same: a first one that arrives
  /// last must not take away what the device kept.
  PairAccepted? accepted;

  /// The console's proof that it has the code.
  Uint8List get proof => _proofs.mine;
}
