import 'package:equatable/equatable.dart';
import 'package:meta/meta.dart';

/// Live WiFi association status from `segno-wifi-ctl status`.
@immutable
class WifiStatus extends Equatable {
  /// Creates a [WifiStatus].
  const new({
    required this.supported,
    required this.enabled,
    required this.connected,
    this.connecting = false,
    this.ssid = '',
    this.ip = '',
    this.signal = 0,
    this.autoConnect = const {},
    this.lastSsid = '',
    this.wired,
  });

  /// Parses the helper's JSON status object.
  factory fromJson(Map<String, dynamic> json) => WifiStatus(
    supported: json['supported'] == true,
    enabled: json['enabled'] == true,
    connected: json['connected'] == true,
    connecting: json['connecting'] == true,
    ssid: '${json['ssid'] ?? ''}',
    ip: '${json['ip'] ?? ''}',
    signal: _asInt(json['signal']),
    autoConnect: {
      if (json['saved'] case final List<dynamic> saved)
        for (final entry in saved)
          if (entry case {'ssid': final String ssid} when ssid.isNotEmpty)
            ssid: entry['autoconnect'] != false,
    },
    lastSsid: '${json['last'] ?? ''}',
    wired: switch (json['wired']) {
      final Map<String, dynamic> wired => WiredStatus.fromJson(wired),
      _ => null,
    },
  );

  /// Unsupported / unavailable placeholder.
  static const unsupported = WifiStatus(
    supported: false,
    enabled: false,
    connected: false,
  );

  /// Whether the appliance WiFi stack is present.
  final bool supported;

  /// Whether the radio/iface is administratively up (Control Center toggle).
  final bool enabled;

  /// Whether associated (wpa_state COMPLETED).
  final bool connected;

  /// Whether an activation is in flight on the Wi-Fi device, the app's own
  /// join or one NetworkManager started by itself; [ssid] then names the
  /// network it is joining.
  final bool connecting;

  /// The network the console is on, or while [connecting] the one it is
  /// joining; empty otherwise.
  final String ssid;

  /// IPv4 address when leased (may be empty briefly after connect).
  final String ip;

  /// RSSI / signal hint from wpa (more negative = weaker).
  final int signal;

  /// Every saved network by SSID, with whether NetworkManager joins it on its
  /// own (Connect automatically).
  final Map<String, bool> autoConnect;

  /// The saved network that was active most recently, or empty. While nothing
  /// is associated this is the network the console lost.
  final String lastSsid;

  /// The Ethernet port's connection, or null while no cable is in it.
  final WiredStatus? wired;

  @override
  List<Object?> get props => [
    supported,
    enabled,
    connected,
    connecting,
    ssid,
    ip,
    signal,
    autoConnect,
    lastSsid,
    wired,
  ];
}

/// The Ethernet port's connection while a cable is in it, from
/// `segno-wifi-ctl status`.
@immutable
class WiredStatus extends Equatable {
  /// Creates a [WiredStatus].
  const new({required this.connected, this.connecting = false, this.ip = ''});

  /// Parses the status object's `wired`.
  factory fromJson(Map<String, dynamic> json) => WiredStatus(
    connected: json['connected'] == true,
    connecting: json['connecting'] == true,
    ip: '${json['ip'] ?? ''}',
  );

  /// Whether the port is up with an address.
  final bool connected;

  /// Whether NetworkManager is bringing the port up.
  final bool connecting;

  /// The port's IPv4 address, or empty.
  final String ip;

  @override
  List<Object?> get props => [connected, connecting, ip];
}

/// One scanned network from `segno-wifi-ctl scan`.
@immutable
class WifiNetwork extends Equatable {
  /// Creates a [WifiNetwork].
  const new({
    required this.ssid,
    required this.signal,
    required this.secured,
    this.saved = false,
    this.inRange = true,
  });

  /// Parses one scan-result object.
  factory fromJson(Map<String, dynamic> json) => WifiNetwork(
    ssid: '${json['ssid'] ?? ''}',
    signal: _asInt(json['signal']),
    secured: json['secured'] == true,
    saved: json['saved'] == true,
    inRange: json['inRange'] != false,
  );

  /// Network name.
  final String ssid;

  /// Signal level from scan_results (dBm-ish).
  final int signal;

  /// Whether the network requires a password.
  final bool secured;

  /// Whether a profile for this network is already stored, so joining needs no
  /// password and forgetting is possible. A saved network can appear here while
  /// out of range — see [inRange].
  final bool saved;

  /// Whether the last scan actually saw this network.
  ///
  /// Saved networks are listed even when they are not in range, so a profile
  /// that refuses to connect can still be forgotten. Carried explicitly rather
  /// than inferred from [signal]: signal is reported in dBm in some paths and
  /// as a 0-100 quality in others, so no sentinel value is safe.
  final bool inRange;

  @override
  List<Object?> get props => [ssid, signal, secured, saved, inRange];
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse('$value') ?? 0;
}
