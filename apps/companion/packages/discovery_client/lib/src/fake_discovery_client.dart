import 'dart:async';

import 'package:discovery_client/src/discovery_client.dart';

/// A network with the consoles that a test puts there.
class FakeDiscoveryClient implements DiscoveryClient {
  final List<StreamController<List<FoundConsole>>> _searches = [];

  List<FoundConsole> _there = const [];

  /// The consoles that are there. Everyone who looks hears of a change.
  List<FoundConsole> get there => _there;

  set there(List<FoundConsole> consoles) {
    _there = consoles;
    for (final search in _searches) {
      search.add(consoles);
    }
  }

  /// Whether somebody looks.
  bool get searching => _searches.isNotEmpty;

  @override
  Stream<List<FoundConsole>> find() {
    late final StreamController<List<FoundConsole>> search;
    search = StreamController(
      onListen: () {
        _searches.add(search);
        search.add(_there);
      },
      onCancel: () => _searches.remove(search),
    );
    return search.stream;
  }
}
