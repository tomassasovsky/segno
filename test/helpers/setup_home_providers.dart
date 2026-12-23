import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/appliance/cubit/display_brightness_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:wifi_client/wifi_client.dart';
import 'package:wifi_repository/wifi_repository.dart';

class _MockConsoleFactsCubit extends MockCubit<ConsoleFactsState>
    implements ConsoleFactsCubit;

class _MockDisplayBrightnessCubit extends MockCubit<DisplayBrightnessState>
    implements DisplayBrightnessCubit;

class _MockFxPresetsCubit extends MockCubit<List<FxUserPreset>>
    implements FxPresetsCubit;

class _MockRecordTimingCubit extends MockCubit<RecordTimingState>
    implements RecordTimingCubit;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockPedalCubit extends MockCubit<PedalState> implements PedalCubit;

class _MockUpdateCubit extends MockCubit<UpdateState> implements UpdateCubit;

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockAppearanceCubit extends MockCubit<AppearanceSettings>
    implements AppearanceCubit;

/// A `MaterialApp.builder` that mounts, above the navigator, what the Setup
/// home's tiles read, for a stage test that opens Setup without the app's
/// providers. Each is a quiet mock in its first state, and the radio the
/// home's Network tile reads is unsupported. A test's own [FxPresetsCubit]
/// above the app is kept, so the stage's My sounds is the one it saved to.
Widget setupHomeBuilder(BuildContext context, Widget? child) {
  final facts = _MockConsoleFactsCubit();
  whenListen(
    facts,
    const Stream<ConsoleFactsState>.empty(),
    initialState: const ConsoleFactsState(
      supported: false,
      canDeleteCaptures: false,
    ),
  );
  when(facts.load).thenAnswer((_) async {});
  final brightness = _MockDisplayBrightnessCubit();
  whenListen(
    brightness,
    const Stream<DisplayBrightnessState>.empty(),
    initialState: const DisplayBrightnessState(),
  );
  final presets = _MockFxPresetsCubit();
  whenListen(
    presets,
    const Stream<List<FxUserPreset>>.empty(),
    initialState: const <FxUserPreset>[],
  );
  final timing = _MockRecordTimingCubit();
  whenListen(
    timing,
    const Stream<RecordTimingState>.empty(),
    initialState: const RecordTimingState(),
  );
  final looper = _MockLooperBloc();
  whenListen(
    looper,
    const Stream<LooperState>.empty(),
    initialState: const LooperState(),
  );
  final pedal = _MockPedalCubit();
  whenListen(
    pedal,
    const Stream<PedalState>.empty(),
    initialState: const PedalState(),
  );
  final update = _MockUpdateCubit();
  whenListen(
    update,
    const Stream<UpdateState>.empty(),
    initialState: const UpdateState(),
  );
  final session = _MockSessionCubit();
  whenListen(
    session,
    const Stream<SessionState>.empty(),
    initialState: const SessionState(),
  );
  when(session.refreshSessions).thenAnswer((_) async {});
  final appearance = _MockAppearanceCubit();
  whenListen(
    appearance,
    const Stream<AppearanceSettings>.empty(),
    initialState: const AppearanceSettings(),
  );
  return RepositoryProvider.value(
    value: const WifiRepository(client: UnsupportedWifiClient()),
    child: MultiBlocProvider(
      providers: [
        BlocProvider<ConsoleFactsCubit>.value(value: facts),
        BlocProvider<DisplayBrightnessCubit>.value(value: brightness),
        BlocProvider<FxPresetsCubit>.value(
          value: context.read<FxPresetsCubit?>() ?? presets,
        ),
        BlocProvider<RecordTimingCubit>.value(value: timing),
        BlocProvider<LooperBloc>.value(value: looper),
        BlocProvider<PedalCubit>.value(value: pedal),
        BlocProvider<UpdateCubit>.value(value: update),
        BlocProvider<SessionCubit>.value(value: session),
        BlocProvider<AppearanceCubit>.value(value: appearance),
      ],
      child: child!,
    ),
  );
}
