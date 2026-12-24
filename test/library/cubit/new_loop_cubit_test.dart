import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/library/application/eds_setup.dart';
import 'package:segno/library/cubit/new_loop_cubit.dart';

import '../../helpers/helpers.dart';

class _MockLooper extends Mock implements LooperRepository;

/// The bundled presets, counting each listing, and holding or failing a
/// listing when a test says so.
class _Source implements FxCatalogueSource {
  new(this._bundle);

  final FxCatalogueSource _bundle;
  int listings = 0;
  Completer<void>? hold;
  int failFirst = 0;
  bool missing = false;

  @override
  Future<Set<String>> listKeys() async {
    listings++;
    await hold?.future;
    if (failFirst > 0) {
      failFirst--;
      throw StateError('read failed');
    }
    final keys = await _bundle.listKeys();
    return missing ? {} : keys;
  }

  @override
  Future<String> loadString(String key) => _bundle.loadString(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(NewLoopCubit, () {
    late _Source source;
    late _MockLooper looper;
    late int growth;
    late LooperState rig;

    setUpAll(() => registerFallbackValue(<FxAddress, List<TrackEffect>>{}));

    setUp(() {
      source = _Source(AssetBundleFxCatalogueSource(TestAssetBundle()));
      looper = _MockLooper();
      growth = 0;
      when(() => looper.allLaneChains()).thenReturn(const {});
      when(() => looper.fxGrowthNs(any())).thenAnswer((_) => growth);
      when(() => looper.fxRoomNs).thenReturn(100);
      rig = const LooperState();
      when(() => looper.state).thenAnswer((_) => rig);
    });

    NewLoopCubit build() => NewLoopCubit(
      catalogue: FxCatalogueRepository(source: source),
      looper: looper,
      inputNames: const {1: 'Vocal mic', 2: 'Guitar'},
    );

    test('starts on Empty tracks, which can start with no template', () {
      final cubit = build();
      addTearDown(cubit.close);

      expect(cubit.state, const NewLoopState());
      expect(cubit.state.canStart, isTrue);
      expect(cubit.state.chosenTemplate, isNull);
    });

    blocTest<NewLoopCubit, NewLoopState>(
      "Ed's setup loads its sounds, then is ready when they fit",
      build: build,
      act: (cubit) => cubit.choose(NewLoopStart.edsSetup),
      expect: () => [
        const NewLoopState(start: NewLoopStart.edsSetup),
        const NewLoopState(
          start: NewLoopStart.edsSetup,
          eds: EdsSetupStatus.loading,
        ),
        isA<NewLoopState>()
            .having((s) => s.eds, 'eds', EdsSetupStatus.ready)
            .having((s) => s.template?.names, 'names', {
              0: 'Guitar',
              1: 'Boom',
              2: 'RC20',
              3: 'Vox',
            }),
      ],
      verify: (cubit) {
        expect(cubit.state.canStart, isTrue);
        expect(cubit.state.chosenTemplate, cubit.state.template);
      },
    );

    blocTest<NewLoopCubit, NewLoopState>(
      'cannot start while loading',
      build: () {
        source.hold = Completer();
        return build();
      },
      act: (cubit) => unawaited(cubit.choose(NewLoopStart.edsSetup)),
      verify: (cubit) {
        expect(cubit.state.eds, EdsSetupStatus.loading);
        expect(cubit.state.canStart, isFalse);
        source.hold!.complete();
      },
    );

    blocTest<NewLoopCubit, NewLoopState>(
      'a missing sound leaves it refused',
      build: () {
        source.missing = true;
        return build();
      },
      act: (cubit) => cubit.choose(NewLoopStart.edsSetup),
      verify: (cubit) {
        expect(cubit.state.eds, EdsSetupStatus.missing);
        expect(cubit.state.canStart, isFalse);
        expect(cubit.state.chosenTemplate, isNull);
      },
    );

    blocTest<NewLoopCubit, NewLoopState>(
      'a read that fails leaves it refused, and choosing it again retries',
      build: () {
        source.failFirst = 1;
        return build();
      },
      act: (cubit) async {
        await cubit.choose(NewLoopStart.edsSetup);
        expect(cubit.state.eds, EdsSetupStatus.missing);
        await cubit.choose(NewLoopStart.edsSetup);
      },
      verify: (cubit) {
        expect(source.listings, 2);
        expect(cubit.state.eds, EdsSetupStatus.ready);
      },
    );

    blocTest<NewLoopCubit, NewLoopState>(
      'sounds over the budget leave it refused',
      build: () {
        growth = 101;
        return build();
      },
      act: (cubit) => cubit.choose(NewLoopStart.edsSetup),
      verify: (cubit) {
        expect(cubit.state.eds, EdsSetupStatus.overBudget);
        expect(cubit.state.canStart, isFalse);
        expect(cubit.state.chosenTemplate, isNull);
      },
    );

    blocTest<NewLoopCubit, NewLoopState>(
      'going back to Empty tracks can start again, without the template',
      build: () {
        growth = 101;
        return build();
      },
      act: (cubit) async {
        await cubit.choose(NewLoopStart.edsSetup);
        await cubit.choose(NewLoopStart.emptyTracks);
      },
      verify: (cubit) {
        expect(cubit.state.canStart, isTrue);
        expect(cubit.state.chosenTemplate, isNull);
      },
    );

    blocTest<NewLoopCubit, NewLoopState>(
      'choosing it again reads the sounds once and checks the budget again',
      build: build,
      act: (cubit) async {
        await cubit.choose(NewLoopStart.edsSetup);
        await cubit.choose(NewLoopStart.emptyTracks);
        growth = 101;
        await cubit.choose(NewLoopStart.edsSetup);
      },
      verify: (cubit) {
        expect(source.listings, 1);
        expect(cubit.state.eds, EdsSetupStatus.overBudget);
      },
    );

    group('the inputs (SEG-280)', () {
      late int leftOut;

      setUp(() {
        leftOut = -1;
        when(() => looper.isSource(any())).thenAnswer((inv) {
          final input = inv.positionalArguments.first as int;
          return input < rig.status.inputChannels && input != leftOut;
        });
      });

      LooperState interface(int inputs, {InputSetup? setup}) => LooperState(
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          inputChannels: inputs,
        ),
        inputSetup: setup ?? const InputSetup.empty(),
      );

      blocTest<NewLoopCubit, NewLoopState>(
        'starts from the names, and the template records them',
        build: () {
          rig = interface(4);
          return build();
        },
        act: (cubit) => cubit.choose(NewLoopStart.edsSetup),
        verify: (cubit) {
          expect(cubit.state.inputs, hasLength(4));
          expect(cubit.state.chosenTemplate!.trackInputs, {
            0: [2],
            1: [2],
            2: [2, 1],
            3: [1],
          });
        },
      );

      blocTest<NewLoopCubit, NewLoopState>(
        'a choice stays when Ed’s setup is chosen again',
        build: () {
          rig = interface(4);
          return build();
        },
        act: (cubit) async {
          await cubit.choose(NewLoopStart.edsSetup);
          cubit
            ..chooseInput(EdsInput.guitar, (input: 0, paired: false))
            ..chooseInput(EdsInput.mic, (input: 3, paired: false));
          await cubit.choose(NewLoopStart.emptyTracks);
          await cubit.choose(NewLoopStart.edsSetup);
        },
        verify: (cubit) => expect(cubit.state.chosenTemplate!.trackInputs, {
          0: [0],
          1: [0],
          2: [0, 3],
          3: [3],
        }),
      );

      blocTest<NewLoopCubit, NewLoopState>(
        'an input the console leaves out is not offered',
        build: () {
          rig = interface(2);
          leftOut = 1;
          return build();
        },
        act: (cubit) => cubit.choose(NewLoopStart.edsSetup),
        verify: (cubit) =>
            expect(cubit.state.inputs, [(input: 0, paired: false)]),
      );

      blocTest<NewLoopCubit, NewLoopState>(
        'a stereo pair whose other side the interface lacks is not offered',
        build: () {
          rig = interface(3, setup: InputSetup(pairs: const {0: 0, 2: 0}));
          return build();
        },
        act: (cubit) => cubit.choose(NewLoopStart.edsSetup),
        verify: (cubit) =>
            expect(cubit.state.inputs, [(input: 0, paired: true)]),
      );

      blocTest<NewLoopCubit, NewLoopState>(
        'with no interface the tracks keep their inputs, and it can start',
        build: build,
        act: (cubit) => cubit.choose(NewLoopStart.edsSetup),
        verify: (cubit) {
          expect(cubit.state.edsInputs, isNull);
          expect(cubit.state.canStart, isTrue);
          expect(cubit.state.chosenTemplate!.trackInputs, isEmpty);
        },
      );
    });

    group('Keep your effects, tempo and pedal setup', () {
      blocTest<NewLoopCubit, NewLoopState>(
        'is on until turned off',
        build: build,
        act: (cubit) => cubit.keepSetup(keep: false),
        expect: () => [const NewLoopState(keepSetup: false)],
      );

      blocTest<NewLoopCubit, NewLoopState>(
        "turned off, Ed's setup over the budget can start: the live effects "
        'it was checked against go',
        build: () {
          growth = 101;
          return build();
        },
        act: (cubit) async {
          await cubit.choose(NewLoopStart.edsSetup);
          cubit.keepSetup(keep: false);
        },
        verify: (cubit) {
          expect(cubit.state.eds, EdsSetupStatus.overBudget);
          expect(cubit.state.edsForStart, EdsSetupStatus.ready);
          expect(cubit.state.canStart, isTrue);
          expect(cubit.state.chosenTemplate, isNotNull);
        },
      );
    });
  });
}
