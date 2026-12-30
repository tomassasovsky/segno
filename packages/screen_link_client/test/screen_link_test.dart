import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:screen_link_client/screen_link_client.dart';
import 'package:test/test.dart';

/// An in-memory [PortDirectory]: both ends run in the test isolate, so the
/// link is exercised over real ports without the VM-wide registry.
class _Directory implements PortDirectory {
  final ports = <String, SendPort>{};

  @override
  SendPort? lookup(String name) => ports[name];

  @override
  void publish(String name, SendPort port) => ports[name] = port;
}

/// The readout's end, with what it last received held the way the readout
/// screen holds it: a frame without peaks keeps the peaks before it, and a
/// hide drops everything.
class _Readout {
  new(this.link) {
    link
      ..visibility.listen((shown) {
        visible = shown;
        if (shown) return;
        frame = (samples: Float32List(0), progress: 0, selectedTrack: '');
        readout = const {};
      })
      ..waveforms.listen((payload) {
        final samples = payload['samples'];
        frame = (
          samples: samples is Float32List ? samples : frame.samples,
          progress: (payload['progress']! as num).toDouble(),
          selectedTrack: payload['selectedTrack']! as String,
        );
      })
      ..readouts.listen((map) => readout = map)
      ..calibrations.listen((step) => calibration = step);
  }

  final ReadoutScreenLink link;
  bool visible = false;
  ({Float32List samples, double progress, String selectedTrack}) frame = (
    samples: Float32List(0),
    progress: 0,
    selectedTrack: '',
  );
  Map<Object?, Object?> readout = const {};
  ({({double x, double y}) target, String label})? calibration;

  void markRastered() => link.markRastered();
  void sendActivity() => link.sendActivity();
  void sendCalibrationTap(({double x, double y}) tap) =>
      link.sendCalibrationTap(tap);
}

/// Lets queued port messages (and their replies) be delivered.
Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late _Directory directory;
  late ScreenLinkMain service;

  _Readout startReadout() {
    final link = ReadoutScreenLink(directory: directory)..start();
    addTearDown(link.dispose);
    return _Readout(link);
  }

  setUp(() {
    directory = _Directory();
    service = ScreenLinkMain(
      directory: directory,
      readyTimeout: const Duration(milliseconds: 200),
      ackTimeout: const Duration(milliseconds: 200),
    );
  });

  group('open', () {
    test('waits for a readout that starts after the main screen', () async {
      final opening = service.open();
      await settle();
      final readout = startReadout();

      expect(await opening, isTrue);
      await settle();
      expect(service.isOpen, isTrue);
      expect(readout.visible, isTrue);
    });

    test('finds a readout that started first, through the greeting', () async {
      final readout = startReadout();
      await settle();

      expect(await service.open(), isTrue);
      await settle();
      expect(readout.visible, isTrue);
    });

    test('reports failure when no readout ever announces itself', () async {
      expect(await service.open(), isFalse);
      expect(service.isOpen, isFalse);
    });

    test('a readout stays blank until the main screen opens it', () async {
      final readout = startReadout();
      await settle();
      expect(readout.visible, isFalse);
    });
  });

  test('a close while open is waiting keeps the readout blank', () async {
    final opening = service.open();
    await settle();
    await service.close();
    final readout = startReadout();

    expect(await opening, isTrue, reason: 'the readout is reachable');
    await settle();
    expect(service.isOpen, isFalse);
    expect(readout.visible, isFalse);
  });

  test('a newer open survives an older one timing out', () async {
    final first = service.open();
    await service.close();
    // The second open starts halfway through the first one's wait.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final second = service.open();
    expect(await first, isFalse);

    final readout = startReadout();
    expect(await second, isTrue);
    await settle();
    expect(service.isOpen, isTrue);
    expect(readout.visible, isTrue);
  });

  test('a readout announcing to a closed link is told to stay blank', () async {
    // Left showing by an earlier main screen.
    final readout = startReadout()..visible = true;

    await service.close();
    await settle();

    expect(readout.visible, isFalse);
  });

  test('the re-seed pushed on the first announcement lands', () async {
    final peaks = Float32List.fromList([0.2, 0.4]);
    final seeded = Completer<void>();
    // What App does: re-seed the readout the moment it announces itself.
    final ready = service.windowReady.listen(
      (_) => seeded.complete(service.pushWaveform(peaks, 0.5, 'Seed')),
    );
    addTearDown(ready.cancel);
    final opening = service.open();
    await settle();
    final readout = startReadout();

    expect(await opening, isTrue);
    await seeded.future;
    expect(readout.frame.samples, peaks);
    expect(readout.frame.selectedTrack, 'Seed');
  });

  test('hiding drops what the readout held', () async {
    final readout = startReadout();
    await service.open();
    await service.pushWaveform(Float32List.fromList([1]), 0.5, 'T');

    await service.close();
    await settle();
    expect(readout.frame.samples, isEmpty);
    expect(readout.frame.selectedTrack, isEmpty);

    // Reopened, the next frame carries the peaks again.
    await service.open();
    await service.pushWaveform(Float32List.fromList([1]), 0.6, 'T');
    expect(readout.frame.samples, [1.0]);
  });

  test('close blanks the readout and stops pushes', () async {
    final readout = startReadout();
    await service.open();
    await settle();

    await service.close();
    await settle();
    expect(readout.visible, isFalse);
    expect(service.isOpen, isFalse);

    await service.pushWaveform(Float32List.fromList([1]), 0.5, 'T1');
    await settle();
    expect(readout.frame.samples, isEmpty);
  });

  group('pushWaveform', () {
    test('delivers peaks once and holds them under later frames', () async {
      final readout = startReadout();
      await service.open();
      final peaks = Float32List.fromList([0.1, 0.5, 0.9]);

      await service.pushWaveform(peaks, 0.25, 'Track 1');
      expect(readout.frame.samples, peaks);
      expect(readout.frame.progress, 0.25);
      expect(readout.frame.selectedTrack, 'Track 1');

      // Same peaks: a progress-only frame, which must not blank the waveform.
      await service.pushWaveform(peaks, 0.75, 'Track 1');
      expect(readout.frame.samples, peaks);
      expect(readout.frame.progress, 0.75);
    });

    test('fails when the readout never acknowledges', () async {
      // A readout that announces itself and then ignores everything.
      final mute = ReceivePort();
      addTearDown(mute.close);
      directory.publish(screenLinkReadoutPort, mute.sendPort);
      final opening = service.open();
      await settle();
      directory.ports[screenLinkMainPort]!.send({
        'op': ScreenLinkOp.ready,
        'port': mute.sendPort,
      });
      expect(await opening, isTrue);

      await expectLater(
        service.pushWaveform(Float32List(1), 0, ''),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('a readout that re-announces itself is re-seeded', () async {
      final readout = startReadout();
      var announcements = 0;
      final ready = service.windowReady.listen((_) => announcements++);
      addTearDown(ready.cancel);
      await service.open();
      await settle();
      final peaks = Float32List.fromList([0.3, 0.6]);
      await service.pushWaveform(peaks, 0.1, 'T');

      // The readout restarts: a fresh link, holding nothing, publishes over the
      // old one and announces itself again.
      expect(readout.frame.samples, peaks);
      final restarted = startReadout();
      await settle();
      expect(announcements, 2);
      expect(restarted.visible, isTrue);

      // The same peaks are sent again, because the new readout has none.
      await service.pushWaveform(peaks, 0.2, 'T');
      expect(restarted.frame.samples, peaks);
    });
  });

  group('pushReadout', () {
    Map<String, Object?> readout() => {
      'selected': {'channel': 1, 'name': 'Loop', 'state': 'playing'},
      'tempoBpm': 96.0,
      'tracks': [1, 2],
    };

    test('delivers a readout and skips an equal one', () async {
      final link = startReadout();
      await service.open();

      await service.pushReadout(readout());
      expect(link.readout, readout());

      // An equal map, built anew, is the same readout.
      link.readout = const {};
      await service.pushReadout(readout());
      await settle();
      expect(link.readout, isEmpty);

      // One that differs anywhere, however deep, is sent.
      await service.pushReadout({
        ...readout(),
        'tracks': [1, 3],
      });
      expect(link.readout['tracks'], [1, 3]);
      await service.pushReadout({
        ...readout(),
        'selected': {'channel': 2, 'name': 'Loop', 'state': 'playing'},
      });
      expect((link.readout['selected']! as Map)['channel'], 2);
      await service.pushReadout({...readout(), 'extra': true});
      expect(link.readout['extra'], isTrue);
    });
  });

  test('a touch on the readout reaches the main screen', () async {
    final link = startReadout();
    var touches = 0;
    final activity = service.windowActivity.listen((_) => touches++);
    addTearDown(activity.cancel);
    await service.open();
    await settle();

    link.sendActivity();
    await settle();

    expect(touches, 1);
  });

  test('High contrast reaches a readout that is off, and one that comes up '
      'after it was set', () async {
    final first = <bool>[];
    startReadout().link.highContrasts.listen(first.add);
    await service.close();
    await settle();
    service.setHighContrast(on: true);
    await settle();
    expect(first.last, isTrue);

    final second = <bool>[];
    startReadout().link.highContrasts.listen(second.add);
    await settle();
    expect(second, [true]);
  });

  group('touch calibration', () {
    test('draws a target on the readout and brings its taps back', () async {
      final link = startReadout();
      final taps = <({double x, double y})>[];
      final heard = service.calibrationTaps.listen(taps.add);
      addTearDown(heard.cancel);
      await service.open();
      await settle();

      expect(
        await service.showCalibrationTarget((
          x: 0.12,
          y: 0.16,
        ), label: '1 of 5'),
        isTrue,
      );
      await settle();
      expect(link.calibration, (target: (x: 0.12, y: 0.16), label: '1 of 5'));

      link.sendCalibrationTap((x: 0.13, y: 0.15));
      await settle();
      expect(taps, [(x: 0.13, y: 0.15)]);

      expect(await service.showCalibrationTarget(null), isTrue);
      await settle();
      expect(link.calibration, isNull);
    });

    test('shows the visible area there and brings its answers back', () async {
      final link = startReadout();
      final shown = <PanelInsets>[];
      final moved = <PanelInsets>[];
      final answers = <bool>[];
      link.link.calibrationAreas.listen(shown.add);
      final heard = [
        service.calibrationAreas.listen(moved.add),
        service.calibrationAnswers.listen(answers.add),
      ];
      addTearDown(() => Future.wait(heard.map((h) => h.cancel())));
      await service.open();
      await settle();

      const area = (left: 1, top: 2, right: 3, bottom: 4);
      const wider = (left: 0, top: 2, right: 3, bottom: 4);
      expect(await service.showCalibrationArea(area), isTrue);
      link.link
        ..sendCalibrationArea(wider)
        ..sendCalibrationAnswer(next: true)
        ..sendCalibrationAnswer(next: false);
      await settle();
      expect(shown, [area]);
      expect(moved, [wider]);
      expect(answers, [true, false]);
    });

    test('a garbled area or answer is dropped, either way, and the link '
        'goes on', () async {
      final link = startReadout();
      final shown = <PanelInsets>[];
      final moved = <PanelInsets>[];
      final answers = <bool>[];
      link.link.calibrationAreas.listen(shown.add);
      final heard = [
        service.calibrationAreas.listen(moved.add),
        service.calibrationAnswers.listen(answers.add),
      ];
      addTearDown(() => Future.wait(heard.map((h) => h.cancel())));
      await service.open();
      await settle();

      directory.lookup(screenLinkReadoutPort)!.send({
        'op': ScreenLinkOp.calibrationArea,
        'area': [1, 2, 3],
      });
      directory.lookup(screenLinkMainPort)!
        ..send({'op': ScreenLinkOp.calibrationArea, 'area': 'wide'})
        ..send({'op': ScreenLinkOp.calibrationAnswer, 'next': 'yes'});
      await settle();
      expect(shown, isEmpty);
      expect(moved, isEmpty);
      expect(answers, isEmpty);

      const area = (left: 1, top: 2, right: 3, bottom: 4);
      await service.showCalibrationArea(area);
      link.link
        ..sendCalibrationArea(area)
        ..sendCalibrationAnswer(next: false);
      await settle();
      expect(shown, [area]);
      expect(moved, [area]);
      expect(answers, [false]);
    });

    test('reports an unreachable readout', () async {
      expect(await service.showCalibrationTarget((x: 0.5, y: 0.5)), isFalse);
      expect(
        await service.showCalibrationArea((
          left: 1,
          top: 2,
          right: 3,
          bottom: 4,
        )),
        isFalse,
      );
    });
  });

  group('overlapping pushes', () {
    late _ScriptedReadout readout;

    setUp(() async {
      readout = _ScriptedReadout(directory);
      addTearDown(readout.close);
      expect(await service.open(), isTrue);
      await settle();
    });

    for (final waveform in [true, false]) {
      group(waveform ? 'waveform samples' : 'readout', () {
        Future<void> push(int value) => waveform
            ? service.pushWaveform(
                Float32List.fromList([value.toDouble()]),
                0.5,
                'Track',
              )
            : service.pushReadout({'tsNum': value});

        bool carriesData(Map<Object?, Object?> delivery) => waveform
            ? delivery.containsKey('samples')
            : delivery.containsKey('readout');

        /// [value] is what the readout holds: pushing it again sends no data.
        Future<void> expectAcknowledged(int value) async {
          final count = readout.deliveries.length;
          final sent = push(value);
          await settle();
          if (waveform) {
            expect(readout.deliveries, hasLength(count + 1));
            expect(carriesData(readout.deliveries.last), isFalse);
            readout.ack(readout.deliveries.last);
          } else {
            expect(readout.deliveries, hasLength(count));
          }
          await sent;
        }

        test(
          'an equal follower carries data until delivery is acknowledged',
          () async {
            final first = push(1);
            final rejected = expectLater(first, throwsA(isA<Exception>()));
            await settle();
            final second = push(1);
            await settle();
            expect(readout.deliveries, hasLength(2));
            expect(readout.deliveries.every(carriesData), isTrue);

            readout.ack(readout.deliveries[1]);
            await second;
            await rejected;
            await expectAcknowledged(1);
          },
        );

        test(
          'a revert carries data and ignores an old acknowledgement',
          () async {
            final seed = push(1);
            await settle();
            readout.ack(readout.deliveries.single);
            await seed;

            final replacement = push(2);
            await settle();
            final revert = push(1);
            await settle();
            expect(readout.deliveries, hasLength(3));
            expect(carriesData(readout.deliveries.last), isTrue);
            readout.ack(readout.deliveries[2]);
            await revert;
            readout.ack(readout.deliveries[1]);
            await replacement;
            await expectAcknowledged(1);
          },
        );

        test('a failed latest send is retried with its payload', () async {
          await expectLater(push(1), throwsA(isA<Exception>()));
          final retry = push(1);
          await settle();
          expect(carriesData(readout.deliveries.last), isTrue);
          readout.ack(readout.deliveries.last);
          await retry;
        });

        for (final reopen in [false, true]) {
          test('a late reply cannot seed a '
              '${reopen ? 'reopened' : 'reannounced'} readout', () async {
            final old = push(1);
            final dropped = expectLater(old, throwsA(isA<StateError>()));
            await settle();
            final stale = readout.deliveries.single;
            if (reopen) {
              await service.close();
              expect(await service.open(), isTrue);
            } else {
              readout.announce();
            }
            await settle();
            readout.ack(stale);
            await dropped;
            final fresh = push(1);
            await settle();
            expect(readout.deliveries, hasLength(2));
            expect(carriesData(readout.deliveries.last), isTrue);
            readout.ack(readout.deliveries.last);
            await fresh;
          });
        }
      });
    }
  });

  group('ping', () {
    test('a readout that has drawn answers, once linked', () async {
      startReadout().markRastered();
      await settle();

      // The readout came up first and announced itself to nobody; this ping
      // greets it, and the next beat's ping finds it.
      expect(await service.ping(), isFalse);
      await settle();
      expect(await service.ping(), isTrue);
    });

    test('a readout that has not drawn yet does not answer', () async {
      startReadout();
      await settle();

      await service.ping();
      await settle();
      expect(await service.ping(), isFalse);
    });

    test('no readout: no answer', () async {
      expect(await service.ping(), isFalse);
    });

    test('a ping does not show a closed readout', () async {
      final readout = startReadout()..markRastered();
      await settle();

      await service.ping();
      await settle();
      expect(await service.ping(), isTrue);
      await settle();
      expect(readout.visible, isFalse);
      expect(service.isOpen, isFalse);
    });
  });
}

/// A readout whose acknowledgements the test sends, so pushes can overlap.
class _ScriptedReadout {
  new(this._directory) {
    _inbox.listen(_onMessage);
    _directory.publish(screenLinkReadoutPort, _inbox.sendPort);
  }

  final _Directory _directory;
  final _inbox = ReceivePort('scripted readout');

  /// Every waveform frame and readout received, unacknowledged until [ack].
  final deliveries = <Map<Object?, Object?>>[];

  void _onMessage(Object? message) {
    if (message is! Map<Object?, Object?>) return;
    switch (message['op']) {
      case ScreenLinkOp.hello:
        announce();
      case ScreenLinkOp.waveform || ScreenLinkOp.readout:
        deliveries.add(message);
    }
  }

  /// Says "I am up and hold nothing", as a restarted readout does.
  void announce() => _directory.lookup(screenLinkMainPort)?.send({
    'op': ScreenLinkOp.ready,
    'port': _inbox.sendPort,
  });

  /// Acknowledges [delivery].
  void ack(Map<Object?, Object?> delivery) => _directory
      .lookup(screenLinkMainPort)!
      .send({'op': ScreenLinkOp.ack, 'seq': delivery['seq']});

  void close() => _inbox.close();
}
