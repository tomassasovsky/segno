import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';

/// How loud everything is now. It changes many times a second, so it is not
/// part of the state that draws the board.
class LevelsCubit extends Cubit<LiveLevels> {
  new({required ConsoleRepository console})
    : super(const LiveLevels(tracks: [], inputs: {})) {
    _hearing = console.levels.listen(emit);
  }

  late final StreamSubscription<void> _hearing;

  @override
  Future<void> close() async {
    await _hearing.cancel();
    await super.close();
  }
}
