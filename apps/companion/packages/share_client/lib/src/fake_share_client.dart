import 'package:share_client/src/share_client.dart';

/// A share sheet that remembers what it was given.
class FakeShareClient implements ShareClient {
  /// The paths of each call, in order.
  final List<List<String>> shared = [];

  @override
  Future<void> share(List<String> paths) async => shared.add(paths);
}
