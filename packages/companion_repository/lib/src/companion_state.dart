import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/src/companion_device_store.dart';
import 'package:equatable/equatable.dart';

/// Whether devices can reach the console.
enum CompanionStatus {
  /// The player turned it off.
  off,

  /// The server is starting.
  starting,

  /// The server answers.
  on,

  /// The server could not start.
  failed,
}

/// What the console's page about phones and tablets shows.
class CompanionState extends Equatable {
  /// Creates a [CompanionState].
  const new({
    this.status = CompanionStatus.off,
    this.addresses = const [],
    this.code,
    this.codeEndsAt,
    this.pairingLink,
    this.devices = const [],
    this.connected = const {},
  });

  /// Whether devices can reach the console.
  final CompanionStatus status;

  /// Where they reach it.
  final List<String> addresses;

  /// The code to pair with, while the page is open, else null.
  final String? code;

  /// When another code takes the place of [code], on the time of
  /// `Timeline.now` (µs), which no clock setting moves. Null without a code.
  final int? codeEndsAt;

  /// What a device scans to pair with [code]. Null without a code, and while
  /// the console is on no network.
  final PairingLink? pairingLink;

  /// The paired devices.
  final List<CompanionDevice> devices;

  /// The ids of the devices that are connected now.
  final Set<String> connected;

  @override
  List<Object?> get props => [
    status,
    addresses,
    code,
    codeEndsAt,
    pairingLink,
    devices,
    connected,
  ];

  // States are logged, and the code must not be.
  @override
  String toString() =>
      'CompanionState($status, devices: ${devices.length}, '
      'connected: ${connected.length})';
}
