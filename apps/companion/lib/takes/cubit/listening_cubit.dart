import 'dart:async';
import 'dart:typed_data';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

part 'listening_state.dart';

/// Shows and plays one take. What is not on this device comes first. It stops
/// when it is closed.
class ListeningCubit extends Cubit<ListeningState> {
  new({
    required this._console,
    required this._takes,
    required this._edits,
    required this._takeId,
  }) : super(const ListeningState()) {
    _hearing = [
      _takes.local.listen(_found),
      _takes.download.listen(_came),
      _takes.position.listen(_heard),
      _console.states.listen((_) => _look()),
      _console.watchValue<RigInfo>(StateKeys.rig).listen((_) => _look()),
      _console
          .watchValue<TransportInfo>(StateKeys.transport)
          .listen((_) => _look()),
    ];
    _look();
  }

  /// How long the console is left alone after it gave no picture for no reason
  /// that is known here.
  static const Duration _again = Duration(seconds: 5);

  final ConsoleRepository _console;
  final TakesRepository _takes;
  final EditRepository _edits;

  final String _takeId;

  late final List<StreamSubscription<void>> _hearing;
  bool _isHere = false;
  TakeStretch? _trim;
  TakeDownload? _download;

  // Counts what starts and stops: whoever finds another number was replaced.
  int _run = 0;

  // It stops to go on from somewhere else, or for good.
  bool _isMoving = false;

  // What the console did when the picture was last asked for.
  (PictureWait?,)? _askedDuring;
  bool _isAsking = false;
  Timer? _retry;

  /// Plays the take from [from] in what is heard of it. When it is not here,
  /// it comes first, with the [name] and the time [at] it has now.
  Future<void> listen({
    required String name,
    required DateTime? at,
    Duration from = Duration.zero,
  }) async {
    emit(state._with(position: from, isUnplayable: false));
    if (_isHere) return await _play(from);
    if (state.isAwaited) return;
    final access = _console.access;
    if (access == null || _wait == PictureWait.console) return;
    emit(state._with(isAwaited: true));
    // One that brings every track brings this too.
    final isComing = switch (_download) {
      TakeDownload(:final takeId, :final halt) when takeId == _takeId =>
        halt != DownloadHalt.space && halt != DownloadHalt.gone,
      _ => false,
    };
    if (isComing) return;
    await _takes.get(
      _takeId,
      access: access,
      files: TakeFiles.mix,
      name: name,
      at: at,
    );
  }

  /// Stops playing, or waiting for the take. It goes on from here the next
  /// time.
  Future<void> stop() async {
    final wasAwaited = state.isAwaited;
    await leave();
    if (wasAwaited &&
        _download?.takeId == _takeId &&
        _download?.files == TakeFiles.mix) {
      await _takes.stopDownload();
    }
  }

  /// The player looks at something else: nothing plays any more. What comes to
  /// this device goes on.
  Future<void> leave() async {
    final wasPlaying = state.isPlaying;
    _run++;
    emit(state._with(isPlaying: false, isAwaited: false));
    if (wasPlaying) await _takes.pause();
  }

  Future<void> _play(Duration from) async {
    final run = ++_run;
    final wasPlaying = state.isPlaying;
    emit(state._with(isAwaited: false, isPlaying: true, position: from));
    if (wasPlaying) {
      _isMoving = true;
      await _takes.pause();
      _isMoving = false;
      if (run != _run || isClosed) return;
    }
    await _edits.stop();
    if (run != _run || isClosed) return;
    try {
      await _takes.listen(_takeId, from: from);
    } on TakePlayerException {
      if (run != _run || isClosed) return;
      emit(state._with(isPlaying: false, isUnplayable: true));
    }
  }

  void _found(List<LocalTake> local) {
    final here = local.where((take) => take.id == _takeId).firstOrNull;
    _isHere = here?.folder != null;
    if (here?.trim != _trim) {
      // Where it was stopped is somewhere else now.
      _trim = here?.trim;
      emit(state._with(position: Duration.zero));
    }
    if (_isHere && state.isAwaited) unawaited(_play(state.position));
  }

  void _came(TakeDownload? download) {
    final before = _download;
    _download = download;
    if (!state.isAwaited || before?.takeId != _takeId) return;
    // Another take came in between, or it does not come at all.
    if (download?.takeId != _takeId && !_isHere ||
        download?.halt == DownloadHalt.space ||
        download?.halt == DownloadHalt.gone) {
      emit(state._with(isAwaited: false));
    }
  }

  void _heard(Duration? position) {
    if (!state.isPlaying || _isMoving) return;
    emit(
      position == null
          ? state._with(isPlaying: false, position: Duration.zero)
          : state._with(position: position),
    );
  }

  /// What the console is at that keeps it from giving a picture.
  PictureWait? get _wait {
    if (_console.state.link != ConsoleLinkStatus.online) {
      return PictureWait.console;
    }
    if (_console.value<RigInfo>(StateKeys.rig)?.takeArmed ?? false) {
      return PictureWait.recording;
    }
    if (_console.value<TransportInfo>(StateKeys.transport)?.playing ?? false) {
      return PictureWait.playing;
    }
    return null;
  }

  bool get _hasAll => state.picture != null && (_isHere || state.bytes != null);

  /// Asks for the picture and the size whenever the console is at something
  /// else than when it gave none: it has some of them ready at all times.
  void _look() {
    if (isClosed || _isAsking || _hasAll) return;
    final wait = _wait;
    if (_askedDuring == (wait,)) return;
    _retry?.cancel();
    unawaited(_ask(wait));
  }

  Future<void> _ask(PictureWait? wait) async {
    _askedDuring = (wait,);
    final access = _console.access;
    _isAsking = true;
    if (!_isHere && access != null && wait != PictureWait.console) {
      final bytes = await _takes.bytesOf(
        _takeId,
        access: access,
        files: TakeFiles.mix,
      );
      if (isClosed) return;
      emit(state._with(bytes: bytes));
    }
    // Last: the console may read the whole take for it first.
    if (state.picture == null) {
      final picture = await _takes.peaks(_takeId, access: access);
      if (isClosed) return;
      emit(state._with(picture: picture));
    }
    _isAsking = false;
    if (_hasAll) return;
    final now = _wait;
    emit(state._with(pictureWait: () => now));
    if (now != wait) return _look();
    if (now == null) {
      _retry = Timer(_again, () {
        _askedDuring = null;
        _look();
      });
    }
  }

  @override
  Future<void> close() async {
    _retry?.cancel();
    _run++;
    _isMoving = true;
    if (state.isPlaying) await _takes.pause();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
