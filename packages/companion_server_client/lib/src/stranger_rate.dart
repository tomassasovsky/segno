/// How many requests without a paired device's token one address may have
/// answered in a second. The app sends one at a time.
const int kMaxStrangerRequestsPerAddress = 20;

/// How many of those all addresses together may have answered in a second.
const int kMaxStrangerRequests = 60;

/// How many TLS handshakes one address may begin in a second that no paired
/// device has used. One costs the console far more than a request.
const int kMaxStrangerHandshakesPerAddress = 10;

/// How many of those all addresses together may begin in a second.
const int kMaxStrangerHandshakes = 20;

/// Counts what devices that are not paired ask in a second. The console does
/// the work on the isolate that also draws its screen, and a device that asks
/// without a pause would slow that.
class StrangerRate {
  /// Creates a [StrangerRate] over the time [_elapsed], which allows
  /// [_perAddress] a second to one address and [_inAll] to all of them.
  new(this._elapsed, {required this._perAddress, required this._inAll});

  final Duration Function() _elapsed;
  final int _perAddress;
  final int _inAll;
  int? _second;
  int _total = 0;
  final Map<String, int> _asked = {};

  /// Counts one more of [address], and says whether it may have it.
  bool allows(String address) {
    final second = _elapsed().inSeconds;
    if (second != _second) {
      _second = second;
      _total = 0;
      _asked.clear();
    }
    final asked = _asked[address] ?? 0;
    if (_total >= _inAll || asked >= _perAddress) return false;
    _total++;
    _asked[address] = asked + 1;
    return true;
  }
}
