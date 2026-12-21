import 'package:bloc/bloc.dart';
import 'package:settings_repository/settings_repository.dart';

/// Which views the 7" readout swipes through, in what order, and the one it
/// starts on (SEG-237), as Setup › Displays › Readout views sets them.
/// Persisted through [SettingsRepository]; the selected track alone until
/// [load] restores the saved setup.
class ReadoutViewsCubit({required final SettingsRepository _settings})
    extends Cubit<ReadoutViewSetup> {
  /// Creates a [ReadoutViewsCubit].
  this : super(ReadoutViewSetup.defaults);

  Future<void>? _loadFuture;

  /// Whether the player changed the setup, which a slower [load] then
  /// leaves alone.
  var _edited = false;

  /// Restores the saved setup, unless the player changed it first.
  Future<void> load() => _loadFuture ??= _restore();

  Future<void> _restore() async {
    final setup = await _settings.loadReadoutViews();
    if (!isClosed && !_edited) emit(setup);
  }

  /// Turns [view] on or off.
  Future<void> setView(ReadoutViewChoice view, {required bool on}) =>
      _save(state.withView(view, on: on));

  /// Moves the view at [from] to index [to].
  Future<void> move(int from, int to) => _save(state.moved(from, to));

  /// Starts the readout on [view].
  Future<void> startOn(ReadoutViewChoice view) => _save(state.startingOn(view));

  /// Turns following the foot mode [on] or off.
  Future<void> follow({required bool on}) => _save(state.following(on: on));

  Future<void> _save(ReadoutViewSetup next) async {
    if (next == state) return;
    _edited = true;
    emit(next);
    await _settings.saveReadoutViews(next);
  }
}
