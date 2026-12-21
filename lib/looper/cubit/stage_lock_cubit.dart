import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';

/// The stage's touch lock (SEG-228): whether it is on, and whether the hint
/// that says how to unlock is showing.
final class StageLockState extends Equatable {
  /// Creates a [StageLockState].
  const new({this.locked = false, this.hint = false});

  /// Whether the touchscreen is locked.
  final bool locked;

  /// Whether a touch on the locked stage is showing the unlock hint.
  final bool hint;

  @override
  List<Object?> get props => [locked, hint];
}

/// Locks and unlocks the stage's touchscreen.
///
/// While locked the screen ignores every touch but the lock button's
/// one-second hold; the footswitches, the encoder, expression pedals and the
/// keyboard keep working, because none of them reach the stage as a touch.
/// Locking can never lose anything, so it takes one tap. A touch anywhere
/// else on the locked stage shows the hint for [hintTime].
class StageLockCubit() extends Cubit<StageLockState> {
  /// Creates a [StageLockCubit], unlocked.
  this : super(const StageLockState());

  /// How long the unlock hint stays after a touch.
  static const Duration hintTime = Duration(seconds: 2);

  Timer? _hint;

  /// Locks the stage's touchscreen.
  void lock() => emit(const StageLockState(locked: true));

  /// Unlocks the stage's touchscreen, after the lock button's hold.
  void unlock() {
    _hint?.cancel();
    emit(const StageLockState());
  }

  /// A touch on the locked stage: shows the hint, for [hintTime] from now.
  void touched() {
    if (!state.locked) return;
    _hint?.cancel();
    _hint = Timer(hintTime, _hideHint);
    emit(const StageLockState(locked: true, hint: true));
  }

  void _hideHint() {
    if (state.locked) emit(const StageLockState(locked: true));
  }

  @override
  Future<void> close() {
    _hint?.cancel();
    return super.close();
  }
}
