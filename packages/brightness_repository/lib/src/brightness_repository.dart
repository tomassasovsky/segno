import 'package:brightness_client/brightness_client.dart';

/// Panel brightness over DDC/CI. Thin facade over [BrightnessClient].
///
/// Omitting the client is the desktop build: no panel takes hardware
/// brightness, and a set is ignored.
class BrightnessRepository {
  /// Creates a [BrightnessRepository] over [_client].
  const new({this._client});

  final BrightnessClient? _client;

  /// Whether the panel on [connector] takes brightness over DDC/CI.
  Future<bool> isSupported(String connector) {
    final client = _client;
    if (client == null) return Future<bool>.syncValue(false);
    return client.isSupported(connector);
  }

  /// Sets the panel on [connector] to [value] in `0..1`.
  Future<void> set(String connector, double value) {
    final client = _client;
    if (client == null) return Future<void>.value();
    return client.set(connector, value);
  }
}

/// Which connector each screen is drawn on, and whether a panel is plugged
/// into it. Thin facade over [DisplayOutputs].
///
/// Omitting the client is the desktop build: no connectors, and presence is
/// unknown.
class DisplayOutputsRepository {
  /// Creates a [DisplayOutputsRepository] over [_client].
  const new({this._client});

  final DisplayOutputs? _client;

  /// The connector each screen is drawn on (`main -> HDMI-A-1`).
  Future<Map<String, String>> screenConnectors() {
    final client = _client;
    if (client == null) return Future.syncValue(const {});
    return client.screenConnectors();
  }

  /// Whether a panel is attached to [connector]; `null` when that is not
  /// known.
  Future<bool?> isConnected(String connector) {
    final client = _client;
    if (client == null) return Future<bool?>.value();
    return client.isConnected(connector);
  }
}
