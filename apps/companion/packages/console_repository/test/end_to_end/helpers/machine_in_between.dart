import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pairing_crypto/pairing_crypto.dart';

/// A machine on the network that the app reaches in place of the console. It
/// passes each connection on, and reads the ones of [_takes], counted from 1:
/// there it shows a certificate of its own.
class MachineInBetween {
  new _(this._entrance, this._consolePort, this._takes) {
    _entrance.listen(_join);
  }

  /// A machine before [consolePort].
  static Future<MachineInBetween> before(
    int consolePort, {
    required Set<int> takes,
  }) async => MachineInBetween._(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    consolePort,
    takes,
  );

  final ServerSocket _entrance;
  final int _consolePort;
  final Set<int> _takes;
  final SecurityContext _context = _newContext();
  final StringBuffer _read = StringBuffer();

  static SecurityContext _newContext() {
    final certificate = ConsoleCertificate.generate();
    return SecurityContext()
      ..useCertificateChainBytes(utf8.encode(certificate.pem))
      ..usePrivateKeyBytes(utf8.encode(certificate.privateKeyPem));
  }

  /// How many connections the app began.
  int connections = 0;

  /// Where the app reaches it.
  int get port => _entrance.port;

  /// What it could read, in both directions.
  String get read => '$_read';

  Future<void> _join(Socket app) async {
    connections++;
    final isRead = _takes.contains(connections);
    try {
      final console = await Socket.connect(_entrance.address, _consolePort);
      if (!isRead) return _pass(app, console);
      _pass(
        await SecureSocket.secureServer(app, _context),
        await SecureSocket.secure(console, onBadCertificate: (_) => true),
        onBytes: (bytes) =>
            _read.write(utf8.decode(bytes, allowMalformed: true)),
      );
    } on IOException {
      // The app wants no connection with it.
      app.destroy();
    }
  }

  static void _pass(
    Socket app,
    Socket console, {
    void Function(List<int> bytes)? onBytes,
  }) {
    for (final (from, to) in [(app, console), (console, app)]) {
      from
        ..done.ignore()
        ..listen(
          (bytes) {
            onBytes?.call(bytes);
            to.add(bytes);
          },
          onError: (_) => to.destroy(),
          onDone: () => to.close().ignore(),
        );
    }
  }

  Future<void> close() => _entrance.close();
}
