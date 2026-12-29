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
      if (column != null) emit(column);
    });
  }

  late final StreamSubscription<double?> _column;

  FrameRange? _kept;

  void goTo(double column) => emit(column);

  /// Stays at its place in a take without loops when another stretch of it,
  /// [kept], is its only column.
  void keepIn(FrameRange kept) {
    final before = _kept;
    _kept = kept;
    if (before == null || before == kept) return;
    final place = before.from + state * (before.to - before.from);
    emit(((place - kept.from) / (kept.to - kept.from)).clamp(0.0, 1.0));
  }

  @override
  Future<void> close() async {
    unawaited(_column.cancel());
    await super.close();
  }
}
