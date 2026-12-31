import 'package:companion_protocol/companion_protocol.dart';
import 'package:equatable/equatable.dart';
import 'package:pairing_crypto/pairing_crypto.dart';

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
  const new({this.enabled = false, this.certificate, this.devices = const []});

  /// Reads a [CompanionSettings], without the devices that cannot be read: one
  /// of them must not cost the player all the others.
  ///
  /// Throws: a [CompanionFormatException] when [json] is none.
  factory fromJson(Map<String, Object?> json) => switch (json) {
    {
      'enabled': final bool enabled,
      'certificate': final Object? certificate,
      'devices': final List<Object?> devices,
    } =>
      CompanionSettings(
        enabled: enabled,
        certificate: _certificateOf(certificate),
        devices: [
          for (final device in devices) ?CompanionDevice.tryFromJson(device),
        ],
      ),
    _ => throw const CompanionFormatException('settings'),
  };

  static ConsoleCertificate? _certificateOf(Object? json) => switch (json) {
    null => null,
    {'pem': final String pem, 'privateKeyPem': final String privateKeyPem} =>
      ConsoleCertificate(pem: pem, privateKeyPem: privateKeyPem),
    _ => throw const CompanionFormatException('certificate'),
  };

  /// Whether the player turned the server on.
  final bool enabled;

  /// What the console shows to each device, or null before the server started
  /// for the first time. The devices know the console by it.
  final ConsoleCertificate? certificate;

  /// The paired devices.
  final List<CompanionDevice> devices;

  /// Its JSON.
  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'certificate': switch (certificate) {
      null => null,
      ConsoleCertificate(:final pem, :final privateKeyPem) => {
        'pem': pem,
        'privateKeyPem': privateKeyPem,
      },
    },
    'devices': [for (final device in devices) device.toJson()],
  };

  @override
  List<Object?> get props => [enabled, certificate, devices];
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
