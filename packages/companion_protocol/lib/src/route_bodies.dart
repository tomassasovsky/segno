import 'dart:convert';
import 'dart:typed_data';

import 'package:companion_protocol/src/protocol.dart';
import 'package:companion_protocol/src/wire.dart';

/// Why a route refused, with the HTTP status it answers.
enum RouteReason {
  /// The console's pairing page is not open.
  pairingClosed(403),

  /// The code is not the one on the console.
  wrongCode(403),

  /// The last try was less than a second ago.
  slowDown(429),

  /// The body is not what the route takes.
  badMessage(400),

  /// The console does not know the token: pair again.
  unknownDevice(401),

  /// As many devices are connected as the console takes.
  tooManyDevices(429),

  /// There is no such take or file.
  notFound(404),

  /// The console records a take. Try again later.
  takeRunning(503),

  /// Music plays. Try again later.
  playing(503);

  new(this.status);

  /// The HTTP status.
  final int status;
}

/// The body of every route that refuses.
class RouteRefusal extends WireValue {
  /// Creates a [RouteRefusal].
  const new(this.reason);

  /// Reads a [RouteRefusal].
  factory fromJson(Map<String, Object?> json) =>
      RouteRefusal(json.readEnum('reason', RouteReason.values));

  /// Why.
  final RouteReason reason;

  @override
  Map<String, Object?> toJson() => {'reason': reason.name};

  @override
  List<Object?> get props => [reason];
}

/// What the console says to anyone who asks who it is. Its fields stay the
/// same in every version.
class HelloReply extends WireValue {
  /// Creates a [HelloReply].
  const new({
    required this.consoleName,
    required this.pairing,
    this.protocol = kCompanionProtocolVersion,
  });

  /// Reads a [HelloReply].
  factory fromJson(Map<String, Object?> json) => HelloReply(
    protocol: json.read('protocol'),
    consoleName: json.read('consoleName'),
    pairing: json.read('pairing'),
  );

  /// The version the console speaks.
  final int protocol;

  /// The console's name.
  final String consoleName;

  /// Whether the console shows a code now.
  final bool pairing;

  @override
  Map<String, Object?> toJson() => {
    'protocol': protocol,
    'consoleName': consoleName,
    'pairing': pairing,
  };

  @override
  List<Object?> get props => [protocol, consoleName, pairing];
}

/// A device that begins to pair. The code stays on it: both sides find out
/// whether they have the same one.
class PairStartAsk extends WireValue {
  /// Creates a [PairStartAsk].
  const new(this.message);

  /// Reads a [PairStartAsk].
  factory fromJson(Map<String, Object?> json) =>
      PairStartAsk(json.readBytes('message'));

  /// The app's message of the exchange. Anybody may see it.
  final Uint8List message;

  @override
  Map<String, Object?> toJson() => {'message': base64Encode(message)};

  @override
  List<Object?> get props => [message];
}

/// The console's answer to a [PairStartAsk].
sealed class PairStartReply extends WireValue {
  /// Creates a [PairStartReply].
  const new();
}

/// The exchange has begun. It says nothing about the code.
final class PairStarted extends PairStartReply {
  /// Creates a [PairStarted].
  const new({required this.exchangeId, required this.message});

  /// Reads a [PairStarted].
  factory fromJson(Map<String, Object?> json) => PairStarted(
    exchangeId: json.read('exchangeId'),
    message: json.readBytes('message'),
  );

  /// Which exchange the [PairFinishAsk] ends.
  final String exchangeId;

  /// The console's message of the exchange. Anybody may see it.
  final Uint8List message;

  @override
  Map<String, Object?> toJson() => {
    'exchangeId': exchangeId,
    'message': base64Encode(message),
  };

  @override
  List<Object?> get props => [exchangeId, message];
}

/// A device that shows that it has the code, and asks to be paired.
class PairFinishAsk extends WireValue {
  /// Creates a [PairFinishAsk].
  const new({
    required this.exchangeId,
    required this.proof,
    required this.deviceName,
    required this.installId,
  });

  /// Reads a [PairFinishAsk].
  factory fromJson(Map<String, Object?> json) {
    final deviceName = json.read<String>('deviceName');
    if (deviceName.length > kMaxDeviceNameLength) {
      throw const CompanionFormatException('deviceName');
    }
    return PairFinishAsk(
      exchangeId: json.read('exchangeId'),
      proof: json.readBytes('proof'),
      deviceName: deviceName,
      installId: json.read('installId'),
    );
  }

  /// The one of the [PairStarted].
  final String exchangeId;

  /// The app's proof that it has the code.
  final Uint8List proof;

  /// What the console calls the device, at most [kMaxDeviceNameLength]
  /// characters.
  final String deviceName;

  /// The app's own id on that device, made once.
  final String installId;

  @override
  Map<String, Object?> toJson() => {
    'exchangeId': exchangeId,
    'proof': base64Encode(proof),
    'deviceName': deviceName,
    'installId': installId,
  };

  @override
  List<Object?> get props => [exchangeId, proof, deviceName, installId];

  @override
  String toString() => 'PairFinishAsk($deviceName)';
}

/// The console's answer to a [PairFinishAsk].
sealed class PairFinishReply extends WireValue {
  /// Creates a [PairFinishReply].
  const new();
}

/// The device had the code.
final class PairFinished extends PairFinishReply {
  /// Creates a [PairFinished].
  const new({required this.proof, required this.accepted});

  /// Reads a [PairFinished].
  factory fromJson(Map<String, Object?> json) => PairFinished(
    proof: json.readBytes('proof'),
    accepted: json.readObject('accepted', PairAccepted.fromJson),
  );

  /// The console's proof that it has the code too. Without it the rest came
  /// from somebody else.
  final Uint8List proof;

  /// What the device gets.
  final PairAccepted accepted;

  @override
  Map<String, Object?> toJson() => {
    'proof': base64Encode(proof),
    'accepted': accepted.toJson(),
  };

  @override
  List<Object?> get props => [proof, accepted];

  @override
  String toString() => 'PairFinished($accepted)';
}

/// The device is paired.
class PairAccepted extends WireValue {
  /// Creates a [PairAccepted].
  const new({
    required this.consoleName,
    required this.deviceId,
    required this.token,
  });

  /// Reads a [PairAccepted].
  factory fromJson(Map<String, Object?> json) => PairAccepted(
    consoleName: json.read('consoleName'),
    deviceId: json.read('deviceId'),
    token: json.read('token'),
  );

  /// The console's name.
  final String consoleName;

  /// What the console knows the device by.
  final String deviceId;

  /// What every later request carries. It is sent this once.
  final String token;

  @override
  Map<String, Object?> toJson() => {
    'consoleName': consoleName,
    'deviceId': deviceId,
    'token': token,
  };

  @override
  List<Object?> get props => [consoleName, deviceId, token];

  @override
  String toString() => 'PairAccepted($consoleName, $deviceId)';
}

/// The device is not paired. Its body is a [RouteRefusal].
final class PairRefused extends WireValue
    implements PairStartReply, PairFinishReply {
  /// Creates a [PairRefused].
  const new(this.reason);

  /// Why.
  final RouteReason reason;

  @override
  Map<String, Object?> toJson() => RouteRefusal(reason).toJson();

  @override
  List<Object?> get props => [reason];
}

/// The files of a take.
class TakeFilesReply extends WireValue {
  /// Creates a [TakeFilesReply].
  const new({required this.files, required this.sampleRate});

  /// Reads a [TakeFilesReply].
  factory fromJson(Map<String, Object?> json) => TakeFilesReply(
    files: json.readObjects('files', TakeFileInfo.fromJson),
    sampleRate: json.read('sampleRate'),
  );

  /// The files.
  final List<TakeFileInfo> files;

  /// The sample rate of its audio, in Hz.
  final int sampleRate;

  @override
  Map<String, Object?> toJson() => {
    'files': [for (final file in files) file.toJson()],
    'sampleRate': sampleRate,
  };

  @override
  List<Object?> get props => [files, sampleRate];
}

/// One file of a take.
class TakeFileInfo extends WireValue {
  /// Creates a [TakeFileInfo].
  const new({
    required this.name,
    required this.bytes,
    required this.etag,
    this.frames,
  });

  /// Reads a [TakeFileInfo].
  factory fromJson(Map<String, Object?> json) => TakeFileInfo(
    name: json.read('name'),
    bytes: json.read('bytes'),
    etag: json.read('etag'),
    frames: json.readOrNull('frames'),
  );

  /// Its name in the take, with `/` between folders.
  final String name;

  /// Its size.
  final int bytes;

  /// Another one when the file changes.
  final String etag;

  /// The length of an audio file, in frames.
  final int? frames;

  @override
  Map<String, Object?> toJson() => {
    'name': name,
    'bytes': bytes,
    'etag': etag,
    'frames': ?frames,
  };

  @override
  List<Object?> get props => [name, bytes, etag, frames];
}
