import 'dart:async';
import 'dart:math';

import 'package:companion_protocol/companion_protocol.dart';

/// The codes that the console shows, one after another, while its page is open.
///
/// Each address on the network may try one code a second, and all of them
/// together [_maxTries]. That is 600 of the million codes while one is shown,
/// a chance of 1 in 1,600. A wrong code changes nothing on the console, and
/// one device that sends them all the time keeps no other from pairing.
class PairingCodes {
  /// Creates [PairingCodes] over the time [_now], in µs. [_onChanged] is called
  /// for each new [code].
  new({required this._random, required this._now, required this._onChanged});

  static const Duration _lifetime = Duration(minutes: 2);
  static const Duration _reuse = Duration(seconds: 30);
  static const Duration _betweenTries = Duration(seconds: 1);
  static const int _maxTries = 5;

  final Random _random;
  final int Function() _now;
  final void Function() _onChanged;

  String? _code;
  int? _endsAt;
  Timer? _expiry;

  /// When each address last tried, within [_betweenTries].
  final Map<String, int> _tries = {};

  /// The code each install id paired with, and until when it may come again.
  final Map<String, ({String code, int until})> _used = {};

  /// The code now, or null while the page is closed.
  String? get code => _code;

  /// When [code] ends, in µs.
  int? get endsAt => _endsAt;

  /// Shows a code, unless one is shown already.
  void open() {
    if (_code == null) _renew();
  }

  /// Ends the code.
  void close() {
    _expiry?.cancel();
    _expiry = null;
    _code = null;
    _endsAt = null;
    _used.clear();
    _onChanged();
  }

  /// Refuses the code that [installId] paired with from now on.
  void forget(String installId) => _used.remove(installId);

  /// Why [ask], which came from [address], may not pair, or null when it may.
  RouteReason? refusalOf(PairAsk ask, {required String address}) {
    if (_code == null) return RouteReason.pairingClosed;
    final now = _now();
    _tries.removeWhere((_, at) => now - at >= _betweenTries.inMicroseconds);
    if (_tries.containsKey(address) || _tries.length >= _maxTries) {
      return RouteReason.slowDown;
    }
    _tries[address] = now;
    // The answer to its first try may have been lost on the way.
    if (_used[ask.installId] case final used?
        when used.code == ask.code && now <= used.until) {
      return null;
    }
    if (ask.code != _code) return RouteReason.wrongCode;
    _used[ask.installId] = (code: ask.code, until: now + _reuse.inMicroseconds);
    _renew();
    return null;
  }

  void _renew() {
    _code = '${_random.nextInt(1000000)}'.padLeft(6, '0');
    _endsAt = _now() + _lifetime.inMicroseconds;
    _expiry?.cancel();
    _expiry = Timer(_lifetime, _renew);
    _onChanged();
  }
}
