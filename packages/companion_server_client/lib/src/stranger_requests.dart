/// How many requests without a paired device's token one address may have
/// answered in a second. The app sends one at a time.
const int kMaxStrangerRequestsPerAddress = 20;

/// How many of those all addresses together may have answered in a second.
const int kMaxStrangerRequests = 60;

/// Counts the requests of devices that are not paired. The console answers them
/// on the isolate that also draws its screen, and a device that asks without a
/// pause would slow that.
class StrangerRequests {
  /// Creates [StrangerRequests] over the time [_elapsed].
  new(this._elapsed);

  final Duration Function() _elapsed;
  int? _second;
  int _total = 0;
  final Map<String, int> _asked = {};

  /// Counts one request of [address], and says whether to answer it.
  bool mayAnswer(String address) {
    final second = _elapsed().inSeconds;
    if (second != _second) {
      _second = second;
      _total = 0;
      _asked.clear();
    }
    final asked = _asked[address] ?? 0;
    if (_total >= kMaxStrangerRequests ||
        asked >= kMaxStrangerRequestsPerAddress) {
      return false;
    }
    _total++;
    _asked[address] = asked + 1;
    return true;
  }
}
