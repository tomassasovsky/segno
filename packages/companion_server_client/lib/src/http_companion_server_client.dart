import 'dart:io';

import 'package:companion_server_client/src/companion_requests.dart';
import 'package:companion_server_client/src/companion_server_client.dart';
import 'package:companion_server_client/src/http_companion_server.dart';

/// The [CompanionServerClient] over `dart:io`.
class HttpCompanionServerClient implements CompanionServerClient {
  /// Creates an [HttpCompanionServerClient]. What goes wrong while it answers
  /// goes to [_log], without a proof or a token.
  const new({this._log});

  final void Function(String message)? _log;

  @override
  Future<CompanionServer> bind({
    required int port,
    required String certificate,
    required String privateKey,
    required CompanionRequests requests,
  }) async {
    try {
      return await HttpCompanionServer.open(
        port: port,
        certificate: certificate,
        privateKey: privateKey,
        requests: requests,
        log: _log,
      );
    } on SocketException catch (error) {
      throw CompanionBindException('$error');
    }
  }
}
