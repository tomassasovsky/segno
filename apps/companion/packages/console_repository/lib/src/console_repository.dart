// The clients are what a later part of SEG-295 works with.
// ignore_for_file: avoid_unused_constructor_parameters

import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/src/console_clock.dart';
import 'package:console_repository/src/console_state.dart';
import 'package:console_repository/src/control_hold.dart';
import 'package:discovery_client/discovery_client.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:token_store_client/token_store_client.dart';

/// Finds the console, pairs with it, keeps the link and mirrors its state.
///
/// Its values are the console's own: a command changes nothing here, what the
/// console says after it does. Only a control under a finger has the finger's
/// value: [hold].
class ConsoleRepository {
  /// Creates a [ConsoleRepository]. It tells the console the [version] of this
  /// app, and at each new link the [language] of the texts it wants: `en` or
  /// `es`.
  new({
    required ConsoleLinkClient link,
    required DiscoveryClient discovery,
    required TokenStore tokens,
    required DocumentStore documents,
    required String version,
    required String Function() language,
  });

  // The link comes with a later part of SEG-295. Until then no console is
  // known, and none is found.

  /// How the link is now.
  ConsoleState get state => const ConsoleState();

  /// Each new [state].
  Stream<ConsoleState> get states => const Stream.empty();

  /// The consoles on the network, and again at each change. It looks only while
  /// somebody listens.
  Stream<List<FoundConsole>> get found => Stream.value(const []);

  /// What opens the paired console, for its files. Null when none is paired.
  ConsoleAccess? get access => null;

  /// The console's value for [key], one of [StateKeys]. Null when it has none,
  /// and before the first link. While the link is down it is the last one.
  T? value<T extends StateValue>(String key) => null;

  /// The value for [key] now, and again at each change.
  Stream<T?> watchValue<T extends StateValue>(String key) => Stream.value(null);

  /// How loud the tracks and the inputs are, while a page shows it.
  Stream<LiveLevels> get levels => const Stream.empty();

  /// Where the loops are, and their pictures.
  ConsoleClock get clock => const _StoppedClock();

  /// Asks the console to do [command]. It never fails: with no link, or a quiet
  /// one, the answer is at once that it was not done. Nothing is sent later.
  ///
  /// An answer with a key to take the change back makes it one step to [undo].
  Future<CommandAnswer> send(Command command) async =>
      const CommandAnswer.failed();

  /// Like [send], for a tap that changes a value: one step to [undo], for which
  /// [back] puts the old value back.
  Future<CommandAnswer> edit(Command command, {required Command back}) =>
      send(command);

  /// A finger touches a control: one step to [undo], for which [back] puts the
  /// old value back.
  ControlHold hold({required Command back}) => const _EndedHold();

  /// Why the console did not do what the player asked, once for each gesture,
  /// by whichever page: what one place in the app tells the player. It is
  /// [CommandReason.failed] too when nothing was sent, and [state] says that
  /// the link is why.
  ///
  /// Not in it are [CommandReason.replaced], and the answer to an [OpenSession]
  /// that it [CommandReason.wouldInterrupt]: that is a question to the player.
  Stream<CommandReason> get refusals => const Stream.empty();

  /// How many steps [undo] can take back now, and again at each change.
  Stream<int> get undoDepth => Stream.value(0);

  /// Takes the last change of this device back.
  Future<void> undo() async {}

  /// Tells the console what the player looks at: a [page], and the [board] of a
  /// track or an input with its pedals. It sends more of that.
  void show(CompanionPage page, {String? board}) {}

  /// Asks who is at [address], and whether it shows a code now. It changes
  /// nothing here. A console whose id is in [ConsoleState.known] needs no code.
  ///
  /// Throws: a [LinkException] when no console answers there.
  Future<HelloReply> hello(ConsoleAddress address) =>
      Future.error(const NoConsole());

  /// Links with the console at [address] and stays with it from now on. It
  /// never fails: [state] says how it goes, with [ConsoleRefusal.forgotten]
  /// when this device is not paired with it. [ConsoleAddress.pretend] needs no
  /// pairing.
  Future<void> connect(ConsoleAddress address) async {}

  /// Pairs with the console at [address], which shows [code], and links with
  /// it. The console lists this device as [deviceName], of which it takes
  /// [kMaxDeviceNameLength] characters.
  ///
  /// Throws: a [LinkException] when the console refuses or is not there.
  Future<void> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
  }) => Future.error(const NoConsole());

  /// Ends the pairing with [consoleId] on this device.
  Future<void> forget(String consoleId) async {}

  /// The app is on the screen again: the link and the clock may be old.
  Future<void> resumed() async {}

  /// Ends the link for good. The app never does. A test has to, or the link's
  /// timers are still there when it ends.
  Future<void> close() async {}
}

/// The clock of a console that is not there.
class _StoppedClock implements ConsoleClock {
  const new();

  @override
  int get now => 0;

  @override
  ({String boot, int revision})? get epoch => null;

  @override
  int? get roundTrip => null;

  @override
  LoopAnchor? get loop => null;

  @override
  LoopAnchor? track(int channel) => null;

  @override
  Uint8List? picture(int channel) => null;

  @override
  Stream<void> get changes => const Stream.empty();
}

/// A finger on a control of a console that is not there.
class _EndedHold implements ControlHold {
  const new();

  @override
  void turn(Command command) {}

  @override
  Future<CommandAnswer?> release() async => null;

  @override
  bool get ended => true;
}
