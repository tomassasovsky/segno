import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/src/served_take.dart';

/// Who answers what devices ask the server. The server knows the protocol and
/// no rule: who may connect and what may be read is decided here.
///
/// The ids and the names come from the device: look them up, and never make a
/// path of one.
abstract interface class CompanionRequests {
  /// Says who the console is.
  HelloReply hello();

  /// Begins to pair the device at [address] on the network, or says why not.
  PairStartReply startPairing(PairStartAsk ask, {required String address});

  /// Pairs a device that shows that it has the code, or says why not.
  Future<PairFinishReply> finishPairing(PairFinishAsk ask);

  /// The id of the device that [token] belongs to, or null for none: the
  /// server answers `unknownDevice`.
  Future<String?> deviceOf(String token);

  /// Whether [deviceId] may open a link now. When not, the server answers
  /// `tooManyDevices`.
  bool mayConnect(String deviceId);

  /// A device opened a link.
  void connected(CompanionConnection connection);

  /// The files of a take, or null when there is no such take.
  Future<ServedTake?> files(String takeId);

  /// The picture of a take.
  Future<PeaksReply> peaks(String takeId);

  /// The pedals of a take with their texts in [language], or null when there is
  /// no such take.
  Future<TakePedalsReply?> takePedals(
    String takeId, {
    required String language,
  });

  /// The board of [track], a `BoardPlace.text`, with the pedals of [ask]. Null
  /// when there is no such take or track.
  ///
  /// Throws: a [CompanionFormatException] for an [ask] that makes no sense. The
  /// server answers `badMessage`.
  Future<TakeBoard?> setTakePedals(
    String takeId,
    String track,
    PedalsAsk ask, {
    required String language,
  });

  /// How far the remade sound [name] of [track] is, or null when there is no
  /// such take. It puts the sound in the queue, and is not asked while
  /// downloads wait.
  Future<RemadeReply?> remade(
    String takeId,
    String track,
    String name, {
    required String deviceId,
  });

  /// Where the frames of [piece] of a remade sound are, or null when it is not
  /// ready.
  Future<RemadePiece?> remadePiece(
    String takeId,
    String track,
    String name,
    int piece, {
    required String deviceId,
  });

  /// Whether downloads wait: true while the console records a take. It says
  /// how things are now to each new listener.
  Stream<bool> get downloadsPaused;
}

/// The link of one device.
abstract interface class CompanionConnection {
  /// The device.
  String get deviceId;

  /// What the device says, without the clock messages: the server has
  /// answered those. It ends with the link, and has no errors: a device that
  /// says something else hears `badMessage`, one that is silent for 6 s hears
  /// nothing, and both links end. While the listener pauses, the server does
  /// not read the socket.
  Stream<ClientMessage> get messages;

  /// Sends [messages], once for each link. The next message is asked for only
  /// when the socket takes it, and a socket that takes none for 6 s is cut. It
  /// is done, without an error, when they ended or the link did.
  Future<void> sendAll(Stream<ServerMessage> messages);

  /// Ends the link, after the stream of [sendAll] ended. A socket that takes
  /// more than 1 s for what is left is cut.
  Future<void> close();
}
