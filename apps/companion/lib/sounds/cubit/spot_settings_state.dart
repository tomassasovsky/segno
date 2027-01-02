part of 'spot_settings_cubit.dart';

/// How long a track fades: its own time or that of all tracks, which is the
/// rest.
typedef SpotFade = ({FadeUnit unit, double time, double rest});

/// Each is null for what does not have it, and until the console says it.
class const SpotSettingsState({
  final SpotFade? fade,
  final TrackDirection? direction,
  final Trails? trails,
}) extends Equatable {
  @override
  List<Object?> get props => [fade, direction, trails];
}
