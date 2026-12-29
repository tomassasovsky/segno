import 'dart:isolate';
import 'dart:typed_data';

import 'package:readout_repository/readout_repository.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:test/test.dart';

/// A port directory of its own, so a test plays the main screen's end.
class _Directory implements PortDirectory {
  final ports = <String, SendPort>{};

  @override
  SendPort? lookup(String name) => ports[name];

  @override
  void publish(String name, SendPort port) => ports[name] = port;
}

void main() {
  late _Directory directory;
  late ReceivePort main;
  late List<Map<Object?, Object?>> fromReadout;
  late ReadoutScreenRepository repository;

  setUp(() {
    directory = _Directory();
    main = ReceivePort();
    fromReadout = [];
    main.listen((message) => fromReadout.add(message as Map<Object?, Object?>));
    directory.publish(screenLinkMainPort, main.sendPort);
    repository = ReadoutScreenRepository(
      link: ReadoutScreenLink(directory: directory),
    )..start();
  });

  tearDown(() async {
    await repository.dispose();
    main.close();
  });

  /// Sends [message] from the main screen and waits for it to land.
  Future<void> send(Map<String, Object?> message) async {
    directory.lookup(screenLinkReadoutPort)!.send(message);
    await pumpEventQueue();
  }

  test('announces itself to the main screen when it starts', () async {
    await pumpEventQueue();
    expect(fromReadout.single['op'], ScreenLinkOp.ready);
  });

  test('frames merge onto the one before, and land before the ack', () async {
    final frames = <WaveformFrame>[];
    repository.frames.listen(frames.add);
    await send({
      'op': ScreenLinkOp.waveform,
      'seq': 1,
      'progress': 0.25,
      'selectedTrack': 'Drums',
      'samples': packSamples(Float32List.fromList([0.5, 1])),
    });
    await send({
      'op': ScreenLinkOp.waveform,
      'seq': 2,
      'progress': 0.5,
      'selectedTrack': 'Drums',
    });
    expect(frames, hasLength(2));
    expect(frames.last.samples, [0.5, 1]);
    expect(frames.last.progress, 0.5);
    expect(
      fromReadout
          .where((m) => m['op'] == ScreenLinkOp.ack)
          .map((m) => m['seq']),
      [1, 2],
    );
  });

  test('readouts decode, and a hide drops the frame and the readout', () async {
    final visible = <bool>[];
    final frames = <WaveformFrame>[];
    final readouts = <PerformanceReadout>[];
    repository.visibility.listen(visible.add);
    repository.frames.listen(frames.add);
    repository.readouts.listen(readouts.add);
    await send({'op': ScreenLinkOp.show});
    await send({
      'op': ScreenLinkOp.readout,
      'seq': 1,
      'readout': const PerformanceReadout(tsNum: 7).toMap(),
    });
    await send({'op': ScreenLinkOp.hide});
    expect(visible, [true, false]);
    expect(readouts, [
      const PerformanceReadout(tsNum: 7),
      const PerformanceReadout(),
    ]);
    expect(frames.single.samples, isEmpty);
  });

  test('High contrast arrives while nothing is drawn, and a hide '
      'leaves it on', () async {
    final heard = <bool>[];
    repository.highContrasts.listen(heard.add);
    expect(repository.highContrast, isFalse);
    await send({'op': ScreenLinkOp.highContrast, 'on': true});
    await send({'op': ScreenLinkOp.hide});
    expect(repository.highContrast, isTrue);
    await send({'op': ScreenLinkOp.highContrast, 'on': false});
    expect(repository.highContrast, isFalse);
    expect(heard, [true, false]);
  });

  test('a calibration step shows, and a garbled one ends it', () async {
    final steps = <ReadoutCalibration?>[];
    repository.calibrations.listen(steps.add);
    await send({
      'op': ScreenLinkOp.calibrate,
      'target': [0.25, 0.5],
      'label': '2 of 5',
    });
    await send({'op': ScreenLinkOp.calibrate, 'target': 'middle'});
    expect(steps, [(target: (x: 0.25, y: 0.5), label: '2 of 5'), null]);
  });

  test('the visible area and a target replace each other', () async {
    await send({
      'op': ScreenLinkOp.calibrationArea,
      'area': [1, 2, 3, 4],
    });
    expect(repository.calibrationArea, (left: 1, top: 2, right: 3, bottom: 4));
    await send({
      'op': ScreenLinkOp.calibrate,
      'target': [0.25, 0.5],
      'label': '1 of 5',
    });
    expect(repository.calibrationArea, isNull);
    expect(repository.calibration, isNotNull);
    await send({
      'op': ScreenLinkOp.calibrationArea,
      'area': [0, 0, 0, 0],
    });
    expect(repository.calibration, isNull);
    await send({'op': ScreenLinkOp.calibrate, 'target': null});
    expect(repository.calibrationArea, isNull);
  });

  test('calibrationAreas says when the step shows, moves and ends', () async {
    final areas = <ReadoutVisibleArea?>[];
    repository.calibrationAreas.listen(areas.add);
    await send({
      'op': ScreenLinkOp.calibrationArea,
      'area': [1, 2, 3, 4],
    });
    await send({
      'op': ScreenLinkOp.calibrationArea,
      'area': [1, 2, 3, 5],
    });
    await send({
      'op': ScreenLinkOp.calibrate,
      'target': [0.25, 0.5],
      'label': '1 of 5',
    });
    expect(areas, [
      (left: 1, top: 2, right: 3, bottom: 4),
      (left: 1, top: 2, right: 3, bottom: 5),
      null,
    ]);
  });

  test('a moved side and the answers go back to the main screen', () async {
    await pumpEventQueue();
    fromReadout.clear();
    repository
      ..sendCalibrationArea((left: 1, top: 2, right: 3, bottom: 4))
      ..sendCalibrationAnswer(next: true)
      ..sendCalibrationAnswer(next: false);
    await pumpEventQueue();
    expect(fromReadout, [
      {
        'op': ScreenLinkOp.calibrationArea,
        'area': [1, 2, 3, 4],
      },
      {'op': ScreenLinkOp.calibrationAnswer, 'next': true},
      {'op': ScreenLinkOp.calibrationAnswer, 'next': false},
    ]);
  });

  test('keeps the last show, readout, frame and calibration for a listener '
      'that comes later', () async {
    expect(repository.visible, isFalse);
    expect(repository.calibration, isNull);
    await send({'op': ScreenLinkOp.show});
    await send({
      'op': ScreenLinkOp.readout,
      'seq': 1,
      'readout': const PerformanceReadout(tsNum: 7).toMap(),
    });
    await send({
      'op': ScreenLinkOp.waveform,
      'seq': 2,
      'progress': 0.25,
      'selectedTrack': 'Drums',
      'samples': packSamples(Float32List.fromList([0.5, 1])),
    });
    await send({
      'op': ScreenLinkOp.calibrate,
      'target': [0.25, 0.5],
      'label': '2 of 5',
    });

    expect(repository.visible, isTrue);
    expect(repository.readout, const PerformanceReadout(tsNum: 7));
    expect(repository.frame.samples, [0.5, 1]);
    expect(repository.calibration, (
      target: (x: 0.25, y: 0.5),
      label: '2 of 5',
    ));

    await send({'op': ScreenLinkOp.calibrate, 'target': 'middle'});
    await send({'op': ScreenLinkOp.hide});
    expect(repository.visible, isFalse);
    expect(repository.calibration, isNull);
    expect(repository.readout, const PerformanceReadout());
    expect(repository.frame.samples, isEmpty);
  });

  test('touches and taps go back to the main screen', () async {
    await pumpEventQueue();
    fromReadout.clear();
    repository
      ..sendActivity()
      ..sendCalibrationTap((x: 0.5, y: 0.25));
    await pumpEventQueue();
    expect(fromReadout, [
      {'op': ScreenLinkOp.activity},
      {'op': ScreenLinkOp.calibrationTap, 'x': 0.5, 'y': 0.25},
    ]);
  });

  test('answers a ping only once it has drawn', () async {
    await send({'op': ScreenLinkOp.ping, 'seq': 1});
    repository.markRastered();
    await send({'op': ScreenLinkOp.ping, 'seq': 2});
    expect(
      fromReadout
          .where((m) => m['op'] == ScreenLinkOp.ack)
          .map((m) => m['seq']),
      [2],
    );
  });
}
