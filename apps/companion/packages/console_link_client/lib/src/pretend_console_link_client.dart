import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/console_address.dart';
import 'package:console_link_client/src/console_link_client.dart';
import 'package:console_link_client/src/link_exception.dart';

/// A [ConsoleLinkClient] that plays a console on this device, to try the app
/// without one. It answers at [ConsoleAddress.pretend].
class PretendConsoleLinkClient implements ConsoleLinkClient {
  /// Creates a [PretendConsoleLinkClient].
  new();

  // The pretend console comes with a later part of SEG-295. Until then it does
  // not answer.
  @override
  Future<HelloReply> hello(ConsoleAddress address) =>
      Future.error(const NoConsole());

  @override
  Future<PairAccepted> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
    required String installId,
  }) => Future.error(const NoConsole());

  @override
  Future<ConsoleLink> open(
    ConsoleAccess access, {
    required ClientHello hello,
  }) => Future.error(const NoConsole());

  @override
  Future<TakeFilesReply> takeFiles(ConsoleAccess access, String takeId) =>
      Future.error(const NoConsole());

  @override
  Future<Uint8List> takePeaks(ConsoleAccess access, String takeId) =>
      Future.error(const NoConsole());

  @override
  Stream<int> download(
    ConsoleAccess access, {
    required String takeId,
    required TakeFileInfo file,
    required String to,
  }) => Stream.error(const NoConsole());
}
