import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/fx/fx_editor_parts.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';

import '../../../helpers/helpers.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockTempoCubit extends MockCubit<TempoState> implements TempoCubit;

void main() {
  group('a time set by note or by time', () {
    const note = Key('fx_choice_delay_time_mode_0');
    const time = Key('fx_choice_delay_time_mode_1');
    const list = Key('fx_choice_delay_time');

    late List<(int, double)> writes;
    late BuiltInEffect effect;

    setUp(() {
      writes = [];
      effect = BuiltInEffect(type: TrackEffectType.modeDelay);
    });

    Future<void> pump(
      WidgetTester tester, {
      TempoState tempo = const TempoState(),
      LooperState looper = const LooperState(),
    }) {
      final bloc = _MockLooperBloc();
      when(() => bloc.state).thenReturn(looper);
      final cubit = _MockTempoCubit();
      when(() => cubit.state).thenReturn(tempo);
      return tester.pumpApp(
        MultiBlocProvider(
          providers: [
            BlocProvider<LooperBloc>.value(value: bloc),
            BlocProvider<TempoCubit>.value(value: cubit),
          ],
          child: Center(
            child: StatefulBuilder(
              builder: (context, setState) => FxEntryParamControl(
                effect: effect,
                index: 0,
                labelKey: 'delay_time',
                width: 250,
                onParam: (param, value) => setState(() {
                  writes.add((param, value));
                  effect = effect.copyWith(
                    params: [...effect.params]..[param] = value,
                  );
                }),
              ),
            ),
          ),
        ),
      );
    }

    double ms() => effect.type.params[10].valueAt(effect.params[10]);

    testWidgets('on Note it shows the note list, and no slider', (
      tester,
    ) async {
      await pump(tester);

      expect(find.byKey(note), findsOneWidget);
      expect(find.byKey(time), findsOneWidget);
      expect(find.byKey(list), findsOneWidget);
      expect(find.byType(LoopSlider), findsNothing);
      expect(find.text('Time'), findsNWidgets(2)); // the name and the button
      expect(find.textContaining('ms'), findsNothing);
    });

    testWidgets("Time takes the note's length at the tempo, written before "
        'the choice, and shows the slider', (tester) async {
      effect = effect.copyWith(params: [...effect.params]..[0] = 9 / 19);
      await pump(tester, tempo: const TempoState(bpm: 100));

      await tester.tap(find.byKey(time));
      await tester.pump();

      expect(writes.map((w) => w.$1), [10, 9]);
      expect(ms(), closeTo(600, .01)); // 1/4 at 100
      expect(find.byType(LoopSlider), findsOneWidget);
      expect(find.byKey(list), findsNothing);
      expect(find.text('600 ms'), findsOneWidget);
    });

    testWidgets("Time takes the length at the playing loop's own tempo", (
      tester,
    ) async {
      effect = effect.copyWith(params: [...effect.params]..[0] = 9 / 19);
      // Four beats in 1.8 s, recorded freely against 120 BPM.
      await pump(
        tester,
        tempo: const TempoState(bpm: 120),
        looper: const LooperState(
          status: EngineStatus(sampleRate: 48000),
          transport: TransportState(
            tempoBpm: 120,
            masterLengthFrames: 86400,
            loopBeats: 4,
            loopBars: 1,
          ),
          tracks: [Track(state: TrackState.playing)],
        ),
      );

      await tester.tap(find.byKey(time));
      await tester.pump();

      expect(ms(), closeTo(450, .01));
    });

    testWidgets('the slider reads its time aloud', (tester) async {
      effect = effect.copyWith(params: [...effect.params]..[9] = 1);
      await pump(tester);

      final slider = tester.widget<LoopSlider>(find.byType(LoopSlider));
      expect(slider.semanticValueBuilder!(1), '1000 ms');
    });

    testWidgets('Time while on Time keeps the time that was set', (
      tester,
    ) async {
      effect = effect.copyWith(
        params: [...effect.params]
          ..[9] = 1
          ..[10] = .25,
      );
      await pump(tester, tempo: const TempoState(bpm: 100));

      await tester.tap(find.byKey(time));
      await tester.pump();

      expect(writes, isEmpty);
    });

    testWidgets('Note finds the note as it was left', (tester) async {
      effect = effect.copyWith(
        params: [...effect.params]
          ..[0] = 12 / 19
          ..[9] = 1,
      );
      await pump(tester);

      await tester.tap(find.byKey(note));
      await tester.pump();

      expect(writes, [(9, 0.0)]);
      expect(find.byKey(list), findsOneWidget);
      expect(find.text('2/4'), findsOneWidget);
    });

    testWidgets('the slider sets the time, and a double tap its default', (
      tester,
    ) async {
      effect = effect.copyWith(
        params: [...effect.params]
          ..[9] = 1
          ..[10] = .25,
      );
      await pump(tester);

      final slider = tester.widget<LoopSlider>(find.byType(LoopSlider));
      slider.onChanged(.5);
      slider.onDoubleTap!();

      expect(writes, [(10, .5), (10, effect.type.params[10].defaultValue)]);
    });

    testWidgets('any other parameter is its own control', (tester) async {
      await tester.pumpApp(
        Center(
          child: FxEntryParamControl(
            effect: effect,
            index: 1,
            labelKey: 'feedback',
            width: 250,
            onParam: (_, _) {},
          ),
        ),
      );

      expect(find.byType(FxBuiltInParamControl), findsOneWidget);
    });
  });
}
