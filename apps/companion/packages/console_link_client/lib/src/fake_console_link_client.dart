import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/console_address.dart';
import 'package:console_link_client/src/console_link_client.dart';
import 'package:console_link_client/src/fake_console_link.dart';
import 'package:console_link_client/src/link_exception.dart';

/// A console called [name] that answers each call, or refuses it with
/// [refusal], and opens links that the test plays.
class FakeConsoleLinkClient implements ConsoleLinkClient {
  /// Creates a [FakeConsoleLinkClient].
  new({this.name = 'Segno', this.files = const []});

  /// Its id and its name.
  final String name;

  /// The files of every take.
  final List<TakeFileInfo> files;

  /// What every call fails with until it is null again.
  LinkException? refusal;

  /// The links it opened, in order.
  final List<FakeConsoleLink> links = [];

  Future<T> _answer<T>(T Function() answer) async => switch (refusal) {
    final refusal? => throw refusal,
    null => answer(),
  };

  @override
  Future<HelloReply> hello(ConsoleAddress address) => _answer(
    () => HelloReply(consoleId: name, consoleName: name, pairing: true),
  );

  @override
  Future<PairAccepted> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
    required String installId,
  }) => _answer(
    () => PairAccepted(
      consoleId: name,
      consoleName: name,
      deviceId: installId,
      token: 'token-$code',
    ),
  );

  @override
  Future<ConsoleLink> open(
    ConsoleAccess access, {
    required ClientHello hello,
  }) => _answer(() {
    final link = FakeConsoleLink()..send(hello);
    links.add(link);
    return link;
  });

  @override
  Future<TakeFilesReply> takeFiles(ConsoleAccess access, String takeId) =>
      _answer(() => TakeFilesReply(files: files, sampleRate: 48000));

  @override
  Future<Uint8List> takePeaks(ConsoleAccess access, String takeId) =>
      _answer(() => Uint8List(kPeakCount));

  /// Says that the whole file came, and writes nothing.
  @override
  Stream<int> download(
    ConsoleAccess access, {
    required String takeId,
    required TakeFileInfo file,
    required String to,
  }) => Stream.fromFuture(_answer(() => file.bytes));
}
