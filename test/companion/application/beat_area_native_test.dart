@Tags(['fuzz'])
library;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/companion/application/beat_area.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';
import 'package:segno/looper/model/owned_setting.dart';

import '../helpers/companion_rig.dart';

const _ok = CommandAnswer.ok();

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

/// Impulse with a sample in its first and its fourth slot, and every setting
/// at its lowest.
AbletonSound _slotKit(InstrumentRepository instruments) => AbletonSound(
  device: 'InstrumentImpulse',
  presetName: 'Junk',
  values: {
    for (final parameter in instruments.parametersOfDevice('InstrumentImpulse'))
      parameter.name: parameter.min,
  },
  zones: [
    for (final slot in [0, 3])
      SampleZone(
        place: 'Samples/$slot.wav',
        values: {'Slot': slot.toDouble(), 'Start': 0, 'End': 100},
      ),
  ],
);

void main() {
  group('$BeatArea over the native engine', () {
    InstrumentsInfo shown(CompanionRig rig) => rig.shown(StateKeys.instruments);
    ClickInfo click(CompanionRig rig) => rig.shown(StateKeys.click);

    group('the click', () {
      test('is set, shown, and survives a restart', () async {
        final rig = await CompanionRig.boot();
        expect(await rig.run(const SetClickMode(ClickMode.playRec)), _ok);
        expect(await rig.run(const SetClickLevel(.3)), _ok);
        expect(await rig.run(const SetRecordTiming(RecordTiming.bar)), _ok);
        const set = ClickInfo(
          mode: ClickMode.playRec,
          gain: .3,
          timing: RecordTiming.bar,
        );
        expect(click(rig), set);
        expect(rig.looper.state.transport.clickMode, ClickMode.playRec);
        await rig.close();

        final again = await CompanionRig.boot(
          store: rig.store,
          folder: rig.folder,
        );
        expect(click(again), set);
      });

      test('takes no level out of range, and no mode or timing during a '
          'take, and says so on no screen', () async {
        final rig = await CompanionRig.boot();
        final notices = <SettingOutcome>[];
        final listeners = [
          rig.runtime.tempo.clickVolumeOwner.failures.listen(notices.add),
          rig.runtime.tempo.clickModeOwner.failures.listen(notices.add),
        ];
        addTearDown(() => Future.wait([for (final l in listeners) l.cancel()]));
        for (final gain in [-.1, 2.1, double.nan]) {
          expect(
            await rig.run(SetClickLevel(gain)),
            _refused(CommandReason.invalid),
          );
        }

        await rig.startTake(0);
        final before = click(rig);
        for (final command in [
          const SetClickMode(ClickMode.playRec),
          const SetRecordTiming(RecordTiming.bar),
        ]) {
          expect(await rig.run(command), _refused(CommandReason.locked));
        }
        expect(click(rig), before);
        // Its level is not part of the take.
        expect(await rig.run(const SetClickLevel(.1)), _ok);
        expect(notices, isEmpty);
      });
    });

    group('the time signature', () {
      test('is shown before the answer', () async {
        final rig = await CompanionRig.boot();
        expect(
          await rig.run(const SetSignature(numerator: 6, denominator: 8)),
          _ok,
        );
        expect((rig.transport.numerator, rig.transport.denominator), (6, 8));
      });

      test(
        'takes only what the console offers, and none over a loop',
        () async {
          final rig = await CompanionRig.boot();
          expect(
            await rig.run(const SetSignature(numerator: 13, denominator: 3)),
            _refused(CommandReason.invalid),
          );
          await rig.record(0);
          expect(
            await rig.run(const SetSignature(numerator: 3, denominator: 4)),
            _refused(CommandReason.locked),
          );
          expect((rig.transport.numerator, rig.transport.denominator), (4, 4));
        },
      );
    });

    group('the kits', () {
      test(
        'are added with a name of their own, and take another sound',
        () async {
          final rig = await CompanionRig.boot();
          expect(shown(rig).kits, isEmpty);
          expect(shown(rig).canAdd, isTrue);
          final sounds = shown(rig).sounds;
          expect([for (final s in sounds) s.id], ['drums', 'electronic-drums']);
          expect(
            rig
                .shown<InstrumentsInfo>(StateKeys.instruments, language: 'es')
                .sounds
                .map((sound) => sound.name),
            isNot([for (final s in sounds) s.name]),
          );

          expect(await rig.run(const AddKit('drums')), _ok);
          expect(await rig.run(const AddKit('drums')), _ok);
          final [first, second] = shown(rig).kits;
          expect(first.name, sounds.first.name);
          expect(second.name, '${sounds.first.name} 2');
          expect(first.sound, 'drums');
          expect(
            [for (final pad in first.pads) (pad.note, pad.kind)],
            [
              (36, PadKind.kick),
              (38, PadKind.snare),
              (39, PadKind.clap),
              (42, PadKind.hat),
            ],
          );
          // Its level is the one of its input.
          expect(
            await rig.run(SetInputLevel(input: first.input, gain: .4)),
            _ok,
          );
          expect(rig.input(first.input).gain, .4);

          expect(
            await rig.run(
              SetKitSound(kit: first.id, sound: 'electronic-drums'),
            ),
            isA<CommandAnswer>().having(
              (answer) => answer.status,
              'status',
              ResultStatus.ok,
            ),
          );
          expect(shown(rig).kits.first.sound, 'electronic-drums');
          expect(shown(rig).kits.last.sound, 'drums');
        },
      );

      test('keep their settings when their sound is chosen again', () async {
        final rig = await CompanionRig.boot();
        await rig.run(const AddKit('drums'));
        final id = shown(rig).kits.single.id;
        List<double> params() =>
            (rig.instruments.workingCopy.byId(id)!.sound as PatchSound).params;
        final changed = [...params()]..[0] = params()[0] == 0 ? .1 : 0;
        await rig.runtime.instruments!.owner.update(
          (live) => live.replace(
            live
                .byId(id)!
                .copyWith(
                  sound: PatchSound(id: 'drums', params: changed),
                ),
          ),
        );
        expect(params(), changed);

        expect(await rig.run(SetKitSound(kit: id, sound: 'drums')), _ok);
        expect(params(), changed);

        // Another sound, taken back, is as the player had set it.
        final other = SetKitSound(kit: id, sound: 'electronic-drums');
        final chosen = await rig.run(other);
        expect(await rig.run(UndoEdit(chosen.undo!)), _ok);
        expect(shown(rig).kits.single.sound, 'drums');
        expect(params(), changed);
        expect(
          await rig.run(UndoEdit(chosen.undo!)),
          _refused(CommandReason.notFound),
        );

        // Not once someone gave the kit yet another one.
        final again = await rig.run(other);
        await rig.runtime.instruments!.chooseSound(id, 'drums');
        expect(
          await rig.run(UndoEdit(again.undo!)),
          _refused(CommandReason.notFound),
        );
      });

      test('take back the sound that was there when the change had its '
          'turn', () async {
        final rig = await CompanionRig.boot();
        await rig.run(const AddKit('drums'));
        final id = shown(rig).kits.single.id;
        final settings = rig.runtime.instruments!;
        final sound = rig.instruments.workingCopy.byId(id)!.sound as PatchSound;
        final tuned = PatchSound(
          id: 'drums',
          params: [11, ...sound.params]..removeAt(1),
        );
        // Still in the queue when the phone asks.
        final tuning = settings.owner.update(
          (live) => live.replace(live.byId(id)!.copyWith(sound: tuned)),
          address: 'tuning',
        );
        final chosen = await rig.run(
          SetKitSound(kit: id, sound: 'electronic-drums'),
        );
        await tuning;
        expect(shown(rig).kits.single.sound, 'electronic-drums');
        expect(await rig.run(UndoEdit(chosen.undo!)), _ok);
        expect(rig.instruments.workingCopy.byId(id)!.sound, tuned);
      });

      test('are refused for want of a sound, a kit, room or time', () async {
        final rig = await CompanionRig.boot();
        for (final command in [
          const AddKit('trumpet'),
          // It is there, but it is no kit.
          AddKit(
            rig.instruments.sounds.firstWhere((sound) => !sound.isDrums).id,
          ),
          const SetKitSound(kit: 'none', sound: 'drums'),
        ]) {
          expect(await rig.run(command), _refused(CommandReason.notFound));
        }
        rig.locked = true;
        expect(
          await rig.run(const AddKit('drums')),
          _refused(CommandReason.notReady),
        );
        rig.locked = false;
        while (shown(rig).canAdd) {
          expect(await rig.run(const AddKit('drums')), _ok);
        }
        expect(shown(rig).kits, hasLength(8));
        expect(
          await rig.run(const AddKit('drums')),
          _refused(CommandReason.noRoom),
        );
      });

      test("show the player's own kit with the slots that hold a sample, and "
          'keep it', () async {
        final rig = await CompanionRig.boot();
        final sound = _slotKit(rig.instruments);
        expect(rig.instruments.plays(sound), isTrue);
        await rig.runtime.instruments!.addAbletonPreset(
          sound: sound,
          name: 'Junk',
        );
        final kit = shown(rig).kits.single;
        expect(kit.name, 'Junk');
        expect(
          [for (final pad in kit.pads) (pad.note, pad.kind)],
          [(60, PadKind.pad1), (65, PadKind.pad4)],
        );
        expect(
          shown(rig).sounds.map((sound) => sound.id),
          isNot(contains(kit.sound)),
        );
        expect(
          await rig.run(SetKitSound(kit: kit.id, sound: 'drums')),
          _refused(CommandReason.notFound),
        );
        expect(rig.instruments.workingCopy.byId(kit.id)!.sound, sound);
      });

      test('are not shown by a console without instruments', () async {
        final rig = await CompanionRig.boot();
        final area = BeatArea(
          looper: rig.looper,
          fxPersistence: rig.runtime.fxPersistence,
          tempo: rig.runtime.tempo,
          timing: rig.runtime.timing,
          instruments: null,
          undo: EditUndo(),
          takeLocked: () => false,
          log: rig.log.sink,
        );
        final view = <String, StateValue>{};
        area.addTo(view, (
          boards: const {},
          l10n: AppLocalizationsEn(),
          shelf: false,
        ));
        expect(view.keys, [StateKeys.click]);
        expect(area.wakes, hasLength(2));
        expect(
          await area.addKit(const AddKit('drums')),
          _refused(CommandReason.notFound),
        );
        expect(
          await area.hitPad(const HitPad(kit: 'a', note: 36, velocity: 100)),
          _refused(CommandReason.notFound),
        );
      });
    });

    group('a hit', () {
      test('sounds and is let go at once', () async {
        final rig = await CompanionRig.boot();
        await rig.run(const AddKit('drums'));
        final kit = shown(rig).kits.single;
        final slot = rig.instruments.workingCopy.byId(kit.id)!.slot;
        rig.engine.notes.clear();

        expect(await rig.run(HitPad(kit: kit.id, note: 36, velocity: 90)), _ok);
        expect(rig.engine.notes, ['on 36 at 90', 'off']);
        var loudest = .0;
        await rig.until(() {
          final peak = rig.engine.snapshot().instruments.peaks[slot];
          if (peak > loudest) loudest = peak;
          return loudest > .01;
        }, what: 'sound of the kick');
      });

      test('sounds on a pad that the kit has, and nowhere else', () async {
        final rig = await CompanionRig.boot();
        await rig.run(const AddKit('drums'));
        final kit = shown(rig).kits.single.id;
        rig.engine.notes.clear();
        for (final (hit, reason) in [
          (HitPad(kit: kit, note: 36, velocity: 0), CommandReason.invalid),
          (HitPad(kit: kit, note: 36, velocity: 128), CommandReason.invalid),
          (HitPad(kit: kit, note: 37, velocity: 90), CommandReason.notFound),
          (
            const HitPad(kit: 'gone', note: 36, velocity: 90),
            CommandReason.notFound,
          ),
        ]) {
          expect(await rig.run(hit), _refused(reason));
        }
        expect(rig.engine.notes, isEmpty);
      });
    });
  });
}
