import 'package:share_client/src/share_client.dart';

/// The [ShareClient] of Android and iOS, over share_plus.
class SystemShareClient implements ShareClient {
  /// Creates a [SystemShareClient].
  new();

  // The sheet comes with a later part of SEG-295.
  @override
  Future<void> share(List<String> paths) =>
      Future.error(const ShareException());
}
