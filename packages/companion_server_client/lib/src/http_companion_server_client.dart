import 'package:companion_server_client/src/companion_requests.dart';
import 'package:companion_server_client/src/companion_server_client.dart';

/// The [CompanionServerClient] over `dart:io`.
class HttpCompanionServerClient implements CompanionServerClient {
  /// Creates an [HttpCompanionServerClient].
  const new();

  // The server itself comes with SEG-295's next part. Until then the console
  // reports a server that did not start.
  @override
  Future<CompanionServer> bind({
    required int port,
    required CompanionRequests requests,
  }) => Future.error(const CompanionBindException('no server yet'));
}
