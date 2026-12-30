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
      _console.watchValue<TakesInfo>(StateKeys.takes).listen((_) => _settle()),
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

  /// What the repository gets now. It gets one take at a time and forgets the
  /// one before, so this does not.
  TakeDownload? _current;

  /// The takes whose tracks are to come and are not here yet: the one that
  /// comes now, and those that wait. The last one is the next.
  final List<String> _wanted = [];

  /// What could not come, by take, until the take is begun again or the console
  /// comes back.
  final Map<String, TakeDownload> _failed = {};

  /// Gets every track of a take in place of what comes now, which goes on after
  /// it. The console has to be there.
  Future<void> getTracks(String takeId) async {
    final access = _console.access;
    final item = _told?.where((item) => item.id == takeId).firstOrNull;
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
    if (takeId == _comingTracks) return await _takes.stopDownload();
    _settle();
  }

  List<TakeItem>? get _told =>
      _console.value<TakesInfo>(StateKeys.takes)?.items;

  /// The take whose tracks the repository gets, or null.
  String? get _comingTracks =>
      _current?.files == TakeFiles.everyTrack ? _current!.takeId : null;

  static bool _isOver(TakeDownload? download) =>
      download == null ||
      download.halt == DownloadHalt.space ||
      download.halt == DownloadHalt.gone;

  void _heard(TakeDownload? download) {
    _retry?.cancel();
    if (download?.halt == DownloadHalt.console && _isOnline) {
      _retry = Timer(_again, _resume);
    }
    final before = _comingTracks;
    _current = download;
    if (download == null) {
      // Its tracks are here, or somebody stopped them.
      _wanted.remove(before);
      return _settle(
        finished: before != null && _whole.contains(before) ? before : null,
      );
    }
    final TakeDownload(:takeId, :files, :halt) = download;
    _failed.remove(takeId);
    if (_isOver(download)) {
      // Nor is it tried again now: two without room would take turns forever.
      if (files == TakeFiles.everyTrack || halt == DownloadHalt.gone) {
        _wanted.remove(takeId);
      }
      // Edit says itself what it cannot get for a track.
      if (files != null) _failed[takeId] = download;
    } else if (files == TakeFiles.everyTrack) {
      _wanted
        ..remove(takeId)
        ..add(takeId);
    }
    _settle();
  }

  void _linked(ConsoleState console) {
    final wasOnline = _isOnline;
    _isOnline = console.link == ConsoleLinkStatus.online;
    if (!_isOnline || wasOnline) return;
    // There may be room by now, and whoever asks for one that was gone hears
    // it again.
    _wanted.insertAll(0, [
      for (final TakeDownload(:takeId, :files, :halt) in _failed.values)
        if (files == TakeFiles.everyTrack && halt == DownloadHalt.space) takeId,
    ]);
    _failed.clear();
    switch (_current?.halt) {
      case DownloadHalt.console || DownloadHalt.space:
        _resume();
      case DownloadHalt.gone:
        unawaited(_takes.stopDownload());
      // It goes on by itself, or there is none.
      case DownloadHalt.recording || null:
        _settle();
    }
  }

  void _resume() {
    _retry?.cancel();
    if (_console.access case final access? when _isOnline) {
      unawaited(_takes.resume(access));
    }
  }

  /// Says how things are, and begins with the next take when nothing comes.
  void _settle({String? finished}) {
    if (_told case final told?) {
      // One that the console deleted never comes.
      final ids = {for (final item in told) item.id};
      _wanted.removeWhere((id) => !ids.contains(id));
    }
    final next = [
      for (final id in _wanted)
        if (id != _comingTracks) id,
    ];
    emit(
      DownloadState(
        download: _current,
        next: next,
        finished: finished,
        failed: Map.of(_failed),
      ),
    );
    if (_isOver(_current) && next.isNotEmpty) unawaited(getTracks(next.last));
  }

  @override
  Future<void> close() async {
    _retry?.cancel();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
