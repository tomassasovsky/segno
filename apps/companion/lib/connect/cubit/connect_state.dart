part of 'connect_cubit.dart';

/// The consoles to choose from, and how far the choice is.
class const ConnectState({
  final ConsoleState console = const ConsoleState(),

  /// The consoles that announce themselves on the network.
  final List<FoundConsole> found = const [],

  /// Whether one should have been found by now.
  final bool lookedLong = false,

  /// Whether the camera looks for the code of a console.
  final bool isScanning = false,

  /// Where the console is whose digits are asked for, or null.
  final ConsoleAddress? pairing,

  /// Whether a console is asked something now.
  final bool isBusy = false,
  final ConnectTrouble? trouble,

  /// How long a message to the console and back takes, or null while nobody
  /// knows.
  final LinkDelay? delay,

  /// Whether the console that the player chose is online.
  final bool isDone = false,
}) extends Equatable {
  /// The console that is chosen, or null.
  KnownConsole? get chosen => console.console;

  bool get isPretend => chosen?.address == ConsoleAddress.pretend;

  /// The consoles that announce themselves and are not in the list of those
  /// this device knows.
  List<FoundConsole> get strangers {
    final known = {for (final console in console.known) console.address};
    return [
      for (final console in found)
        if (!known.contains(ConsoleAddress(console.host, console.port)))
          console,
    ];
  }

  ConnectState _with({
    ConsoleState? console,
    List<FoundConsole>? found,
    bool? lookedLong,
    LinkDelay? Function()? delay,
    bool? isDone,
  }) => ConnectState(
    console: console ?? this.console,
    found: found ?? this.found,
    lookedLong: lookedLong ?? this.lookedLong,
    isScanning: isScanning,
    pairing: pairing,
    isBusy: isBusy,
    trouble: trouble,
    delay: delay == null ? this.delay : delay(),
    isDone: isDone ?? this.isDone,
  );

  /// The same consoles at another step. What is not given is over.
  ConnectState _at({
    bool isScanning = false,
    ConsoleAddress? pairing,
    bool isBusy = false,
    ConnectTrouble? trouble,
  }) => ConnectState(
    console: console,
    found: found,
    lookedLong: lookedLong,
    isScanning: isScanning,
    pairing: pairing,
    isBusy: isBusy,
    trouble: trouble,
    delay: delay,
  );

  @override
  List<Object?> get props => [
    console,
    found,
    lookedLong,
    isScanning,
    pairing,
    isBusy,
    trouble,
    delay,
    isDone,
  ];
}

/// Why a console could not be chosen.
enum ConnectTrouble {
  /// What was typed is no address.
  badAddress,

  /// Nothing answers there.
  noAnswer,

  /// A console announces itself there and lets no phone in.
  turnedOff,

  /// Something else than a console answers there.
  notSegno,
  consoleTooOld,
  appTooOld,
  wrongCode,

  /// What was scanned is over.
  oldCode,

  /// Another console answers at the addresses that were scanned.
  anotherConsole,

  /// The console shows no code now.
  noCodeShown,
  tooFast,

  /// This device cannot keep who it is.
  notKept,
}
