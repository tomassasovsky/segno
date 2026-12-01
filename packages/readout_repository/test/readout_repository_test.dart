import 'dart:async';
import 'dart:typed_data';

import 'package:readout_repository/readout_repository.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:test/test.dart';

/// A Track display link that records every call made on it.
class _Link implements MainScreenLink {
  final calls = <String>[];

  @override
  Future<bool> ping() async {
    calls.add('ping');
    return true;
  }

  final ready = StreamController<void>.broadcast(sync: true);
  final activity = StreamController<void>.broadcast(sync: true);
  final taps = StreamController<({double x, double y})>.broadcast(sync: true);
  final commands = StreamController<Map<Object?, Object?>>.broadcast(
    sync: true,
  );

  @override
  Stream<void> get windowReady => ready.stream;

  @override
  Stream<void> get windowActivity => activity.stream;

  @override
  Stream<({double x, double y})> get calibrationTaps => taps.stream;

  @override
  Stream<Map<Object?, Object?>> get readoutCommands => commands.stream;

  @override
  Future<bool> open() async {
    calls.add('open');
    return true;
  }

  @override
  Future<void> close() async => calls.add('close');

  @override
  Future<void> pushWaveform(
    Float32List samples,
    double progress,
    String selectedTrack,
  ) async => calls.add('waveform ${samples.length} $progress $selectedTrack');

  @override
  Future<void> pushReadout(Map<String, Object?> readout) async =>
      calls.add('readout ${readout['tsNum']}');

  @override
  void showRefusal(String refusal) => calls.add(refusal);

  @override
  Future<bool> showCalibrationTarget(
    ({double x, double y})? target, {
    String label = '',
  }) async {
    calls.add('target $target $label');
    return target != null;
  }
}

void main() {
  late _Link link;
  late ReadoutRepository repository;

  setUp(() {
    link = _Link();
    repository = ReadoutRepository(link: link);
  });

  /// One stream of the repository, whether the link's stream behind it has a
  /// listener, and how the link sends on it.
  final streams =
      <
        ({
          String name,
          Stream<Object?> Function(ReadoutRepository) stream,
          bool Function(_Link) listened,
          void Function(_Link) fire,
        })
      >[
        (
          name: 'windowReady',
          stream: (r) => r.windowReady,
          listened: (l) => l.ready.hasListener,
          fire: (l) => l.ready.add(null),
        ),
        (
          name: 'activity',
          stream: (r) => r.activity,
          listened: (l) => l.activity.hasListener,
          fire: (l) => l.activity.add(null),
        ),
        (
          name: 'calibrationTaps',
          stream: (r) => r.calibrationTaps,
          listened: (l) => l.taps.hasListener,
          fire: (l) => l.taps.add((x: .25, y: .75)),
        ),
        (
          name: 'commands',
          stream: (r) => r.commands,
          listened: (l) => l.commands.hasListener,
          fire: (l) => l.commands.add(const LengthSet(8).toMap()),
        ),
      ];

  for (final s in streams) {
    group(s.name, () {
      test('listens to the link while it is listened to', () async {
        expect(s.listened(link), isFalse);
        final subscription = s.stream(repository).listen((_) {});
        expect(s.listened(link), isTrue);
        await subscription.cancel();
        expect(s.listened(link), isFalse);
      });

      test('delivers while the link is sending, before it returns', () {
        final heard = <Object?>[];
        final subscription = s.stream(repository).listen(heard.add);
        addTearDown(subscription.cancel);
        s.fire(link);
        expect(heard, hasLength(1));
      });

      test('a second listener hears the same event, and the link stays '
          'listened to until the last one cancels', () async {
        final first = <Object?>[];
        final second = <Object?>[];
        final a = s.stream(repository).listen(first.add);
        final b = s.stream(repository).listen(second.add);
        s.fire(link);
        expect(first, hasLength(1));
        expect(second, hasLength(1));
        await a.cancel();
        expect(s.listened(link), isTrue);
        await b.cancel();
        expect(s.listened(link), isFalse);
      });

      test('a listen after the last cancel hears the link again', () async {
        await s.stream(repository).listen((_) {}).cancel();
        expect(s.listened(link), isFalse);
        final heard = <Object?>[];
        final subscription = s.stream(repository).listen(heard.add);
        addTearDown(subscription.cancel);
        s.fire(link);
        expect(heard, hasLength(1));
      });
    });
  }

  test('carries the tap and the command the link reports', () async {
    final taps = <({double x, double y})>[];
    final commands = <ReadoutCommand>[];
    final tapSubscription = repository.calibrationTaps.listen(taps.add);
    final commandSubscription = repository.commands.listen(commands.add);
    link.taps.add((x: .25, y: .75));
    link.commands.add(const LengthSet(8).toMap());
    expect(taps, [(x: .25, y: .75)]);
    expect(commands, [const LengthSet(8)]);
    await tapSubscription.cancel();
    await commandSubscription.cancel();
  });

  test('drops a command map it cannot read', () async {
    final commands = <ReadoutCommand>[];
    final subscription = repository.commands.listen(commands.add);
    link.commands
      ..add({'kind': 'length.set', 'bars': 'eight'})
      ..add({'kind': 'nothing.we.know'});
    expect(commands, isEmpty);
    await subscription.cancel();
  });

  test('forwards every call to the link, with its answer', () async {
    expect(await repository.open(), isTrue);
    await repository.pushWaveform(Float32List(2), .5, 'Track 1');
    await repository.pushReadout(const PerformanceReadout(tsNum: 7));
    repository.showRefusal(ReadoutRefusal.tempoClearLocked);
    expect(
      await repository.showCalibrationTarget((x: .5, y: .5), label: '1 of 5'),
      isTrue,
    );
    expect(await repository.showCalibrationTarget(null), isFalse);
    expect(await repository.ping(), isTrue);
    await repository.close();
    expect(link.calls, [
      'open',
      'waveform 2 0.5 Track 1',
      'readout 7',
      'tempoClearLocked',
      'target (x: 0.5, y: 0.5) 1 of 5',
      'target null ',
      'ping',
      'close',
    ]);
  });
}
