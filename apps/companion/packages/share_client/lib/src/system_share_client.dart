import 'package:share_client/src/share_client.dart';
import 'package:share_plus/share_plus.dart';

/// The [ShareClient] of Android and iOS, over share_plus.
class SystemShareClient implements ShareClient {
  /// Creates a [SystemShareClient]. A test gives its own [sheet].
  new({SharePlus? sheet}) : _given = sheet;

  final SharePlus? _given;

  // An iPad shows the sheet in the middle: no caller knows where a button is.
  @override
  Future<void> share(List<String> paths) async {
    try {
      await (_given ?? SharePlus.instance).share(
        ShareParams(files: [for (final path in paths) XFile(path)]),
      );
    } on Exception {
      throw const ShareException();
    }
  }
}
