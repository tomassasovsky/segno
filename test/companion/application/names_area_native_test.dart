@Tags(['fuzz'])
library;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/companion_rig.dart';
import '../helpers/full_disk.dart';

extension on CompanionRig {
  /// What each thing is called, as the app shows it.
  String nameOf(String spot) => switch (BoardPlace.tryParse(spot)!) {
    BoardPlace(stage: BoardStage.input, :final index) => input(index).name,
    BoardPlace(stage: BoardStage.track, :final index) => track(index).name,
    BoardPlace(:final index) => shown<RoutingInfo>(
      StateKeys.routing,
    ).outputs[index].name,
  };

  Future<CommandAnswer> rename(String spot, String name) =>
      run(RenameSpot(spot: spot, name: name));
}

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

final Matcher _done = isA<CommandAnswer>()
    .having((answer) => answer.status, 'status', ResultStatus.ok)
    .having((answer) => answer.reason, 'reason', isNull);

const _kit = 'input:32';

void main() {
  group('a name, over the native engine', () {
    for (final (spot, first) in const [
      ('input:1', 'Input 2'),
      ('track:2', 'TRACK 3'),
      ('output:1', 'Outputs 3–4'),
    ]) {
      test('is given to $spot, and is the same after a restart', () async {
        final rig = await CompanionRig.boot(outputs: 4);
        expect(rig.nameOf(spot), first);

        expect(await rig.rename(spot, ' Lead '), _done);

        expect(rig.nameOf(spot), 'Lead');
        await rig.close();
        final again = await CompanionRig.boot(
          store: rig.store,
          folder: rig.folder,
        );
        await again.until(
          () => again.nameOf(spot) == 'Lead',
          what: 'the name of $spot',
        );
      });

      test('of $spot is taken back, to none when it had none', () async {
        final rig = await CompanionRig.boot(outputs: 4);
        final given = await rig.rename(spot, 'Lead');
        final changed = await rig.rename(spot, 'Solo');

        expect(await rig.run(UndoEdit(changed.undo!)), _done);
        expect(rig.nameOf(spot), 'Lead');
        expect(await rig.run(UndoEdit(given.undo!)), _done);
        expect(rig.nameOf(spot), first);
      });

      test('of $spot stays when somebody gave it another since', () async {
        final rig = await CompanionRig.boot(outputs: 4);
        final answer = await rig.rename(spot, 'Lead');
        await rig.rename(spot, 'Solo');

        expect(
          await rig.run(UndoEdit(answer.undo!)),
          _refused(CommandReason.notFound),
        );
        expect(rig.nameOf(spot), 'Solo');
      });

      test('of $spot is the last one given, however quick', () async {
        final rig = await CompanionRig.boot(outputs: 4);
        await rig.rename(spot, 'Lead');

        final answers = await Future.wait([
          rig.rename(spot, 'Solo'),
          rig.rename(spot, 'Lead'),
        ]);

        expect(answers, everyElement(_done));
        expect(rig.nameOf(spot), 'Lead');
        // Each goes back to the one before it.
        expect(await rig.run(UndoEdit(answers.last.undo!)), _done);
        expect(rig.nameOf(spot), 'Solo');
      });

      test(
        'of $spot is not taken back over one that waits before it',
        () async {
          final rig = await CompanionRig.boot(outputs: 4);
          final given = await rig.rename(spot, 'Lead');

          final (next, back) = await (
            rig.rename(spot, 'Solo'),
            rig.run(UndoEdit(given.undo!)),
          ).wait;

          expect(next, _done);
          expect(back, _refused(CommandReason.notFound));
          expect(rig.nameOf(spot), 'Solo');
        },
      );

      test('of $spot stays what it was on a full disk', () async {
        final disk = FullDisk();
        final rig = await CompanionRig.boot(store: disk, outputs: 4);
        disk.full = true;

        expect(
          await rig.rename(spot, 'Lead'),
          const CommandAnswer.failed(CommandReason.notSaved),
        );
        expect(rig.nameOf(spot), first);
      });
    }

    test('says what is plugged into an input', () async {
      final rig = await CompanionRig.boot();
      expect(rig.input(0).source, InputSource.unknown);

      await rig.rename('input:0', 'Guitar');
      expect(rig.input(0).source, InputSource.guitar);
    });

    test('is given to an instrument, and taken back', () async {
      final rig = await CompanionRig.boot();
      await rig.run(const AddKit('electronic-drums'));
      await rig.until(
        () => rig.looper.lastState.liveSources.isNotEmpty,
        what: 'the kit',
      );
      final before = rig.nameOf(_kit);

      final answer = await rig.rename(_kit, 'Beats');
      expect(answer, _done);
      await rig.until(() => rig.nameOf(_kit) == 'Beats', what: 'the new name');

      expect(await rig.run(UndoEdit(answer.undo!)), _done);
      await rig.until(() => rig.nameOf(_kit) == before, what: 'the old name');
      expect(await rig.rename(_kit, ''), _refused(CommandReason.invalid));
    });

    for (final spot in ['input:0', 'output:0']) {
      test('of $spot is not taken back on another interface', () async {
        final rig = await CompanionRig.boot();
        final answer = await rig.rename(spot, 'Lead');
        rig.engine.name = 'Other interface';
        await rig.until(
          () => rig.nameOf(spot) != 'Lead',
          what: 'the other interface',
        );
        expect(await rig.rename(spot, 'Lead'), _done);

        expect(
          await rig.run(UndoEdit(answer.undo!)),
          _refused(CommandReason.notFound),
        );
        expect(rig.nameOf(spot), 'Lead');
      });
    }

    test('is taken from an input, which is called by its jack then', () async {
      final rig = await CompanionRig.boot();
      await rig.rename('input:0', 'Voice');

      expect(await rig.rename('input:0', ''), _done);
      expect(rig.nameOf('input:0'), 'Input 1');
    });

    for (final (spot, name, reason) in const [
      ('track:0', ' ', CommandReason.invalid),
      ('track:8', 'Lead', CommandReason.notFound),
      ('input:9', 'Lead', CommandReason.notFound),
      (_kit, 'Lead', CommandReason.notFound),
      ('output:1', 'Lead', CommandReason.notFound),
      ('allTracks', 'Lead', CommandReason.notFound),
      ('loop:0:0', 'Lead', CommandReason.notFound),
      ('nothing', 'Lead', CommandReason.notFound),
    ]) {
      test('"$name" is refused for $spot as ${reason.name}', () async {
        final rig = await CompanionRig.boot();

        expect(await rig.rename(spot, name), _refused(reason));
      });
    }

    test('is not given while a session loads', () async {
      final rig = await CompanionRig.boot();
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);

      for (final spot in ['input:0', 'track:0', 'output:0']) {
        expect(
          await rig.rename(spot, 'Lead'),
          _refused(CommandReason.sessionBusy),
        );
      }
    });
  });
}
