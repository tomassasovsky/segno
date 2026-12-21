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

  /// Restores the saved choices. A read that fails is reported through
  /// [addError], leaves the choices as they are, and can be tried again.
  Future<void> load() => _loadFuture ??= _restore();

  /// Counts resets, so a read that was out across one does not put back
  /// what the reset cleared.
  int _resets = 0;

  Future<void> _restore() async {
    final before = state;
    final resets = _resets;
    final AppearanceSettings saved;
    try {
      saved = await _settings.loadAppearance();
    } on Object catch (error, stackTrace) {
      _loadFuture = null;
      addError(error, stackTrace);
      return;
    }
    if (isClosed) return;
    // A reset while the read was out wrote every choice; what it read is
    // older than that.
    if (resets != _resets) return;
    // A choice made while the read was out wins over what was stored.
    emit(_keepChanges(saved, before: before, after: state));
  }

  /// Makes [value] the choices and saves the ones that changed, so a choice
  /// made before [load] finishes, or after it failed, never writes defaults
  /// over the stored others.
  Future<void> choose(AppearanceSettings value) async {
    if (value == state) return;
    final previous = state;
    emit(value);
    await _settings.saveAppearance(value, previous: previous);
  }

  /// Puts every choice back to the board's default and saves them all.
  Future<void> reset() async {
    _resets++;
    emit(const AppearanceSettings());
    await _settings.saveAppearance(const AppearanceSettings());
  }
}

/// [saved] with every choice that moved from [before] to [after] taken from
/// [after].
AppearanceSettings _keepChanges(
  AppearanceSettings saved, {
  required AppearanceSettings before,
  required AppearanceSettings after,
}) => saved.copyWith(
  trackView: after.trackView != before.trackView ? after.trackView : null,
  overdubColour: after.overdubColour != before.overdubColour
      ? after.overdubColour
      : null,
  textSize: after.textSize != before.textSize ? after.textSize : null,
  pedalStrip: after.pedalStrip != before.pedalStrip ? after.pedalStrip : null,
  mixerMode: after.mixerMode != before.mixerMode ? after.mixerMode : null,
  motion: after.motion != before.motion ? after.motion : null,
  setupOpensAs: after.setupOpensAs != before.setupOpensAs
      ? after.setupOpensAs
      : null,
  pedalColours: after.pedalColours != before.pedalColours
      ? after.pedalColours
      : null,
  footModeColours: after.footModeColours != before.footModeColours
      ? after.footModeColours
      : null,
);
