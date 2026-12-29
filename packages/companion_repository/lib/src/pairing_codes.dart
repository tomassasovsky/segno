import 'dart:async';
import 'dart:math';

import 'package:companion_protocol/companion_protocol.dart';

/// The codes that the console shows, one after another, while its page is open.
class PairingCodes {
  /// Creates [PairingCodes] over the time [_now], in µs. [_onChanged] is called
  /// for each new [code].
  new({required this._random, required this._now, required this._onChanged});

  static const Duration _lifetime = Duration(minutes: 2);
  static const Duration _reuse = Duration(seconds: 30);
  static const Duration _betweenTries = Duration(seconds: 1);
  static const int _maxWrong = 5;

  final Random _random;
  final int Function() _now;
  final void Function() _onChanged;

  String? _code;
  int? _endsAt;
  Timer? _expiry;
  int _wrong = 0;
  int? _lastTry;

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

  /// Why [ask] may not pair, or null when it may.
  RouteReason? refusalOf(PairAsk ask) {
    if (_code == null) return RouteReason.pairingClosed;
    final now = _now();
    if (_lastTry case final last?
        when now - last < _betweenTries.inMicroseconds) {
      return RouteReason.slowDown;
    }
    _lastTry = now;
    // The answer to its first try may have been lost on the way.
    if (_used[ask.installId] case final used?
        when used.code == ask.code && now <= used.until) {
      return null;
    }
    if (ask.code != _code) {
      _wrong++;
      if (_wrong == _maxWrong) _renew();
      return RouteReason.wrongCode;
    }
    _used[ask.installId] = (code: ask.code, until: now + _reuse.inMicroseconds);
    _renew();
    return null;
  }

  void _renew() {
    _code = '${_random.nextInt(1000000)}'.padLeft(6, '0');
    _endsAt = _now() + _lifetime.inMicroseconds;
    _wrong = 0;
    _expiry?.cancel();
    _expiry = Timer(_lifetime, _renew);
    _onChanged();
  }
}
