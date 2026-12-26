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
    required this.consoleId,
    required this.consoleName,
    required this.pairing,
    this.protocol = kCompanionProtocolVersion,
  });

  /// Reads a [HelloReply].
  factory fromJson(Map<String, Object?> json) => HelloReply(
    protocol: json.read('protocol'),
    consoleId: json.read('consoleId'),
    consoleName: json.read('consoleName'),
    pairing: json.read('pairing'),
  );

  /// The version the console speaks.
  final int protocol;

  /// The console's id, which never changes.
  final String consoleId;

  /// The console's name.
  final String consoleName;

  /// Whether the console shows a code now.
  final bool pairing;

  @override
  Map<String, Object?> toJson() => {
    'protocol': protocol,
    'consoleId': consoleId,
    'consoleName': consoleName,
    'pairing': pairing,
  };

  @override
  List<Object?> get props => [protocol, consoleId, consoleName, pairing];
}

/// A device that asks to be paired.
class PairAsk extends WireValue {
  /// Creates a [PairAsk].
  const new({
    required this.code,
    required this.deviceName,
    required this.installId,
  });

  /// Reads a [PairAsk].
  factory fromJson(Map<String, Object?> json) {
    final deviceName = json.read<String>('deviceName');
    if (deviceName.length > kMaxDeviceNameLength) {
      throw const CompanionFormatException('deviceName');
    }
    return PairAsk(
      code: json.read('code'),
      deviceName: deviceName,
      installId: json.read('installId'),
    );
  }

  /// The code the player read on the console.
  final String code;

  /// What the console calls the device, at most [kMaxDeviceNameLength]
  /// characters.
  final String deviceName;

  /// The app's own id on that device, made once.
  final String installId;

  @override
  Map<String, Object?> toJson() => {
    'code': code,
    'deviceName': deviceName,
    'installId': installId,
  };

  @override
  List<Object?> get props => [code, deviceName, installId];

  @override
  String toString() => 'PairAsk($deviceName)';
}

/// The console's answer to a [PairAsk].
sealed class PairReply extends WireValue {
  /// Creates a [PairReply].
  const new();
}

/// The device is paired.
final class PairAccepted extends PairReply {
  /// Creates a [PairAccepted].
  const new({
    required this.consoleId,
    required this.consoleName,
    required this.deviceId,
    required this.token,
  });

  /// Reads a [PairAccepted].
  factory fromJson(Map<String, Object?> json) => PairAccepted(
    consoleId: json.read('consoleId'),
    consoleName: json.read('consoleName'),
    deviceId: json.read('deviceId'),
    token: json.read('token'),
  );

  /// The console's id.
  final String consoleId;

  /// The console's name.
  final String consoleName;

  /// What the console knows the device by.
  final String deviceId;

  /// What every later request carries. It is sent this once.
  final String token;

  @override
  Map<String, Object?> toJson() => {
    'consoleId': consoleId,
    'consoleName': consoleName,
    'deviceId': deviceId,
    'token': token,
  };

  @override
  List<Object?> get props => [consoleId, consoleName, deviceId, token];

  @override
  String toString() => 'PairAccepted($consoleName, $deviceId)';
}

/// The device is not paired. Its body is a [RouteRefusal].
final class PairRefused extends PairReply {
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
