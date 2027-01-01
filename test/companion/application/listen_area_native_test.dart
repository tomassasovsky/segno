@Tags(['fuzz'])
library;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';

import '../helpers/companion_rig.dart';
import '../helpers/full_disk.dart';

extension on CompanionRig {
  List<TrackListen> get listen => shown<ListenInfo>(StateKeys.listen).tracks;

  List<int> playsOf(String source) =>
      shown<RoutingInfo>(StateKeys.routing).plays[source]!;
}

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

const _done = CommandAnswer.ok();

void main() {
  group('solo, over the native engine', () {
    test('is set for each track, and ends with the console', () async {
      final rig = await CompanionRig.boot();
      expect(rig.listen, hasLength(8));
      expect(rig.listen.any((track) => track.solo), isFalse);

      expect(await rig.run(const SetTrackSolo(channel: 1, solo: true)), _done);
      expect(await rig.run(const SetTrackSolo(channel: 3, solo: true)), _done);
      expect(await rig.run(const SetTrackSolo(channel: 1, solo: false)), _done);

      expect(
        [for (final track in rig.listen) track.solo],
        [for (var channel = 0; channel < 8; channel++) channel == 3],
      );
      expect(rig.notices, isEmpty);
      await rig.close();
      final again = await CompanionRig.boot(
        store: rig.store,
        folder: rig.folder,
      );
      expect(again.listen.any((track) => track.solo), isFalse);
    });

    test('is told to the app when the console changes it', () async {
      final rig = await CompanionRig.boot();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final told = rig.bridge.changes.first;

      await rig.runtime.mix.setTrackSolo(channel: 2, solo: true);

      await told.timeout(const Duration(seconds: 2));
      expect(rig.listen[2].solo, isTrue);
    });
  });

  group('the pedals of a track on the live inputs, over the native engine', () {
    test('are set for a track, and are the same after a restart', () async {
      final rig = await CompanionRig.boot();

      expect(
        await rig.run(const SetMonitorThrough(channel: 2, mode: .armed)),
        _done,
      );
      expect(
        await rig.run(const SetMonitorThrough(channel: 4, mode: .recording)),
        _done,
      );
      expect(
        await rig.run(const SetMonitorThrough(channel: 2, mode: .off)),
        _done,
      );

      void expectAll(CompanionRig rig) => expect(
        [for (final track in rig.listen) track.through],
        [
          for (var channel = 0; channel < 8; channel++)
            if (channel == 4) MonitorThrough.recording else MonitorThrough.off,
        ],
      );

      expectAll(rig);
      await rig.close();
      expectAll(await CompanionRig.boot(store: rig.store, folder: rig.folder));
    });

    test('stay off when there is no room for them', () async {
      final rig = await CompanionRig.boot();
      var answer = _done;
      for (var at = 0; at < 200 && answer.status == ResultStatus.ok; at++) {
        answer = await rig.run(
          AddPedal(chain: 'track:${at % 8}', index: 0, look: 'Reverb'),
        );
      }
      expect(answer, _refused(CommandReason.noRoom));

      expect(
        await rig.run(const SetMonitorThrough(channel: 0, mode: .armed)),
        _refused(CommandReason.noRoom),
      );
      expect(rig.listen[0].through, MonitorThrough.off);
    });

    test('say when they cannot be saved', () async {
      final disk = FullDisk();
      final rig = await CompanionRig.boot(store: disk);
      disk.full = true;

      expect(
        await rig.run(const SetMonitorThrough(channel: 0, mode: .armed)),
        const CommandAnswer.ok(reason: CommandReason.notSaved),
      );
      // They are heard all the same.
      expect(rig.listen[0].through, MonitorThrough.armed);
      disk.full = false;
    });

    test('are told to the app when the console changes them', () async {
      final rig = await CompanionRig.boot();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final told = rig.bridge.changes.first;

      await rig.runtime.fxEdits.setMonitorThrough(0, MonitorThrough.armed);

      await told.timeout(const Duration(seconds: 2));
      expect(rig.listen[0].through, MonitorThrough.armed);
    });
  });

  group('an input that is played, over the native engine', () {
    for (final (heard, mode) in const [
      (InputHeard.auto, MonitorMode.auto),
      (InputHeard.on, MonitorMode.on),
    ]) {
      test('is heard as ${heard.name}, and that is saved', () async {
        final rig = await CompanionRig.boot();
        expect(rig.input(0).heard, InputHeard.off);

        final answer = await rig.run(SetInputHeard(input: 0, heard: heard));

        expect(answer.status, ResultStatus.ok);
        expect(rig.looper.monitorMode(0), mode);
        expect(rig.input(0).heard, heard);
        expect(rig.input(1).heard, InputHeard.off);
        // The Monitor page restores it.
        expect(await rig.settings.loadMonitorInputMode(0), heard.name);
      });
    }

    test('goes back to its own outputs when it is heard again', () async {
      final rig = await CompanionRig.boot(outputs: 4);
      await rig.run(const SetPlaysIn(source: 'input:0', output: 1, on: true));

      await rig.run(const SetInputHeard(input: 0, heard: .off));
      expect(rig.playsOf('input:0'), isEmpty);
      await rig.run(const SetInputHeard(input: 0, heard: .auto));

      expect(rig.playsOf('input:0'), [1]);
    });

    test('is heard with the other of its pair, and each has its own back when '
        'it is undone', () async {
      final rig = await CompanionRig.boot();
      await rig.runtime.mix.setInputPair(input: 0, paired: true);
      rig.looper.setMonitorInputMode(input: 1, mode: MonitorMode.auto);

      final answer = await rig.run(const SetInputHeard(input: 0, heard: .on));
      expect(rig.looper.monitorMode(0), MonitorMode.on);
      expect(rig.looper.monitorMode(1), MonitorMode.on);

      expect(await rig.run(UndoEdit(answer.undo!)), _done);
      expect(rig.looper.monitorMode(0), MonitorMode.off);
      expect(rig.looper.monitorMode(1), MonitorMode.auto);
    });

    test('keeps what somebody else chose since', () async {
      final rig = await CompanionRig.boot();
      final answer = await rig.run(const SetInputHeard(input: 0, heard: .on));
      await rig.run(const SetInputHeard(input: 0, heard: .auto));

      expect(
        await rig.run(UndoEdit(answer.undo!)),
        _refused(CommandReason.notFound),
      );
      expect(rig.input(0).heard, InputHeard.auto);
    });

    test('leaves no step when it is heard so already', () async {
      final rig = await CompanionRig.boot();
      expect(await rig.run(const SetInputHeard(input: 0, heard: .off)), _done);
    });
  });

  group('what the app asks of the live sound', () {
    for (final command in const <Command>[
      SetTrackSolo(channel: 8, solo: true),
      SetTrackSolo(channel: -1, solo: true),
      SetMonitorThrough(channel: 8, mode: .armed),
      SetInputHeard(input: 4, heard: .on),
      SetInputHeard(input: 40, heard: .on),
    ]) {
      test('is refused for ${command.toJson()}, which is not there', () async {
        final rig = await CompanionRig.boot();
        expect(await rig.run(command), _refused(CommandReason.notFound));
        expect(rig.notices, isEmpty);
        expect(rig.log.lines, isEmpty);
      });
    }

    test('is refused while a session loads', () async {
      final rig = await CompanionRig.boot();
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);

      for (final command in const <Command>[
        SetTrackSolo(channel: 0, solo: true),
        SetMonitorThrough(channel: 0, mode: .armed),
        SetInputHeard(input: 0, heard: .on),
      ]) {
        expect(
          await rig.run(command),
          _refused(CommandReason.sessionBusy),
          reason: command.kind,
        );
      }
      expect(rig.input(0).heard, InputHeard.off);
      expect(rig.listen.first, const TrackListen(solo: false, through: .off));
    });

    test(
      'is not changed for an input whose settings could not be read',
      () async {
        final rig = await CompanionRig.boot();
        rig.runtime.fxPersistence.inputRestoreFailed = true;

        expect(
          await rig.run(const SetInputHeard(input: 0, heard: .on)),
          _refused(CommandReason.sessionBusy),
        );
        expect(rig.looper.monitorMode(0), MonitorMode.off);
      },
    );
  });
}
