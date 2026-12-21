import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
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

    setUpAll(() => registerFallbackValue(<FxAddress, List<TrackEffect>>{}));

    setUp(() {
      source = _Source(AssetBundleFxCatalogueSource(TestAssetBundle()));
      looper = _MockLooper();
      growth = 0;
      when(() => looper.allLaneChains()).thenReturn(const {});
      when(() => looper.fxGrowthNs(any())).thenAnswer((_) => growth);
      when(() => looper.fxRoomNs).thenReturn(100);
    });

    NewLoopCubit build() => NewLoopCubit(
      catalogue: FxCatalogueRepository(source: source),
      looper: looper,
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
