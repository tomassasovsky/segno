import 'package:bloc_test/bloc_test.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';

class _MockTracksCubit extends MockCubit<TracksState> implements TracksCubit;

/// The track names as a view reads them: [names], by channel.
TracksCubit mockTracksCubit({List<String> names = const []}) {
  final cubit = _MockTracksCubit();
  whenListen(
    cubit,
    const Stream<TracksState>.empty(),
    initialState: TracksState(names: names),
  );
  return cubit;
}
