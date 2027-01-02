import 'dart:convert';
import 'dart:io';

import 'package:companion_server_client/companion_server_client.dart';
import 'package:pairing_crypto/pairing_crypto.dart';

/// The certificate of every server of these tests.
final ConsoleCertificate certificate = ConsoleCertificate.generate();

/// What a server needs to show [certificate].
final SecurityContext serverContext = SecurityContext()
  ..useCertificateChainBytes(utf8.encode(certificate.pem))
  ..usePrivateKeyBytes(utf8.encode(certificate.privateKeyPem));

/// Opens a server that answers [requests], on a free [port] of its own.
Future<CompanionServer> openServer(
  CompanionRequests requests, {
  int port = 0,
  void Function(String message)? log,
}) => HttpCompanionServerClient(log: log).bind(
  port: port,
  certificate: certificate.pem,
  privateKey: certificate.privateKeyPem,
  requests: requests,
);

/// A client that encrypts every connection, whatever its address says, and
/// takes any certificate: whose it is, the app checks.
HttpClient tlsClient() => HttpClient()
  ..connectionFactory = (uri, _, _) => SecureSocket.startConnect(
    uri.host,
    uri.port,
    onBadCertificate: (_) => true,
  );
