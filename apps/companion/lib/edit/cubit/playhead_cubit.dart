import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:edit_repository/edit_repository.dart';

/// Where in the columns the edit plays, or would play from: 2.5 is the middle
/// of the third one. It changes with each frame while it plays, so it is apart
/// from the rest of the page.
class PlayheadCubit extends Cubit<double> {
  new({required EditRepository edits}) : super(0) {
    _column = edits.column.listen((column) {
      // It stays where it was stopped.
      if (column != null) goTo(column);
    });
  }

  late final StreamSubscription<double?> _column;

  FrameRange? _kept;

  /// The frame of the take that it was sent to or that was heard last. Null at
  /// the start of what is kept, wherever that is.
  double? _place;

  void goTo(double column) {
    final kept = _kept;
    _place = kept == null || column == 0
        ? null
        : kept.from + column * (kept.to - kept.from);
    emit(column);
  }

  /// Stays at its place in a take without loops when another stretch of it,
  /// [kept], is its only column. One that was trimmed away and comes back is at
  /// its place again.
  void keepIn(FrameRange kept) {
    if (kept == _kept) return;
    _kept = kept;
    final place = _place;
    if (place == null) return;
    emit(((place - kept.from) / (kept.to - kept.from)).clamp(0.0, 1.0));
  }

  @override
  Future<void> close() async {
    unawaited(_column.cancel());
    await super.close();
  }
}
