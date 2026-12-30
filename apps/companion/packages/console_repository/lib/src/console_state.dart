import 'package:console_link_client/console_link_client.dart';
import 'package:equatable/equatable.dart';

/// How the link to the console is, and which consoles this device knows.
class ConsoleState extends Equatable {
  /// Creates a [ConsoleState].
  const new({
    this.link = ConsoleLinkStatus.none,
    this.refusal,
    this.console,
    this.known = const [],
  });

  /// How the link is.
  final ConsoleLinkStatus link;

  /// Why the console does not take this device. Only with
  /// [ConsoleLinkStatus.refused].
  final ConsoleRefusal? refusal;

  /// The console that [link] is about, or null when none is chosen or it has
  /// not said yet who it is. The pretend one is at [ConsoleAddress.pretend].
  final KnownConsole? console;

  /// The consoles this device is paired with, the last one used first.
  final List<KnownConsole> known;

  @override
  List<Object?> get props => [link, refusal, console, known];
}

/// How the link to a console is.
enum ConsoleLinkStatus {
  /// No console is chosen.
  none,

  /// The console did not answer where it was. It is looked for.
  searching,

  /// The link opens, or opens again after it was lost a moment ago.
  connecting,

  /// The console answers, and its state is here.
  online,

  /// The link is open and the console has said nothing for 2.5 seconds. What it
  /// showed may be old, and no command is sent.
  quiet,

  /// The link is gone for 5 seconds. It is tried again.
  lost,

  /// The console does not take this device, for a [ConsoleRefusal]. Most need
  /// the player to do something before it is tried again.
  refused,
}

/// Why a console does not take this device.
enum ConsoleRefusal {
  /// It forgot this device: pair again.
  forgotten,

  /// It speaks an older version: update the console.
  consoleTooOld,

  /// It speaks a newer version: update this app.
  appTooOld,

  /// Another copy of this app has the link.
  replaced,

  /// As many devices are connected as it takes. This one is tried again.
  tooManyDevices,

  /// Its player turned phones and tablets off. It is tried again.
  turnedOff,

  /// It keeps saying what this app does not understand.
  misunderstood,

  /// This device cannot read its own pairing with it: pair again. It is tried
  /// again.
  unreadable,
}

/// A console this device is paired with.
class KnownConsole extends Equatable {
  /// Creates a [KnownConsole].
  const new({required this.id, required this.name, required this.address});

  /// Its id.
  final String id;

  /// The name its player gave it.
  final String name;

  /// Where it answered last.
  final ConsoleAddress address;

  @override
  List<Object?> get props => [id, name, address];
}
