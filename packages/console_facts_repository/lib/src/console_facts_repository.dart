import 'dart:async';

import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/src/console_facts_models.dart';

/// The console's own facts: disk use and identity.
///
/// The client reports what the box's files say. This repository is what the
/// app asks: a [StorageUsage] and a [ConsoleFacts].
class ConsoleFactsRepository {
  /// Creates a [ConsoleFactsRepository] over [_client]. [_log] takes a line
  /// for each change of the supply's voltage alarm.
  const new({required this._client, this._log});

  final ConsoleFactsClient _client;
  final void Function(String message)? _log;

  /// How long after a first dip [lowPower] may say the supply is too weak.
  ///
  /// The kernel's answer covers two seconds at a time, so one spike can read
  /// low for four, and a second more by when it is read. Six is the shortest
  /// time that one spike never reaches.
  static const lowPowerHold = Duration(seconds: 6);

  /// How long the voltage must stay normal before the supply counts as fine
  /// again. A weak supply dips with the load, so the alarm comes and goes;
  /// this keeps the message from doing the same.
  static const lowPowerSettle = Duration(seconds: 30);

  /// Whether this build can answer any of the below.
  bool get isSupported => _client.isSupported;

  /// What the disk holds, or [StorageUsage.unknown].
  Future<StorageUsage> storage() async {
    final reading = await _client.storage();
    if (!reading.known) return const StorageUsage.unknown();
    return StorageUsage(
      sessionBytes: reading.sessionBytes,
      captureBytes: reading.captureBytes,
      pluginBytes: reading.pluginBytes,
      systemBytes: reading.systemBytes,
      freeBytes: reading.freeBytes,
      pluginCount: reading.pluginCount,
    );
  }

  /// What this console is, or [ConsoleFacts.unknown].
  Future<ConsoleFacts> facts() async {
    final reading = await _client.facts();
    final flash = reading.lastFlashed;
    return ConsoleFacts(
      name: reading.name,
      serial: reading.serial,
      systemImage: reading.systemImage,
      panels: reading.panels,
      lastFlashed: flash == null
          ? null
          : ConsoleBoardFlash(
              firmware: flash.firmware,
              protocol: flash.protocol,
            ),
    );
  }

  /// How many devices an earlier build paired over Bluetooth.
  Future<int> retiredBluetoothPairings() => _client.retiredBluetoothPairings();

  /// Whether the power supply is too weak for the console, each time that
  /// changes.
  ///
  /// True once the voltage is low [lowPowerHold] or more after a first dip,
  /// whether it stayed low or dipped again; false once it has been normal for
  /// [lowPowerSettle]. Every change of the alarm itself is logged, the dips
  /// too short to count included.
  Stream<bool> lowPower() {
    late final StreamController<bool> controller;
    StreamSubscription<bool>? alarm;
    Timer? hold;
    Timer? settle;
    var low = false;
    var held = false;
    var weak = false;

    void check() {
      if (!low || !held || weak) return;
      controller.add(weak = true);
    }

    void onAlarm(bool now) {
      if (now == low) return;
      low = now;
      _log?.call('power: ${low ? 'under-voltage' : 'voltage normal'}');
      settle?.cancel();
      if (low) {
        hold ??= Timer(lowPowerHold, () {
          held = true;
          check();
        });
        check();
        return;
      }
      settle = Timer(lowPowerSettle, () {
        hold?.cancel();
        hold = null;
        held = false;
        if (weak) controller.add(weak = false);
      });
    }

    controller = StreamController<bool>(
      onListen: () => alarm = _client.undervoltage().listen(onAlarm),
      onCancel: () {
        hold?.cancel();
        settle?.cancel();
        return alarm?.cancel();
      },
    );
    return controller.stream;
  }
}
