import 'dart:async';

import 'package:looper_repository/looper_repository.dart';

/// How long a command's answer waits for the rig to show what it did, so
/// the state goes out before the answer.
const Duration _showTime = Duration(milliseconds: 500);

/// Whether the rig of [looper] shows [done] in time.
Future<bool> rigShows(
  LooperRepository looper,
  bool Function(LooperState state) done,
) async {
  final shown = Completer<bool>();
  final states = looper.looperState.listen((state) {
    if (!shown.isCompleted && done(state)) shown.complete(true);
  });
  final timer = Timer(_showTime, () {
    if (!shown.isCompleted) shown.complete(false);
  });
  try {
    return await shown.future;
  } finally {
    timer.cancel();
    await states.cancel();
  }
}
