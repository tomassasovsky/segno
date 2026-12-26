import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:appliance_client/appliance_client.dart';
import 'package:appliance_client/src/appliance_env.dart';
import 'package:appliance_client/src/system_appliance_env.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:test/test.dart';

const _helper = '/usr/bin/segno-update-ctl-test';

/// What posix_spawn reports for a helper that is not installed.
const _notFound = ProcessException(_helper, [], 'No such file or directory', 2);

/// A helper the fake `start` handed out: its pipes, its exit and the
/// signals sent to it.
class _Helper {
  final stdout = StreamController<List<int>>();
  final stderr = StreamController<List<int>>();
  final exit = Completer<int>();
  final signals = <ProcessSignal>[];

  RunningUpdateHelper get running => (
    stdout: stdout.stream,
    stderr: stderr.stream,
    exitCode: exit.future,
    kill: ([signal = ProcessSignal.sigterm]) {
      signals.add(signal);
      return true;
    },
  );

  void say(String line) => stdout.add(utf8.encode('$line\n'));

  /// Closes the pipes, with [error] on stderr first, and exits with [code].
  /// A cancelled stage reads neither pipe, so their close is not awaited.
  Future<void> exitWith(int code, {String? error}) async {
    if (error != null) stderr.add(utf8.encode('$error\n'));
    unawaited(stdout.close());
    unawaited(stderr.close());
    exit.complete(code);
  }
}

void main() {
  /// The calls made through the fake runners, as `<executable> <args>`.
  late List<String> calls;

  setUp(() => calls = []);

  /// An env whose `run` answers every verb with [answer] and whose `start`
  /// returns [start]'s helper.
  SystemApplianceEnv env({
    FutureOr<ProcessResult> Function(List<String> args)? answer,
    Future<RunningUpdateHelper> Function()? start,
  }) => SystemApplianceEnv(
    helperPath: _helper,
    run: (executable, arguments) async {
      calls.add([executable, ...arguments].join(' '));
      return await (answer ?? (_) => ProcessResult(1, 0, '', ''))(arguments);
    },
    start: (executable, arguments) {
      calls.add([executable, ...arguments].join(' '));
      return start!();
    },
  );

  ProcessResult exited(int code, {String stdout = '', String stderr = ''}) =>
      ProcessResult(1, code, stdout, stderr);

  Never missing(List<String> args) => throw _notFound;

  group('reboot and powerOff', () {
    for (final (verb, reset) in [
      ('reboot', (SystemApplianceEnv env) => env.reboot()),
      ('poweroff', (SystemApplianceEnv env) => env.powerOff()),
    ]) {
      test('$verb runs the helper verb', () async {
        await reset(env());
        expect(calls, ['$_helper $verb']);
      });

      test('$verb: exit 5 throws UpdateInstallingException', () async {
        await expectLater(
          reset(env(answer: (_) => exited(5, stderr: 'RAUC is installing\n'))),
          throwsA(
            isA<UpdateInstallingException>().having(
              (e) => e.detail,
              'detail',
              'RAUC is installing',
            ),
          ),
        );
      });

      test('$verb: any other failure is a ProcessException', () async {
        await expectLater(
          reset(env(answer: (_) => exited(1, stderr: 'no systemd'))),
          throwsA(
            isA<ProcessException>()
                .having((e) => e.errorCode, 'errorCode', 1)
                .having((e) => e.arguments, 'arguments', [verb])
                .having((e) => e.message, 'message', 'no systemd'),
          ),
        );
      });
    }
  });

  group('raucInstalling', () {
    test('runs the install-state verb and reads its answer', () async {
      final installing = env(
        answer: (_) => exited(0, stdout: '{"installing":true}\n'),
      );
      expect(await installing.raucInstalling(), isTrue);
      expect(calls, ['$_helper install-state']);
    });

    test('is false when idle, on a failure or from an old helper', () async {
      for (final result in [
        exited(0, stdout: '{"installing":false}'),
        exited(1),
        exited(2, stdout: 'usage: segno-update-ctl'),
        exited(0, stdout: 'usage: segno-update-ctl'),
        exited(0, stdout: '[true]'),
      ]) {
        expect(
          await env(answer: (_) => result).raucInstalling(),
          isFalse,
          reason: '${result.stdout}',
        );
      }
      expect(await env(answer: missing).raucInstalling(), isFalse);
    });
  });

  group('stage', () {
    test('runs the helper install verb with the version', () async {
      final helper = _Helper();
      final done = env(start: () async => helper.running)
          .stage('0.7.0')
          .drain<void>();
      await helper.exitWith(0);
      await done;
      expect(calls, ['$_helper install 0.7.0']);
    });

    test('republishes PROGRESS lines as [0, 1], then 1 on success', () async {
      final helper = _Helper();
      final progress = env(start: () async => helper.running)
          .stage('0.7.0')
          .toList();
      await pumpEventQueue();
      helper
        ..say('PROGRESS 0')
        ..say('downloading')
        ..say('PROGRESS 50')
        ..say('PROGRESS 250');
      await helper.exitWith(0);
      expect(await progress, [0.0, 0.5, 1.0, 1.0]);
    });

    test('throws with the helper stderr on a non-zero exit', () async {
      final helper = _Helper();
      final progress = env(start: () async => helper.running)
          .stage('0.7.0')
          .toList();
      await pumpEventQueue();
      await helper.exitWith(1, error: 'boom');
      await expectLater(
        progress,
        throwsA(
          isA<ProcessException>()
              .having((e) => e.message, 'message', 'boom')
              .having((e) => e.errorCode, 'errorCode', 1)
              .having((e) => e.arguments, 'arguments', ['install', '0.7.0']),
        ),
      );
    });

    test('a failure with nothing on stderr says the helper failed', () async {
      final helper = _Helper();
      final progress = env(start: () async => helper.running)
          .stage('0.7.0')
          .toList();
      await pumpEventQueue();
      await helper.exitWith(1);
      await expectLater(
        progress,
        throwsA(
          isA<ProcessException>().having(
            (e) => e.message,
            'message',
            'update helper failed',
          ),
        ),
      );
    });

    test(
      'throws BootPartitionReadOnlyException on the read-only exit',
      () async {
        final helper = _Helper();
        final progress = env(start: () async => helper.running)
            .stage('0.7.0')
            .toList();
        await pumpEventQueue();
        await helper.exitWith(kBootReadOnlyExitCode, error: 'read-only');
        await expectLater(
          progress,
          throwsA(
            isA<BootPartitionReadOnlyException>().having(
              (e) => e.detail,
              'detail',
              'read-only',
            ),
          ),
        );
      },
    );

    test('surfaces a helper that could not be started', () async {
      await expectLater(
        env(start: () => Future.error(_notFound)).stage('0.7.0'),
        emitsError(isA<ProcessException>()),
      );
    });

    test(
      'cancelling sends the helper SIGTERM and waits for its exit',
      () async {
        final helper = _Helper();
        final progress = <double>[];
        final sub = env(start: () async => helper.running)
            .stage('0.7.0')
            .listen(progress.add);
        await pumpEventQueue();
        helper.say('PROGRESS 5');
        await pumpEventQueue();

        var cancelled = false;
        final cancel = sub.cancel().then((_) => cancelled = true);
        await pumpEventQueue();
        expect(helper.signals, [ProcessSignal.sigterm]);
        expect(cancelled, isFalse, reason: 'the helper has not exited yet');

        await helper.exitWith(143);
        await cancel;
        // Nothing after the cancel, and never the closing 1.0 of a success.
        expect(progress, [0.05]);
      },
    );

    test('a cancel while the helper is still starting stops it once it is '
        'started, and waits for its exit (#1696)', () async {
      final starting = Completer<RunningUpdateHelper>();
      final helper = _Helper();
      final progress = <double>[];
      final errors = <Object>[];
      final sub = env(start: () => starting.future)
          .stage('0.7.0')
          .listen(progress.add, onError: errors.add);
      await pumpEventQueue();

      var cancelled = false;
      final cancel = sub.cancel().then((_) => cancelled = true);
      await pumpEventQueue();
      expect(cancelled, isFalse, reason: 'the helper may already be running');

      starting.complete(helper.running);
      await pumpEventQueue();
      expect(helper.signals, [ProcessSignal.sigterm]);
      expect(cancelled, isFalse, reason: 'the helper has not exited yet');

      helper.say('PROGRESS 50');
      await helper.exitWith(143);
      await cancel;
      expect(progress, isEmpty);
      expect(errors, isEmpty);
    });

    test('a cancel while the helper fails to start ends quietly', () async {
      final starting = Completer<RunningUpdateHelper>();
      final errors = <Object>[];
      final sub = env(start: () => starting.future)
          .stage('0.7.0')
          .listen(null, onError: errors.add);
      await pumpEventQueue();

      final cancel = sub.cancel();
      starting.completeError(_notFound);
      await cancel;
      await pumpEventQueue();
      expect(errors, isEmpty);
    });

    test('a cancel does not fail when the exit status is lost', () async {
      final helper = _Helper();
      final sub = env(start: () async => helper.running)
          .stage('0.7.0')
          .listen(null);
      await pumpEventQueue();

      final cancel = sub.cancel();
      await pumpEventQueue();
      unawaited(helper.stdout.close());
      unawaited(helper.stderr.close());
      helper.exit.completeError(const ProcessException(_helper, [], 'ECHILD'));
      await cancel;
      expect(helper.signals, [ProcessSignal.sigterm]);
    });
  });

  group('stageFile', () {
    test('runs install-file on the path', () async {
      final helper = _Helper();
      final done = env(start: () async => helper.running)
          .stageFile('$kUpdateStagingDirectory/segno.raucb')
          .drain<void>();
      await helper.exitWith(0);
      await done;
      expect(calls, [
        '$_helper install-file $kUpdateStagingDirectory/segno.raucb',
      ]);
    });

    test("a refusal fails with the helper's reason", () async {
      final helper = _Helper();
      final progress = env(start: () async => helper.running)
          .stageFile('/p')
          .toList();
      await pumpEventQueue();
      helper.say('{"error":"not-newer","version":"0.9.0"}');
      await helper.exitWith(kInstallFileRefusedExitCode, error: 'not newer');
      await expectLater(
        progress,
        throwsA(
          isA<UpdatePackageRefused>()
              .having(
                (r) => r.refusal,
                'refusal',
                UpdatePackageRefusal.notNewer,
              )
              .having((r) => r.version, 'version', Version(0, 9, 0)),
        ),
      );
    });

    test('a refusal exit with no reason line is a ProcessException', () async {
      final helper = _Helper();
      final progress = env(start: () async => helper.running)
          .stageFile('/p')
          .toList();
      await pumpEventQueue();
      await helper.exitWith(kInstallFileRefusedExitCode, error: 'refused');
      await expectLater(progress, throwsA(isA<ProcessException>()));
    });
  });

  group('updateAttempt', () {
    test('reads the version the helper prints', () async {
      final attempt = env(
        answer: (_) => exited(0, stdout: '{"version":"1.1.0"}\n'),
      );
      expect(await attempt.updateAttempt(), '1.1.0');
      expect(calls, ['$_helper attempt']);
    });

    test(
      'is null for {}, an empty version, a failure or an old helper',
      () async {
        for (final answer in [
          (List<String> _) => exited(0, stdout: '{}'),
          (List<String> _) => exited(0, stdout: '{"version":""}'),
          (List<String> _) => exited(2, stderr: 'usage'),
          missing,
        ]) {
          expect(await env(answer: answer).updateAttempt(), isNull);
        }
      },
    );

    test('clearUpdateAttempt runs the clear-attempt verb', () async {
      await env().clearUpdateAttempt();
      expect(calls, ['$_helper clear-attempt']);
    });

    test('clearUpdateAttempt does nothing without a helper', () async {
      await expectLater(env(answer: missing).clearUpdateAttempt(), completes);
    });
  });

  group('reconcileStaged', () {
    test('returns the reason the helper cleared the marker for', () async {
      final reconcile = env(
        answer: (_) =>
            exited(0, stdout: '{"cleared":true,"reason":"tryboot-not-taken"}'),
      );
      expect(await reconcile.reconcileStaged(), 'tryboot-not-taken');
      expect(calls, ['$_helper reconcile-staged']);
    });

    test('is null when the marker was kept, the reason is not a string or '
        'the helper is missing', () async {
      for (final answer in [
        (List<String> _) => exited(0, stdout: '{"cleared":false}'),
        (List<String> _) => exited(0, stdout: '{"cleared":true,"reason":1}'),
        missing,
      ]) {
        expect(await env(answer: answer).reconcileStaged(), isNull);
      }
    });
  });

  group('files', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('segno-env-test'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('reads a file, and null for one that is not there', () {
      File('${dir.path}/build-version').writeAsStringSync('0.7.0\n');
      expect(env().readTextSync('${dir.path}/build-version'), '0.7.0\n');
      expect(env().readTextSync('${dir.path}/missing'), isNull);
      expect(env().existsSync('${dir.path}/build-version'), isTrue);
      expect(env().existsSync('${dir.path}/missing'), isFalse);
    });

    test('writes a file, creating its directories', () {
      final path = '${dir.path}/segno/update-channel';
      env().writeTextSync(path, 'experimental\n');
      expect(File(path).readAsStringSync(), 'experimental\n');
    });

    test('a write the drive refuses leaves the old file whole', () {
      final path = '${dir.path}/segno/update-channel';
      env().writeTextSync(path, 'experimental\n');
      Directory('$path.part').createSync();
      expect(
        () => env().writeTextSync(path, 'production\n'),
        throwsA(isA<FileSystemException>()),
      );
      expect(File(path).readAsStringSync(), 'experimental\n');
    });

    test('clears a directory and keeps it, and skips one not there', () {
      final staging = Directory('${dir.path}/staging')..createSync();
      File('${staging.path}/segno.raucb').writeAsStringSync('x');
      Directory('${staging.path}/part').createSync();
      env().clearDirectorySync(staging.path);
      expect(staging.existsSync(), isTrue);
      expect(staging.listSync(), isEmpty);
      env().clearDirectorySync('${dir.path}/missing');
    });

    test('a child it cannot delete is left for the next start', () {
      final staging = Directory('${dir.path}/staging')..createSync();
      final locked = Directory('${staging.path}/locked')..createSync();
      File('${locked.path}/part').writeAsStringSync('x');
      File('${staging.path}/segno.raucb').writeAsStringSync('x');
      Process.runSync('chmod', ['a-w', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['u+w', locked.path]));

      env().clearDirectorySync(staging.path);

      expect(File('${locked.path}/part').existsSync(), isTrue);
      expect(File('${staging.path}/segno.raucb').existsSync(), isFalse);
    });

    test('deletes a file, and does nothing for one already gone', () {
      final file = File('${dir.path}/segno.raucb')..writeAsStringSync('x');
      env().deleteFileSync(file.path);
      expect(file.existsSync(), isFalse);
      env().deleteFileSync(file.path);
    });
  });

  group('httpGetText', () {
    late HttpServer server;

    setUp(() async {
      server = (await HttpServer.bind(InternetAddress.loopbackIPv4, 0))
        ..listen((request) {
          final response = request.response
            ..statusCode = request.uri.path == '/manifest.json'
                ? HttpStatus.ok
                : HttpStatus.notFound
            ..write('{"version":"0.7.0"}');
          unawaited(response.close());
        });
    });
    tearDown(() => server.close(force: true));

    Uri at(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

    test('returns the body of a 200', () async {
      expect(
        await env().httpGetText(at('/manifest.json')),
        '{"version":"0.7.0"}',
      );
    });

    test('is null for any other status', () async {
      expect(await env().httpGetText(at('/missing')), isNull);
    });

    test('is null when the server cannot be reached', () async {
      final port = server.port;
      await server.close(force: true);
      expect(
        await env().httpGetText(Uri.parse('http://127.0.0.1:$port/')),
        isNull,
      );
    });
  });

  test("the helper's refusal lines read as their refusal", () {
    expect(
      packageRefusal('{"error":"not-newer","version":"0.9.0"}'),
      isA<UpdatePackageRefused>()
          .having((r) => r.refusal, 'refusal', UpdatePackageRefusal.notNewer)
          .having((r) => r.version, 'version', Version(0, 9, 0)),
    );
    expect(
      packageRefusal('{"error":"not-newer","version":"nonsense"}').version,
      isNull,
    );
    expect(
      packageRefusal('{"error":"unverified"}').refusal,
      UpdatePackageRefusal.unverified,
    );
    expect(
      packageRefusal('{"error":"outside-staging"}').refusal,
      UpdatePackageRefusal.outsideStaging,
    );
    // A line the helper would not vouch for is not a verified package.
    expect(packageRefusal('garbage').refusal, UpdatePackageRefusal.unverified);
    expect(packageRefusal('[1]').refusal, UpdatePackageRefusal.unverified);
  });
}
