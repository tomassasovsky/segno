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

  void goTo(double column) => emit(column);

  @override
  Future<void> close() async {
    unawaited(_column.cancel());
    await super.close();
  }
}
