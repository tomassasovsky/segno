import 'package:equatable/equatable.dart';

/// Where a console listens.
class ConsoleAddress extends Equatable {
  /// Creates a [ConsoleAddress].
  const new(this.host, this.port);

  /// The console that this app plays itself, to try it without one.
  static const ConsoleAddress pretend = ConsoleAddress('pretend', 0);

  /// Its host name or IP address. An IPv6 address has no brackets.
  final String host;

  /// Its port.
  final int port;

  @override
  List<Object?> get props => [host, port];
}

/// What opens a paired console: its address, its id and this device's token.
class ConsoleAccess extends Equatable {
  /// Creates a [ConsoleAccess].
  const new({
    required this.address,
    required this.consoleId,
    required this.token,
  });

  /// Where it listens.
  final ConsoleAddress address;

  /// Its id. The token goes to no console that has another one.
  final String consoleId;

  /// The token it gave this device.
  final String token;

  @override
  List<Object?> get props => [address, consoleId, token];

  @override
  String toString() => 'ConsoleAccess($address)';
}
