@Tags(['fuzz'])
library;

import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';

import '../helpers/companion_rig.dart';

/// A disk that fills up, and that takes a number once [ready].
class _Disk extends FakeKeyValueStore {
  bool full = false;
  Future<void> ready = Future.value();

  void _write() {
    if (full) throw StateError('no space');
  }

  @override
  Future<void> setString(String key, String value) async {
    _write();
    await super.setString(key, value);
  }

  @override
  Future<void> setInt(String key, int value) async {
    _write();
    await ready;
    await super.setInt(key, value);
  }
}

extension on CompanionRig {
  RoutingInfo get routing => shown(StateKeys.routing);

  List<int> playsOf(String source) => routing.plays[source]!;

  Future<CommandAnswer> route(String source, int output, {required bool on}) =>
      run(SetPlaysIn(source: source, output: output, on: on));
}

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

final Matcher _done = isA<CommandAnswer>()
    .having((answer) => answer.status, 'status', ResultStatus.ok)
    .having((answer) => answer.reason, 'reason', isNull);

void main() {
  group('the outputs, over the native engine', () {
    test('are named as the player named them, or by their jacks', () async {
      final rig = await CompanionRig.boot(outputs: 3);
      await rig.runtime.outputs.rename(0, 'Front');

      expect(rig.routing.outputs, const [
        OutputInfo(id: 0, name: 'Front', jacks: 'Outputs 1–2'),
        OutputInfo(id: 1, name: 'Output 3', jacks: 'Output 3'),
      ]);
    });

    test('are shown with everything that plays in them', () async {
      final rig = await CompanionRig.boot(inputs: 2, outputs: 4);

      expect(rig.routing.plays, {
        // An input is silent until it is turned on.
        'input:0': <int>[],
        'input:1': <int>[],
        for (var track = 0; track < 8; track++) 'track:$track': [0],
        'backing': <int>[],
        'click': <int>[],
      });
    });

    for (final source in ['track:1', 'backing', 'click', 'input:1']) {
      test('play $source until it is taken out, after a restart too', () async {
        final rig = await CompanionRig.boot(outputs: 4);

        expect(await rig.route(source, 1, on: true), _done);
        expect(rig.playsOf(source), contains(1));
        expect(await rig.route(source, 0, on: true), _done);
        expect(await rig.route(source, 0, on: false), _done);
        expect(rig.playsOf(source), [1]);
        expect(rig.notices, isEmpty);
        if (source == 'input:1') {
          // The Monitor page restores these.
          expect(await rig.settings.loadMonitorOutput(1), 12);
          expect(await rig.settings.loadMonitorInputMode(1), 'on');
          return;
        }
        await rig.close();

        final again = await CompanionRig.boot(
          store: rig.store,
          folder: rig.folder,
        );
        expect(again.playsOf(source), [1]);
      });

      test('give $source back what it had when it is undone', () async {
        final rig = await CompanionRig.boot(outputs: 4);
        final before = rig.playsOf(source);

        final answer = await rig.route(source, 1, on: true);
        expect(await rig.run(UndoEdit(answer.undo!)), _done);

        expect(rig.playsOf(source), before);
      });

      test('keep what somebody else did to $source since', () async {
        final rig = await CompanionRig.boot(outputs: 4);
        final answer = await rig.route(source, 1, on: true);
        await rig.route(source, 0, on: !rig.playsOf(source).contains(0));
        final now = rig.playsOf(source);

        expect(
          await rig.run(UndoEdit(answer.undo!)),
          _refused(CommandReason.notFound),
        );
        expect(rig.playsOf(source), now);
      });

      test('take two taps on $source at once', () async {
        final rig = await CompanionRig.boot(outputs: 6);
        await rig.route(source, 0, on: true);

        final answers = await Future.wait([
          rig.route(source, 1, on: true),
          rig.route(source, 2, on: true),
          rig.route(source, 0, on: false),
        ]);

        expect(answers, everyElement(_done));
        expect(rig.playsOf(source), [1, 2]);
      });
    }

    for (final source in ['track:0', 'backing', 'click', 'input:0']) {
      test('keep a change to $source that an undo waits behind', () async {
        final rig = await CompanionRig.boot(outputs: 6);
        final answer = await rig.route(source, 1, on: true);

        final (change, undo) = await (
          rig.route(source, 2, on: true),
          rig.run(UndoEdit(answer.undo!)),
        ).wait;

        expect(change, _done);
        expect(undo, _refused(CommandReason.notFound));
        expect(rig.playsOf(source), containsAll([1, 2]));
      });
    }

    test('wait for a controller that came while they had no turn', () async {
      final disk = _Disk();
      final rig = await CompanionRig.boot(store: disk, outputs: 4);
      final saved = Completer<void>();
      disk.ready = saved.future;
      final first = rig.route('click', 1, on: true);
      var answered = false;
      final second = rig.route('track:0', 1, on: true);
      unawaited(second.whenComplete(() => answered = true));
      await rig.until(() => rig.playsOf('click').isNotEmpty, what: 'the click');
      final work = Completer<void>();
      unawaited(rig.runtime.mix.runExclusive(() => work.future));

      saved.complete();
      expect(await first, _done);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(answered, isFalse);

      work.complete();
      expect(await second, _done);
      expect(rig.playsOf('track:0'), [0, 1]);
      expect(rig.notices, isEmpty);
    });

    test('take every tap made while a controller writes', () async {
      final rig = await CompanionRig.boot(outputs: 6);
      final work = Completer<void>();
      unawaited(rig.runtime.mix.runExclusive(() => work.future));

      final taps = [
        rig.route('track:0', 1, on: true),
        rig.route('track:0', 2, on: true),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      work.complete();

      expect(await Future.wait(taps), everyElement(_done));
      expect(rig.playsOf('track:0'), [0, 1, 2]);
    });

    test('refuse a tap once a session starts to load', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      final taps = [
        rig.route('input:0', 1, on: true),
        rig.route('track:1', 1, on: true),
      ];
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);
      rig.runtime.fxPersistence.reserveSessionLoad();

      expect(
        await Future.wait(taps),
        everyElement(_refused(CommandReason.sessionBusy)),
      );
      expect(rig.looper.monitorMode(0), MonitorMode.off);
      expect(rig.looper.monitorOutput(0), 3);
      expect(rig.playsOf('track:1'), [0]);
    });

    test('do nothing for what already plays there', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      expect(await rig.route('track:0', 0, on: true), const CommandAnswer.ok());
      expect(
        await rig.route('track:0', 1, on: false),
        const CommandAnswer.ok(),
      );
    });

    test('hear an input that was off in the chosen output alone', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      // Where it would play if it were on.
      expect(rig.looper.monitorOutput(0), 3);

      final answer = await rig.route('input:0', 1, on: true);

      expect(rig.input(0).heard, InputHeard.on);
      expect(rig.playsOf('input:0'), [1]);
      expect(await rig.run(UndoEdit(answer.undo!)), _done);
      expect(rig.input(0).heard, InputHeard.off);
      expect(rig.looper.monitorOutput(0), 3);
    });

    test('hear an input when it was heard before', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      rig.looper.setMonitorInputMode(input: 0, mode: MonitorMode.auto);

      await rig.route('input:0', 1, on: true);
      expect(rig.input(0).heard, InputHeard.auto);
      await rig.route('input:0', 0, on: false);
      await rig.route('input:0', 1, on: false);

      expect(rig.playsOf('input:0'), isEmpty);
      expect(rig.input(0).heard, InputHeard.auto);
    });

    for (final (before, since) in [
      (MonitorMode.off, MonitorMode.auto),
      (MonitorMode.on, MonitorMode.off),
    ]) {
      test('keep $since that somebody else set after $before', () async {
        final rig = await CompanionRig.boot(outputs: 4);
        rig.looper.setMonitorInputMode(input: 0, mode: before);
        final answer = await rig.route('input:0', 1, on: true);
        rig.looper.setMonitorInputMode(input: 0, mode: since);

        expect(
          await rig.run(UndoEdit(answer.undo!)),
          _refused(CommandReason.notFound),
        );
        expect(rig.looper.monitorMode(0), since);
      });
    }

    test('hear both inputs of a pair', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      await rig.runtime.mix.setInputPair(input: 0, paired: true);

      final answer = await rig.route('input:0', 1, on: true);
      for (final input in [0, 1]) {
        expect(rig.looper.monitorOutput(input), 12);
        expect(rig.looper.monitorMode(input), MonitorMode.on);
      }
      expect(rig.routing.plays, isNot(contains('input:1')));

      await rig.run(UndoEdit(answer.undo!));
      for (final input in [0, 1]) {
        expect(rig.looper.monitorOutput(input), 3);
        expect(rig.looper.monitorMode(input), MonitorMode.off);
      }
    });

    test('take a track while it records', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      await rig.startTake(0);

      expect(await rig.route('track:0', 1, on: true), _done);

      expect(rig.playsOf('track:0'), [0, 1]);
      expect(rig.looper.state.tracks[0].state, TrackState.recording);
    });

    test('take every tap made while a Bounce holds the track', () async {
      final rig = await CompanionRig.boot(outputs: 6);
      await rig.record(0);
      final bounce = rig.looper.bounce(
        const SelectedRender(sources: {0}, tails: RenderTailRule.cut),
        destination: 2,
        keepSources: true,
      );
      expect((await bounce.run!.outcome).landed, isTrue);

      final undone = rig.looper.undoBounce(channel: 2);
      final answers = await Future.wait([
        rig.route('track:2', 1, on: true),
        rig.route('track:2', 2, on: true),
        rig.route('track:2', 1, on: false),
      ]);

      expect(await undone, EngineResult.ok);
      expect(answers, everyElement(_done));
      expect(rig.playsOf('track:2'), [0, 2]);
    });

    test('say when a route cannot be saved', () async {
      final disk = _Disk();
      final rig = await CompanionRig.boot(store: disk, outputs: 4);
      disk.full = true;

      for (final source in ['input:0', 'click']) {
        expect(
          (await rig.route(source, 1, on: true)).reason,
          CommandReason.notSaved,
        );
        // It is heard there all the same.
        expect(rig.playsOf(source), [1]);
      }
      for (final source in ['track:0', 'backing']) {
        final before = rig.playsOf(source);
        expect(
          await rig.route(source, 1, on: true),
          const CommandAnswer.failed(CommandReason.notSaved),
        );
        expect(rig.playsOf(source), before);
      }
      disk.full = false;
    });

    test('refuse what the console does not have', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      for (final (source, output) in [
        ('track:8', 0),
        ('input:4', 0),
        ('input:40', 0),
        ('speaker', 0),
        ('track:0', 2),
        ('track:0', -1),
      ]) {
        expect(
          await rig.route(source, output, on: true),
          _refused(CommandReason.notFound),
          reason: '$source in $output',
        );
      }
      expect(rig.notices, isEmpty);
      expect(rig.log.lines, isEmpty);
    });

    test('keep the routes of inputs that could not be read', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      rig.runtime.fxPersistence.inputRestoreFailed = true;

      expect(
        await rig.route('input:0', 1, on: true),
        _refused(CommandReason.sessionBusy),
      );
      expect(await rig.route('track:0', 1, on: true), _done);
    });

    test('keep a backing track whose mix could not be read', () async {
      final rig = await CompanionRig.boot(
        // Not the text that it reads.
        store: FakeKeyValueStore()..values['backing.mix'] = 1,
        outputs: 4,
      );
      final said = rig.notices.length;

      expect(
        await rig.route('backing', 1, on: true),
        _refused(CommandReason.notReady),
      );
      // The console says nothing about a tap that nobody made there.
      expect(rig.notices, hasLength(said));
    });

    test('are none while no interface is open', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      rig.looper.stopEngine();
      await rig.until(() => rig.routing.outputs.isEmpty, what: 'stopped audio');

      expect(rig.playsOf('track:0'), isEmpty);
      expect(
        await rig.route('track:0', 1, on: true),
        _refused(CommandReason.notFound),
      );
    });
  });
}
