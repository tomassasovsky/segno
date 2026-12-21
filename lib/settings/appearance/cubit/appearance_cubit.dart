import 'package:bloc/bloc.dart';
import 'package:settings_repository/settings_repository.dart';

/// The Setup › Appearance choices (SEG-229): how the track columns draw their
/// loops, the overdub colour, whether the stage moves, and the display
/// choices later parts read. The board's defaults until [load] restores the
/// saved ones.
class AppearanceCubit({required final SettingsRepository _settings})
    extends Cubit<AppearanceSettings> {
  /// Creates an [AppearanceCubit] on the defaults.
  this : super(const AppearanceSettings());

  Future<void>? _loadFuture;

  /// Restores the saved choices.
  Future<void> load() => _loadFuture ??= _restore();

  Future<void> _restore() async {
    final saved = await _settings.loadAppearance();
    if (!isClosed) emit(saved);
  }

  /// Makes [value] the choices and saves them.
  Future<void> choose(AppearanceSettings value) async {
    if (value == state) return;
    emit(value);
    await _settings.saveAppearance(value);
  }

  /// Puts every choice back to the board's default and saves it.
  Future<void> reset() => choose(const AppearanceSettings());
}
