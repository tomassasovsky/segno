import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

part 'download_state.dart';

/// The download that goes on whatever page is open. It gives it the console's
/// new access when a link comes back.
class DownloadCubit extends Cubit<DownloadState> {
  new({required this._console, required this._takes})
    : _isOnline = _console.state.link == ConsoleLinkStatus.online,
      super(const DownloadState()) {
    _hearing = [
      _takes.download.listen(_heard),
      _console.states.listen(_linked),
    ];
  }

  /// A file can fail while the link stays, or after it is back already. It is
  /// tried again this often then.
  static const Duration _again = Duration(seconds: 5);

  final ConsoleRepository _console;
  final TakesRepository _takes;
  late final List<StreamSubscription<void>> _hearing;
  bool _isOnline;
  Timer? _retry;

  /// Gets every track of a take in place of what comes now, to edit it. It
  /// keeps the [name] and the time [at] it has now.
  Future<void> getTracks(
    String takeId, {
    required String name,
    required DateTime? at,
  }) async {
    final access = _console.access;
    if (access == null || !_isOnline) return;
    await _takes.get(
      takeId,
      access: access,
      files: TakeFiles.everyTrack,
      name: name,
      at: at,
    );
  }

  void _heard(TakeDownload? download) {
    _retry?.cancel();
    if (download?.halt == DownloadHalt.console && _isOnline) {
      _retry = Timer(_again, _resume);
    }
    emit(DownloadState(download: download));
  }

  void _linked(ConsoleState console) {
    final wasOnline = _isOnline;
    _isOnline = console.link == ConsoleLinkStatus.online;
    if (!_isOnline || wasOnline) return;
    switch (state.download?.halt) {
      // There may be room by now.
      case DownloadHalt.console || DownloadHalt.space:
        _resume();
      case DownloadHalt.gone:
        unawaited(_takes.stopDownload());
      // It goes on by itself.
      case DownloadHalt.recording || null:
    }
  }

  void _resume() {
    _retry?.cancel();
    if (_console.access case final access? when _isOnline) {
      unawaited(_takes.resume(access));
    }
  }

  @override
  Future<void> close() async {
    _retry?.cancel();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
