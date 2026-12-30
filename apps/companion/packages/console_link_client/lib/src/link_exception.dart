/// Why a console could not be asked something.
sealed class LinkException implements Exception {
  const new _(this._name);

  /// What a log says. No address, code or token.
  final String _name;

  @override
  String toString() => _name;
}

/// Nothing answers at that address, or not in time.
final class NoConsole extends LinkException {
  /// Creates a [NoConsole].
  const new() : super._('NoConsole');
}

/// The console does not know this device's token: pair again.
final class UnknownDevice extends LinkException {
  /// Creates an [UnknownDevice].
  const new() : super._('UnknownDevice');
}

/// The code is not the one on the console.
final class WrongCode extends LinkException {
  /// Creates a [WrongCode].
  const new() : super._('WrongCode');
}

/// The console does not show a code now.
final class PairingClosed extends LinkException {
  /// Creates a [PairingClosed].
  const new() : super._('PairingClosed');
}

/// The last code was less than a second ago.
final class SlowDown extends LinkException {
  /// Creates a [SlowDown].
  const new() : super._('SlowDown');
}

/// As many devices are connected as the console takes.
final class TooManyDevices extends LinkException {
  /// Creates a [TooManyDevices].
  const new() : super._('TooManyDevices');
}

/// The console does not have that take or file.
final class NotFound extends LinkException {
  /// Creates a [NotFound].
  const new() : super._('NotFound');
}

/// The file on the console is not the one it listed any more. List again.
final class FileChanged extends LinkException {
  /// Creates a [FileChanged].
  const new() : super._('FileChanged');
}

/// The console records a take. Try again later.
final class TakeRunning extends LinkException {
  /// Creates a [TakeRunning].
  const new() : super._('TakeRunning');
}

/// Music plays on the console. Try again later.
final class StillPlaying extends LinkException {
  /// Creates a [StillPlaying].
  const new() : super._('StillPlaying');
}

/// This device has no room for the file.
final class NoSpace extends LinkException {
  /// Creates a [NoSpace].
  const new() : super._('NoSpace');
}

/// The console answered something that is not the protocol.
final class BadReply extends LinkException {
  /// Creates a [BadReply].
  const new() : super._('BadReply');
}
