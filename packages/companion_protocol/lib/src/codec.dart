import 'dart:convert';

import 'package:companion_protocol/src/message.dart';
import 'package:companion_protocol/src/protocol.dart';
import 'package:companion_protocol/src/wire.dart';

/// Writes and reads what goes over the link. Reading throws a
/// [CompanionFormatException] for all that is not the protocol, and nothing
/// else.
abstract final class CompanionCodec {
  /// Writes a message or the body of a route.
  static String encode(WireValue value) => jsonEncode(value.toJson());

  /// Reads a frame of the app.
  static ClientMessage decodeClient(String frame) =>
      ClientMessage.fromJson(_decode(frame, kMaxClientFrameBytes));

  /// Reads a frame of the console, or returns null for a type this side does
  /// not know.
  static ServerMessage? decodeServer(String frame) =>
      ServerMessage.fromJson(_decode(frame, kMaxServerFrameBytes));

  /// Reads the body of a route, for the `fromJson` of its type.
  static Map<String, Object?> decodeBody(String body) =>
      _decode(body, kMaxServerFrameBytes);

  // A text has at least as many bytes as characters, so this refuses no frame
  // that fits. The socket's own limit counts the bytes.
  static Map<String, Object?> _decode(String text, int limit) {
    if (text.length > limit) throw const CompanionFormatException('length');
    try {
      if (jsonDecode(text) case final Map<String, Object?> json) return json;
    } on FormatException {
      // Its message quotes the text, which can hold a token.
    }
    throw const CompanionFormatException('JSON');
  }
}
