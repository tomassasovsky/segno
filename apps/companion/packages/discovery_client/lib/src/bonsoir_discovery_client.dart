import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:discovery_client/src/discovery_client.dart';

/// What a console announces: `kCompanionServiceType` of companion_protocol,
/// which this package does not use.
const String _serviceType = '_segno._tcp';

/// The [DiscoveryClient] of Android and iOS, over bonsoir.
class BonsoirDiscoveryClient implements DiscoveryClient {
  /// Creates a [BonsoirDiscoveryClient] that makes a new [discovery] for each
  /// search.
  new({BonsoirDiscovery Function() discovery = _newDiscovery})
    : _newSearch = discovery;

  final BonsoirDiscovery Function() _newSearch;

  // Without its log, which would have the addresses.
  static BonsoirDiscovery _newDiscovery() =>
      BonsoirDiscovery(type: _serviceType, printLogs: false);

  @override
  Stream<List<FoundConsole>> find() {
    late final _Search search;
    late final StreamController<List<FoundConsole>> consoles;
    consoles = StreamController(
      onListen: () => search = _Search(_newSearch(), consoles.add),
      onCancel: () => search.stop(),
    );
    return consoles.stream;
  }
}

/// One search of the network, from the first listener to its end.
class _Search {
  new(this._discovery, this._tell) {
    _started = _start();
  }

  final BonsoirDiscovery _discovery;
  final void Function(List<FoundConsole> consoles) _tell;

  final Map<String, FoundConsole> _consoles = {};
  StreamSubscription<BonsoirDiscoveryEvent>? _events;
  late final Future<void> _started;
  bool _stopped = false;

  Future<void> _start() async {
    _tell(const []);
    try {
      await _discovery.initialize();
      if (_stopped) return;
      _events = _discovery.eventStream?.listen(_hear, onError: (_) {});
      await _discovery.start();
    } on Exception {
      // No network, no permission: nobody is there.
    }
  }

  Future<void> stop() async {
    _stopped = true;
    // The system does not end a search that is still beginning.
    await _started;
    await _events?.cancel();
    try {
      await _discovery.stop();
    } on Exception {
      // It never began.
    }
  }

  void _hear(BonsoirDiscoveryEvent event) {
    switch (event) {
      // It has no address yet.
      case BonsoirDiscoveryServiceFoundEvent(:final service):
        unawaited(_resolve(service));
      case BonsoirDiscoveryServiceResolvedEvent(:final service) ||
          BonsoirDiscoveryServiceUpdatedEvent(:final service):
        final host = _hostOf(service.hostAddresses);
        if (host == null) return;
        final console = FoundConsole(
          name: service.name,
          host: host,
          port: service.port,
        );
        if (_consoles[service.name] == console) return;
        _consoles[service.name] = console;
        _tell([..._consoles.values]);
      case BonsoirDiscoveryServiceLostEvent(:final service):
        if (_consoles.remove(service.name) == null) return;
        _tell([..._consoles.values]);
      case _:
        break;
    }
  }

  Future<void> _resolve(BonsoirService service) async {
    try {
      await _discovery.serviceResolver.resolveService(service);
    } on Exception {
      // It is announced again.
    }
  }

  /// The address to reach a console at: one of version 4 before any other. One
  /// of version 6 for a single wire says nothing without the network card.
  static String? _hostOf(List<String> hosts) {
    final addresses = [
      for (final host in hosts) ?InternetAddress.tryParse(host),
    ];
    return (addresses.where((a) => a.type == .IPv4).firstOrNull ??
            addresses.where((a) => !a.isLinkLocal).firstOrNull)
        ?.address;
  }
}
