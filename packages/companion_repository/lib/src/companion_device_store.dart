import 'package:companion_protocol/companion_protocol.dart';
import 'package:equatable/equatable.dart';

/// Keeps what has to survive a restart. The app implements it over its
/// settings.
abstract interface class CompanionDeviceStore {
  /// Reads what was saved, or the defaults.
  Future<CompanionSettings> load();

  /// Saves [settings].
  Future<void> save(CompanionSettings settings);
}

/// What has to survive a restart.
class CompanionSettings extends Equatable {
  /// Creates a [CompanionSettings].
  const new({this.enabled = false, this.consoleId, this.devices = const []});

  /// Reads a [CompanionSettings], without the devices that cannot be read: one
  /// of them must not cost the player all the others.
  ///
  /// Throws: a [CompanionFormatException] when [json] is none.
  factory fromJson(Map<String, Object?> json) => switch (json) {
    {
      'enabled': final bool enabled,
      'consoleId': final String? consoleId,
      'devices': final List<Object?> devices,
    } =>
      CompanionSettings(
        enabled: enabled,
        consoleId: consoleId,
        devices: [
          for (final device in devices) ?CompanionDevice.tryFromJson(device),
        ],
      ),
    _ => throw const CompanionFormatException('settings'),
  };

  /// Whether the player turned the server on.
  final bool enabled;

  /// The console's id, or null before it made one.
  final String? consoleId;

  /// The paired devices.
  final List<CompanionDevice> devices;

  /// Its JSON.
  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'consoleId': consoleId,
    'devices': [for (final device in devices) device.toJson()],
  };

  @override
  List<Object?> get props => [enabled, consoleId, devices];
}

/// A paired phone or tablet.
class CompanionDevice extends Equatable {
  /// Creates a [CompanionDevice].
  const new({
    required this.id,
    required this.installId,
    required this.name,
    required this.pairedAt,
    required this.tokenHash,
  });

  /// Reads a [CompanionDevice], or null when [json] is none.
  static CompanionDevice? tryFromJson(Object? json) {
    if (json case {
      'id': final String id,
      'installId': final String installId,
      'name': final String name,
      'pairedAt': final String pairedAt,
      'tokenHash': final String tokenHash,
    }) {
      if (DateTime.tryParse(pairedAt) case final date?) {
        return CompanionDevice(
          id: id,
          installId: installId,
          name: name,
          pairedAt: date,
          tokenHash: tokenHash,
        );
      }
    }
    return null;
  }

  /// What the console knows it by.
  final String id;

  /// The app's own id on it. Pairing again with the same one replaces this.
  final String installId;

  /// Its name.
  final String name;

  /// When it was paired.
  final DateTime pairedAt;

  /// The SHA-256 of its token. The token itself is kept nowhere here.
  final String tokenHash;

  /// Its JSON.
  Map<String, Object?> toJson() => {
    'id': id,
    'installId': installId,
    'name': name,
    'pairedAt': pairedAt.toIso8601String(),
    'tokenHash': tokenHash,
  };

  @override
  List<Object?> get props => [id, installId, name, pairedAt, tokenHash];

  @override
  String toString() => 'CompanionDevice($name, $id)';
}
