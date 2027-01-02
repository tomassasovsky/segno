import 'package:equatable/equatable.dart';

/// What the QR code of a console holds: where it is, which one it is, and the
/// code to pair with it.
class PairingLink extends Equatable {
  /// Creates a [PairingLink].
  const new({
    required this.consoleId,
    required this.code,
    required this.addresses,
  });

  /// Reads a [text], or returns null when it is no such link.
  static PairingLink? tryParse(String text) {
    if (_valuesOf(text)
        case {
          'v': ['$_version'],
          'id': [final consoleId],
          'code': [final code],
          'at': [_, ...] && final at,
        }
        when _id.hasMatch(consoleId) && _code.hasMatch(code)) {
      final addresses = [for (final address in at) ?_addressOf(address)];
      if (addresses.length != at.length) return null;
      return PairingLink(
        consoleId: consoleId,
        code: code,
        addresses: addresses,
      );
    }
    return null;
  }

  /// Whether [text] is such a link of a newer console, which this version of
  /// the app cannot read.
  static bool isNewer(String text) => switch (_valuesOf(text)) {
    {'v': [final version]} => (int.tryParse(version) ?? 0) > _version,
    _ => false,
  };

  /// What [text] holds, or null when it is no link to pair with.
  static Map<String, List<String>>? _valuesOf(String text) {
    final uri = Uri.tryParse(text);
    if (uri == null || uri.scheme != 'segno' || uri.path != 'pair') return null;
    try {
      return uri.queryParametersAll;
    } on FormatException {
      // Its escapes are no text.
      return null;
    }
  }

  static ({String host, int port})? _addressOf(String text) {
    final match = _address.firstMatch(text);
    if (match == null) return null;
    final port = int.parse(match[2]!);
    return port < 1 || port > 65535 ? null : (host: match[1]!, port: port);
  }

  static const int _version = 1;
  static final RegExp _id = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _code = RegExp(r'^\d{6}$');
  static final RegExp _address = RegExp(r'^([\w.-]+):(\d{1,5})$');

  /// The id of the console, which its certificate proves.
  final String consoleId;

  /// The six digits it shows.
  final String code;

  /// Where it listens: each network it is on has its own.
  final List<({String host, int port})> addresses;

  /// What the QR code says.
  String get text => [
    'segno:pair?v=$_version',
    'id=$consoleId',
    'code=$code',
    for (final (:host, :port) in addresses) 'at=$host:$port',
  ].join('&');

  @override
  List<Object?> get props => [consoleId, code, addresses];

  // The code must not be in a log.
  @override
  String toString() => 'PairingLink(addresses: ${addresses.length})';
}
