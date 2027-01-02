import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/console_address.dart';
import 'package:console_link_client/src/link_exception.dart';
import 'package:equatable/equatable.dart';

/// What a console said, and the id of the console that said it. The id is of
/// the certificate it showed, so no other console can have it.
typedef FromConsole<T extends WireValue> = ({String consoleId, T reply});

/// Talks to a console. Every method throws a [LinkException], and no other
/// one. The ones that take a [ConsoleAccess] throw a [NoConsole] when another
/// console is at its address.
abstract interface class ConsoleLinkClient {
  /// Asks who is at [address]. It needs no pairing.
  Future<FromConsole<HelloReply>> hello(ConsoleAddress address);

  /// Pairs this device with the [code] that the console shows.
  ///
  /// Throws: a [WrongCode], a [PairingClosed] or a [SlowDown] when the console
  /// refuses.
  Future<FromConsole<PairAccepted>> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
    required String installId,
  });

  /// Opens the link and says [hello] on it.
  ///
  /// Throws: an [UnknownDevice] when the console forgot this device, a
  /// [TooManyDevices] when it takes no more.
  Future<ConsoleLink> open(ConsoleAccess access, {required ClientHello hello});

  /// Lists the files of a take.
  Future<TakeFilesReply> takeFiles(ConsoleAccess access, String takeId);

  /// The picture of a take: [kPeakCount] peaks, each 0 to 255.
  ///
  /// Throws: a [TakeRunning] or a [StillPlaying] while the console does not
  /// make one.
  Future<Uint8List> takePeaks(ConsoleAccess access, String takeId);

  /// Downloads [file] of a take to the path [to], and says how many bytes are
  /// there so far.
  ///
  /// It goes on from what an earlier call left of [file] beside [to]. The file
  /// is at [to] only when it is whole. To stop, cancel the subscription.
  ///
  /// Throws, in the stream: a [FileChanged] when the console has another
  /// version of it than [file], a [TakeRunning] while the console records, a
  /// [NoSpace] when this device is full.
  Stream<int> download(
    ConsoleAccess access, {
    required String takeId,
    required TakeFileInfo file,
    required String to,
  });

  /// The pedals of the tracks of a take, with their texts in [language].
  Future<TakePedalsReply> takePedals(
    ConsoleAccess access,
    String takeId, {
    required String language,
  });

  /// The board of [track], a `BoardPlace.text`, with the pedals of [ask]. The
  /// take stays as it is.
  ///
  /// Throws: a [NotFound] when there is no such take or track, a [BadReply]
  /// when [ask] makes no sense to the console.
  Future<TakeBoard> setTakePedals(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required PedalsAsk ask,
    required String language,
  });

  /// How far the remade sound [name] of [track] is. Asking puts it in the
  /// console's queue.
  ///
  /// Throws: a [TakeRunning] while the console records.
  Future<RemadeReply> remade(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
  });

  /// The bytes of [piece] of a remade sound, from 0: left and right as 32-bit
  /// floats, little-endian. To stop, cancel the subscription.
  ///
  /// The console sends this device one at a time: another one ends it.
  ///
  /// Throws, in the stream: a [NotFound] when it is not ready, a [TakeRunning]
  /// while the console records, a [NoConsole] when it is cut.
  Stream<List<int>> remadePiece(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
    required int piece,
  });
}

/// An open link.
abstract interface class ConsoleLink {
  /// What the console says, to one listener. Each message comes in the turn
  /// its frame did, so the time of a [ClockReply] is the time it is heard.
  Stream<ServerMessage> get messages;

  /// Says [message]. After the end it does nothing.
  void send(ClientMessage message);

  /// How the link ended, after the last of [messages]. It never fails.
  Future<LinkEnd> get done;

  /// Says goodbye and ends the link.
  Future<void> close();
}

/// How a link ended.
class LinkEnd extends Equatable {
  /// Creates a [LinkEnd].
  const new({this.reason, this.protocol});

  /// What the console said, [ByeReason.badMessage] when it said something that
  /// is not the protocol, [ByeReason.closing] when this side ended it, or null
  /// when it just stopped.
  final ByeReason? reason;

  /// The version the console speaks, with [ByeReason.wrongVersion].
  final int? protocol;

  @override
  List<Object?> get props => [reason, protocol];
}
