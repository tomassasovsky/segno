import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:segno/looper/cubit/playback_options_cubit.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/record_options.dart';
import 'package:segno/looper/model/record_timing.dart';

import 'mock_click_tempo_settings.dart';
import 'mock_decay_playback_settings.dart';
import 'test_fade_settings.dart';

class _Record extends Mock implements RecordSettings {
  new() {
    when(() => state).thenReturn(const RecordOptions());
    when(() => stream).thenAnswer((_) => const Stream.empty());
  }
}

class _Timing extends Mock implements RecordTimingSettings {
  new() {
    when(() => state).thenReturn(const RecordTimingState());
    when(() => stream).thenAnswer((_) => const Stream.empty());
  }
}

/// The owners a Controls row reads its availability from (`TempoCubit`,
/// `PlaybackOptionsCubit`, `RecordOptionsCubit`, `RecordTimingCubit` and
/// `FadeDurationsCubit`), none of them initialized: for a page fixture that
/// shows Controls and does not test those owners.
class ControlOwnersScope extends StatelessWidget {
  /// Provides the owners above [child].
  const new({required this.child, super.key});

  /// What reads the owners.
  final Widget child;

  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    providers: [
      BlocProvider<TempoCubit>(
        create: (_) => TempoCubit(settings: MockClickTempoSettings()),
      ),
      BlocProvider<PlaybackOptionsCubit>(
        create: (_) =>
            PlaybackOptionsCubit(settings: MockDecayPlaybackSettings()),
      ),
      BlocProvider<RecordOptionsCubit>(
        create: (_) => RecordOptionsCubit(settings: _Record()),
      ),
      BlocProvider<RecordTimingCubit>(
        create: (_) => RecordTimingCubit(settings: _Timing()),
      ),
      BlocProvider<FadeDurationsCubit>(
        create: (_) => FadeDurationsCubit(settings: testFadeSettings()),
      ),
    ],
    child: child,
  );
}
