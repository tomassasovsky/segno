import 'package:equatable/equatable.dart';

/// Finds the consoles that announce themselves on the network.
abstract interface class DiscoveryClient {
  /// The consoles that are there, and again at each change. It looks only
  /// while somebody listens, because looking makes a phone ask for permission.
  ///
  /// A network that cannot be searched has no consoles.
  Stream<List<FoundConsole>> find();
}

/// A console that announces itself.
class FoundConsole extends Equatable {
  /// Creates a [FoundConsole].
  const new({required this.name, required this.host, required this.port});

  /// What it announces, such as `segno-2`. The player's own name for the
  /// console comes from the console.
  final String name;

  /// Its IP address of version 4, or else its name on the network, such as
  /// `segno.local`, or else another address.
  final String host;

  /// The port it listens on.
  final int port;

  @override
  List<Object?> get props => [name, host, port];
}
