import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:settings_repository/settings_repository.dart';

/// Presents the application-owned fade durations: the live ones, or null
/// while the saved ones need recovery.
class FadeDurationsCubit({required FadeSettings settings})
    extends Cubit<FadeDurations?> {
  /// Borrows [settings]; closing the view never closes the owner.
  this : super(_durationsOf(settings)) {
    _subscription = settings.changes.listen(
      (_) => emit(_durationsOf(_settings)),
    );
  }

  final FadeSettings _settings = settings;
  late final StreamSubscription<void> _subscription;

  static FadeDurations? _durationsOf(FadeSettings settings) =>
      settings.needsRecovery ? null : settings.live;

  /// Counts fade times in [unit] from now on.
  void setUnit(FadeUnit unit) => _edit(() => _settings.setUnit(unit));

  /// Moves [channel]'s fade time by [steps] of the unit in use, within the
  /// range the fade settings keep.
  void step(int channel, int steps) =>
      _edit(() => _settings.step(steps: steps, channel: channel));

  /// Puts [channel]'s fade time back to the time every track starts with.
  void reset(int channel) => _edit(() => _settings.setOverride(channel, null));

  /// Runs [edit], or nothing while the times cannot be changed. Storage
  /// failures already reach the Fade settings notice; this only keeps a
  /// refused edit from escaping as an unhandled error.
  void _edit(Future<void> Function() edit) {
    if (!_settings.editable) return;
    unawaited(
      edit().catchError((Object error, StackTrace stack) {
        if (!isClosed) addError(error, stack);
      }),
    );
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    await super.close();
  }
}
