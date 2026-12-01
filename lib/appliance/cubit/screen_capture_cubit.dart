import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:console_services_repository/console_services_repository.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/visualizer/segno_screen.dart';

/// One screen's captures for `segno-capture` (#1555): counts each request
/// the console's services report, so each is a new state the screen answers
/// by rendering a PNG, and writes the PNGs it is handed, one at a time.
class ScreenCaptureCubit extends Cubit<int> {
  /// Follows `repository`'s capture requests for `screen`, which names the
  /// captures.
  new({required this._repository, required this._screen, required this._log})
    : super(0) {
    _requests = _repository.captureRequests.listen((_) => emit(state + 1));
  }

  final ConsoleServicesRepository _repository;
  final SegnoScreen _screen;
  final LogSink _log;
  late final StreamSubscription<void> _requests;
  Future<void> _pending = Future<void>.value();

  /// Writes [png], the screen rendered at [at], after any capture still
  /// being written: a write deletes the screen's leftover `.part` files,
  /// which must not include one still being written. A write that fails is
  /// logged; the next capture writes again.
  void save({required DateTime at, required List<int> png}) {
    _pending = _pending.then((_) => _write(at, png));
  }

  Future<void> _write(DateTime at, List<int> png) async {
    final name = _screen.name;
    try {
      final path = await _repository.saveScreenCapture(
        screen: name,
        at: at,
        png: png,
      );
      _log.info('capture: $name wrote $path');
    } on Object catch (error, stack) {
      _log.error('capture: $name failed', error: error, stack: stack);
    }
  }

  @override
  Future<void> close() async {
    await _requests.cancel();
    return await super.close();
  }
}
