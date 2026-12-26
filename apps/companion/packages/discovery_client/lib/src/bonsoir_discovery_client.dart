import 'package:discovery_client/src/discovery_client.dart';

/// The [DiscoveryClient] of Android and iOS, over bonsoir.
class BonsoirDiscoveryClient implements DiscoveryClient {
  /// Creates a [BonsoirDiscoveryClient].
  new();

  // The search comes with a later part of SEG-295. Until then nobody is there.
  @override
  Stream<List<FoundConsole>> find() => Stream.value(const []);
}
