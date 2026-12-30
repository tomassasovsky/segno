import 'package:bloc_test/bloc_test.dart';
import 'package:companion/beat/beat.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../beat_console.dart';

void main() {
  group(BeatCubit, () {
    late BeatConsole console;

    setUp(() => console = BeatConsole(kits: const [drumKit, sampleKit]));

    BeatCubit build() => BeatCubit(console: console);

    /// Runs [act] once the cubit has heard what the console says.
    Future<void> Function(BeatCubit) once(void Function(BeatCubit) act) =>
        (cubit) async {
          await pumpEventQueue();
          act(cubit);
          await pumpEventQueue();
        };

    blocTest(
      'plays the first kit, at the level of its input',
      build: build,
      act: once((_) {}),
      verify: (cubit) {
        expect(cubit.state.kit, drumKit);
        expect(cubit.state.input?.gain, .8);
        expect(cubit.state.sound?.name, 'Drums');
        expect(cubit.state.signature, (4, 4));
        expect(cubit.state.click?.mode, ClickMode.rec);
      },
    );

    blocTest(
      'has no kit on a console without instruments',
      setUp: () => console = BeatConsole(kits: const []),
      build: build,
      act: once((cubit) => cubit.hit(36)),
      verify: (cubit) {
        expect(cubit.state.kit, isNull);
        expect(console.sent, isEmpty);
      },
    );

    group('hit', () {
      blocTest(
        'sends each of ten hits, none in the place of another',
        build: build,
        act: once((cubit) {
          for (var hit = 0; hit < 10; hit++) {
            cubit.hit(hit.isEven ? 36 : 38);
          }
        }),
        verify: (_) => expect(console.sent, [
          for (var hit = 0; hit < 10; hit++)
            HitPad(kit: 'kit-1', note: hit.isEven ? 36 : 38, velocity: 100),
        ]),
      );
    });

    group('chooseKit', () {
      blocTest(
        'plays the other kit, at its own level',
        build: build,
        act: once(
          (cubit) => cubit
            ..chooseKit('kit-2')
            ..hit(60),
        ),
        verify: (cubit) {
          expect(cubit.state.kit, sampleKit);
          expect(cubit.state.input?.gain, 1);
          expect(console.sent, const [
            HitPad(kit: 'kit-2', note: 60, velocity: 100),
          ]);
        },
      );

      blocTest(
        'no longer hears the input of the kit before',
        build: build,
        act: once((cubit) {
          cubit.chooseKit('kit-2');
          console.input(32, gain: .1);
        }),
        verify: (cubit) => expect(cubit.state.input?.gain, 1),
      );

      blocTest(
        'goes back to the first kit when the chosen one is gone',
        build: build,
        act: once((cubit) {
          cubit.chooseKit('kit-2');
          console.instruments(const [drumKit]);
        }),
        verify: (cubit) => expect(cubit.state.kit, drumKit),
      );
    });

    group('setSound', () {
      blocTest(
        'gives the kit the sound, with a step back',
        build: build,
        act: once((cubit) => cubit.setSound('electronic-drums')),
        verify: (_) => expect(console.edited, const [
          (
            SetKitSound(kit: 'kit-1', sound: 'electronic-drums'),
            SetKitSound(kit: 'kit-1', sound: 'drums'),
          ),
        ]),
      );

      blocTest(
        "never takes the player's own samples out of a kit",
        build: build,
        act: once(
          (cubit) => cubit
            ..chooseKit('kit-2')
            ..setSound('drums'),
        ),
        verify: (_) => expect(console.edited, isEmpty),
      );
    });

    group('addKit', () {
      const added = KitInfo(
        id: 'kit-3',
        input: 34,
        name: 'Drum kit 2',
        sound: 'drums',
        pads: drumPads,
      );

      blocTest(
        'plays the kit that it added, which comes before the answer',
        build: build,
        act: once((cubit) {
          console.answer = (_) {
            console.instruments(const [drumKit, sampleKit, added]);
            return const CommandAnswer.ok();
          };
          cubit.addKit();
        }),
        verify: (cubit) {
          expect(console.sent, const [AddKit('drums')]);
          expect(cubit.state.kit, added);
        },
      );

      blocTest(
        'adds one for two quick taps',
        build: build,
        act: once(
          (cubit) => cubit
            ..addKit()
            ..addKit(),
        ),
        verify: (_) => expect(console.sent, hasLength(1)),
      );

      blocTest(
        'stays with its kit when the console refuses, whoever adds one later',
        build: build,
        act: (cubit) async {
          console.answer = (_) =>
              const CommandAnswer.refused(CommandReason.noRoom);
          await pumpEventQueue();
          cubit.addKit();
          await pumpEventQueue();
          console.instruments(const [drumKit, sampleKit, added]);
          await pumpEventQueue();
        },
        verify: (cubit) => expect(cubit.state.kit, drumKit),
      );

      blocTest(
        'asks for none when there is no room',
        setUp: () => console.instruments(const [drumKit], canAdd: false),
        build: build,
        act: once((cubit) => cubit.addKit()),
        verify: (_) => expect(console.sent, isEmpty),
      );
    });

    group('the level of the kit', () {
      blocTest(
        'is one gesture on the input of the kit',
        build: build,
        act: once(
          (cubit) => cubit
            ..levelTouched()
            ..levelTurned(.5)
            ..levelTurned(.4)
            ..levelReleased(),
        ),
        verify: (_) {
          final hold = console.holds.single;
          expect(hold.back, const SetInputLevel(input: 32, gain: .8));
          expect(hold.turned, const [
            SetInputLevel(input: 32, gain: .5),
            SetInputLevel(input: 32, gain: .4),
          ]);
          expect(hold.released, isTrue);
        },
      );

      blocTest(
        'lets go when the console takes the kit away',
        build: build,
        act: once((cubit) {
          cubit.levelTouched();
          console.instruments(const [sampleKit]);
        }),
        verify: (_) => expect(console.holds.single.released, isTrue),
      );

      blocTest(
        'lets go when the page is gone',
        build: build,
        act: once((cubit) => cubit.levelTouched()),
        tearDown: () => expect(console.holds.single.released, isTrue),
      );
    });

    blocTest(
      'turns the level of the click as one gesture',
      build: build,
      act: once(
        (cubit) => cubit
          ..clickLevelTouched()
          ..clickLevelTurned(1.5)
          ..levelReleased(),
      ),
      verify: (_) {
        final hold = console.holds.single;
        expect(hold.back, const SetClickLevel(1));
        expect(hold.turned, const [SetClickLevel(1.5)]);
        expect(hold.released, isTrue);
      },
    );

    group('setSignature', () {
      blocTest(
        'sets it, with a step back',
        build: build,
        act: once((cubit) => cubit.setSignature((7, 8))),
        verify: (_) => expect(console.edited, const [
          (
            SetSignature(numerator: 7, denominator: 8),
            SetSignature(numerator: 4, denominator: 4),
          ),
        ]),
      );

      blocTest(
        'sends nothing while the loops hold it',
        setUp: () => console.signature(isLocked: true),
        build: build,
        act: once((cubit) => cubit.setSignature((7, 8))),
        verify: (cubit) {
          expect(cubit.state.signatureLocked, isTrue);
          expect(console.edited, isEmpty);
        },
      );
    });

    blocTest(
      'sets the click and the record timing, and nothing that is set already',
      build: build,
      act: once(
        (cubit) => cubit
          ..setClickMode(ClickMode.rec)
          ..setClickMode(ClickMode.playRec)
          ..setTiming(RecordTiming.loopStart)
          ..setTiming(RecordTiming.bar),
      ),
      verify: (_) => expect(console.edited, const [
        (SetClickMode(ClickMode.playRec), SetClickMode(ClickMode.rec)),
        (
          SetRecordTiming(RecordTiming.bar),
          SetRecordTiming(RecordTiming.loopStart),
        ),
      ]),
    );

    for (final (silence, muted, heard) in const [
      (null, false, InputHeard.on),
      (KitSilence.muted, true, InputHeard.on),
      (KitSilence.unheard, false, InputHeard.off),
      (KitSilence.recordingOnly, false, InputHeard.auto),
    ]) {
      blocTest(
        'knows whether the pads are heard: $silence',
        setUp: () => console.input(32, muted: muted, heard: heard),
        build: build,
        act: once((_) {}),
        verify: (cubit) => expect(cubit.state.silence, silence),
      );
    }
  });
}
