import 'package:companion_server_client/src/companion_requests.dart';

/// Opens the server for phones and tablets.
abstract interface class CompanionServerClient {
  /// Starts to answer [requests] on [port] of every interface, encrypted with
  /// [certificate] and its [privateKey], both PEM.
  ///
  /// Throws: a [CompanionBindException] when the port cannot be opened.
  Future<CompanionServer> bind({
    required int port,
    required String certificate,
    required String privateKey,
    required CompanionRequests requests,
  });
}

/// The open server.
abstract interface class CompanionServer {
  /// The port it listens on.
  int get port;

  /// The addresses a device can reach it at, as they were some seconds ago at
  /// most: the console joins a network when it likes.
  List<String> get addresses;

  /// Cuts the download of [deviceId] and the piece of a remade sound that it
  /// gets, if it has one.
  void endDownload(String deviceId);

  /// Cuts every link and frees the port.
  Future<void> close();
}

/// The server could not open its port.
class CompanionBindException implements Exception {
  /// Creates a [CompanionBindException].
  const new(this.message);

  /// Why, for the log.
  final String message;

  @override
  String toString() => 'CompanionBindException: $message';
}
