import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

part 'download_state.dart';

/// The downloads that go on whatever page is open. It gives them the console's
/// new access when a link comes back, and goes on with the tracks of a take
/// that another download came before.
class DownloadCubit extends Cubit<DownloadState> {
  new({required this._console, required this._takes})
    : _isOnline = _console.state.link == ConsoleLinkStatus.online,
      super(const DownloadState()) {
    _hearing = [
      // Before the downloads: one that ends has its take here already.
      _takes.local.listen((local) {
        _whole = {
          for (final take in local)
            if (take.folder?.files == TakeFiles.everyTrack) take.id,
        };
      }),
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
  Set<String> _whole = const {};

  /// The takes whose tracks are to come and are not here yet. The repository
  /// gets one take at a time and forgets the one before, so this does not. The
  /// last one is the next.
  final List<String> _wanted = [];

  /// Gets every track of a take in place of what comes now, which goes on after
  /// it. The console has to be there.
  Future<void> getTracks(String takeId) async {
    final access = _console.access;
    final item = _itemOf(takeId);
    if (access == null || item == null || !_isOnline) return;
    await _takes.get(
      takeId,
      access: access,
      files: TakeFiles.everyTrack,
      name: item.name,
      at: item.at,
    );
  }

  /// Does not get the tracks of a take any more. What came stays, for the next
  /// time.
  Future<void> stop(String takeId) async {
    _wanted.remove(takeId);
    if (takeId == _current) return await _takes.stopDownload();
    emit(DownloadState(download: state.download, next: _next, failed: _failed));
  }

  TakeItem? _itemOf(String takeId) => _console
      .value<TakesInfo>(StateKeys.takes)
      ?.items
      .where((item) => item.id == takeId)
      .firstOrNull;

  List<String> get _next => [
    for (final id in _wanted)
      if (id != _current) id,
  ];

  String? _current;
  TakeDownload? _failed;

  void _heard(TakeDownload? download) {
    _retry?.cancel();
    if (download?.halt == DownloadHalt.console && _isOnline) {
      _retry = Timer(_again, _resume);
    }
    final before = state.download;
    final hadTracks = before?.files == TakeFiles.everyTrack;
    _current = download?.takeId;
    if (_failed?.takeId == _current) _failed = null;
    if (download?.files == TakeFiles.everyTrack) {
      _wanted.remove(_current);
      if (download?.halt != DownloadHalt.gone) _wanted.add(_current!);
    } else if (download == null && hadTracks) {
      _wanted.remove(before!.takeId);
    }
    emit(
      DownloadState(
        download: download,
        next: _next,
        finished:
            download == null && hadTracks && _whole.contains(before!.takeId)
            ? before.takeId
            : null,
        failed: _failed,
      ),
    );
    if (download == null ||
        download.halt == DownloadHalt.space ||
        download.halt == DownloadHalt.gone) {
      _goOn();
    }
  }

  void _linked(ConsoleState console) {
    final wasOnline = _isOnline;
    _isOnline = console.link == ConsoleLinkStatus.online;
    if (!_isOnline || wasOnline) return;
    if (state.download == null) return _goOn();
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

  /// Gets the tracks that another download came before, in place of one that
  /// cannot go on.
  void _goOn() {
    if (!_isOnline) return;
    // One that the console deleted meanwhile never comes.
    _wanted.removeWhere((id) => _itemOf(id) == null);
    final takeId = _next.lastOrNull;
    if (takeId == null) return;
    if (state.download case final halted?) {
      _failed = halted;
      // Two that have no room would take turns forever.
      _wanted.remove(halted.takeId);
    }
    unawaited(getTracks(takeId));
  }

  @override
  Future<void> close() async {
    _retry?.cancel();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
