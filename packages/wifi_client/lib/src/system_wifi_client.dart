import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:wifi_client/src/fake_wifi_client.dart';
import 'package:wifi_client/src/run_helper.dart';
import 'package:wifi_client/src/unsupported_wifi_client.dart';
import 'package:wifi_client/src/wifi_client.dart';
import 'package:wifi_client/src/wifi_exception.dart';
import 'package:wifi_client/src/wifi_models.dart';

/// Production [WifiClient]: shells out to `/usr/bin/segno-wifi-ctl`.
class SystemWifiClient implements WifiClient {
  /// Creates a [SystemWifiClient].
  ///
  /// [run] starts a helper that runs to completion, and [start] starts the
  /// long-lived monitor. The composition root passes `runProcess` and a
  /// wrapper around `startProcess`.
  const new({
    required this.run,
    required this.start,
    this.helperPath = '/usr/bin/segno-wifi-ctl',
    this.holdPath = '/run/segno/wifi-hold',
  });

  /// Path to the WiFi helper.
  final String helperPath;

  /// The file `segno-wifi-retry` holds off on while it exists. It carries this
  /// process's PID, so a file left behind by a crashed app is ignored.
  final String holdPath;

  /// How a one-shot helper is started. The composition root passes
  /// `runProcess`.
  final RunHelper run;

  /// How the long-lived monitor is started. The composition root passes a
  /// wrapper around `startProcess`.
  final StartHelper start;

  /// How long [status] waits for the helper before it is stopped. A read
  /// takes well under a second; NetworkManager still starting can hold it.
  static const statusTimeout = Duration(seconds: 10);

  @override
  bool get isSupported => File(helperPath).existsSync();

  @override
  Future<WifiStatus> status() async {
    if (!isSupported) return WifiStatus.unsupported;
    final stdout = await _run(const ['status'], timeout: statusTimeout);
    final json = _object(stdout);
    if (json == null) {
      throw const WifiHelperException('segno-wifi-ctl: unreadable status');
    }
    return WifiStatus.fromJson(json);
  }

  @override
  Future<List<WifiNetwork>> scan() async {
    if (!isSupported) return const [];
    final json = await _runJson(['scan']);
    if (json is! List) return const [];
    return [
      for (final item in json)
        if (item is Map<String, dynamic>) WifiNetwork.fromJson(item),
    ];
  }

  /// `segno-wifi-ctl monitor`, started once with posix_spawn when the stream
  /// is listened to and killed, with its `nmcli monitor`, when it is
  /// cancelled. Each line it prints is one change.
  @override
  Stream<void> changes() {
    if (!isSupported) return const Stream.empty();
    RunningHelper? process;
    var cancelled = false;
    late final StreamController<void> controller;
    Future<void> run() async {
      try {
        final started = await start(helperPath, const ['monitor']);
        if (cancelled) {
          started.kill();
          return;
        }
        process = started;
        started.stderr.drain<void>().ignore();
        final lines = started.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter());
        await for (final line in lines) {
          if (line.trim().isNotEmpty) controller.add(null);
        }
      } on Object catch (error, stack) {
        if (!cancelled) controller.addError(error, stack);
      }
      if (!controller.isClosed) unawaited(controller.close());
    }

    controller = StreamController<void>(
      onListen: () => unawaited(run()),
      onCancel: () {
        cancelled = true;
        process?.kill();
      },
    );
    return controller.stream;
  }

  /// The key goes to the helper on stdin, like [changePassword]'s.
  @override
  Future<void> connect(String ssid, {String? psk}) async {
    final key = psk ?? '';
    await _run(
      ['connect', ssid],
      stdin: key.isEmpty ? null : '$key\n',
      secret: key,
    );
  }

  @override
  Future<void> disconnect() => _run(const ['disconnect']);

  @override
  Future<void> forget(String ssid) => _run(['forget', ssid]);

  @override
  Future<void> setEnabled({required bool enabled}) {
    return _run(['radio', if (enabled) 'on' else 'off']);
  }

  @override
  Future<void> setAutoConnect(String ssid, {required bool enabled}) =>
      _run(['autoconnect', ssid, if (enabled) 'on' else 'off']);

  /// The key goes to the helper on stdin: an argument would be readable by
  /// every process on the console through `/proc/<pid>/cmdline`.
  @override
  Future<void> changePassword(String ssid, String psk) =>
      _run(['set-password', ssid], stdin: '$psk\n', secret: psk);

  @override
  Future<bool> checkConnectivity() => _internet(const ['connectivity']);

  @override
  Future<bool> checkWiredConnectivity() =>
      _internet(const ['connectivity', 'wired']);

  Future<bool> _internet(List<String> args) async {
    final json = await _runJson(args);
    return json is Map<String, dynamic> && json['internet'] == true;
  }

  /// Written to a sibling and renamed into place, so the retry never reads a
  /// half-written PID. Best effort: a hold that cannot be written only means
  /// the console may reconnect mid-show, so it is not an error to report.
  @override
  Future<void> holdReconnects({required bool hold}) async {
    if (!isSupported) return;
    try {
      if (!hold) {
        await File(holdPath).delete();
        return;
      }
      final staged = File('$holdPath.$pid');
      await staged.writeAsString('$pid\n', flush: true);
      await staged.rename(holdPath);
    } on FileSystemException {
      // Already released, or no /run/segno to hold in.
    }
  }

  Future<Object?> _runJson(List<String> args) async {
    final stdout = await _run(args);
    final text = stdout.trim();
    if (text.isEmpty) return null;
    return jsonDecode(text);
  }

  /// Runs the helper with [args], writing [stdin] to it when given, and
  /// returns its stdout.
  ///
  /// A non-zero exit throws a [WifiHelperException] with the helper's stderr
  /// and, for a failed join, why it failed and the network it brought back.
  /// Never the
  /// arguments: [secret], when given, is scrubbed from the text as well, so no
  /// key can reach an error message or a log.
  Future<String> _run(
    List<String> args, {
    String? stdin,
    String secret = '',
    Duration? timeout,
  }) async {
    final result = await run(helperPath, args, stdin: stdin, timeout: timeout);
    final stdout = result.stdout as String;
    if (result.exitCode == 0) return stdout;
    var err = (result.stderr as String).trim();
    if (err.isEmpty) err = 'segno-wifi-ctl failed (${result.exitCode})';
    if (secret.isNotEmpty) err = err.replaceAll(secret, '***');
    final reply = _reply(stdout);
    throw WifiHelperException(
      err,
      restored: reply['restored'] as String?,
      join: args.first == 'connect'
          ? WifiJoinError.fromCode(reply['error'] as String?)
          : null,
    );
  }

  /// Every string field a failed call printed, one JSON object per line: a
  /// join's `{"error":<code>}` and `{"restored":<ssid>}`.
  static Map<String, Object?> _reply(String stdout) => {
    for (final line in const LineSplitter().convert(stdout))
      if (_object(line) case final json?)
        for (final MapEntry(:key, :value) in json.entries)
          if (value is String) key: value,
  };

  static Map<String, dynamic>? _object(String line) {
    try {
      final json = jsonDecode(line);
      return json is Map<String, dynamic> ? json : null;
    } on FormatException {
      return null;
    }
  }
}

/// Whether `--dart-define=SEGNO_FAKE_RADIOS=true` swapped the radios for
/// in-memory stacks.
///
/// Read here rather than at a call site so **every** entry point picks it up
/// with no app wiring change, and read *before* the platform test so the fake
/// is reachable on the desktop — which is the whole point, since both radios
/// are Linux-only appliance helpers and the domain with the richest
/// interaction is otherwise the one surface that cannot be exercised while
/// building it.
const kFakeRadios = bool.fromEnvironment('SEGNO_FAKE_RADIOS');

/// Factory: fake stack when [kFakeRadios], else the real helper on Linux when
/// present, else unsupported.
///
/// [run] and [start] are how the real helper is started. They are ignored
/// when this build uses the fake stack or has no helper.
WifiClient createWifiClient({
  required RunHelper run,
  required StartHelper start,
}) {
  if (kFakeRadios) return FakeWifiClient();
  if (!Platform.isLinux) return const UnsupportedWifiClient();
  final system = SystemWifiClient(run: run, start: start);
  if (!File(system.helperPath).existsSync()) {
    return const UnsupportedWifiClient();
  }
  return system;
}
