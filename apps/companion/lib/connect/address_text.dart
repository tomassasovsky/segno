import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';

/// The address that [text] names, such as `segno.local`, `192.168.1.20` or
/// `192.168.1.20:7346`, or null when it is none.
ConsoleAddress? consoleAddressOf(String text) {
  final typed = text.trim();
  if (typed.isEmpty) return null;
  // An IPv6 address without brackets reads as a host with a port.
  final isIpv6 = !typed.startsWith('[') && ':'.allMatches(typed).length > 1;
  final uri = Uri.tryParse('segno://${isIpv6 ? '[$typed]' : typed}');
  if (uri == null || !_host.hasMatch(uri.host)) return null;
  if (uri.path.isNotEmpty || uri.hasQuery || uri.hasFragment) return null;
  final port = uri.hasPort ? uri.port : kCompanionPort;
  if (uri.userInfo.isNotEmpty || port < 1 || port > 65535) return null;
  return ConsoleAddress(uri.host, port);
}

final RegExp _host = RegExp(r'^[\w.:-]+$');
