import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:takes_repository/takes_repository.dart';

/// How much of a take is still to come, for the player to know before it does.
/// It keeps the screen on until it is closed: a locked phone stops what comes.
class DownloadSheetCubit extends Cubit<DownloadSheetState> {
  new({
    required this._takeId,
    required this._console,
    required this._takes,
    required this._screen,
  }) : super(DownloadSheetState(isOnline: _isOnlineIn(_console.state))) {
    _screen.hold(this);
    _hearing = [
      _console.states.listen((console) {
        final wasOnline = state.isOnline;
        emit(
          DownloadSheetState(
            bytes: state.bytes,
            isOnline: _isOnlineIn(console),
            stems: state.stems,
          ),
        );
        if (!wasOnline) unawaited(_ask());
      }),
      _console.watchValue<TakesInfo>(StateKeys.takes).listen(_told),
    ];
    unawaited(_ask());
  }

  /// How long a console that does not say it is left alone.
  static const Duration _again = Duration(seconds: 5);

  final String _takeId;
  final ConsoleRepository _console;
  final TakesRepository _takes;
  final ScreenRepository _screen;
  late final List<StreamSubscription<void>> _hearing;
  bool _isAsking = false;
  Timer? _retry;

  static bool _isOnlineIn(ConsoleState console) =>
      console.link == ConsoleLinkStatus.online;

  void _told(TakesInfo? info) {
    final stems = info?.items
        .where((item) => item.id == _takeId)
        .firstOrNull
        ?.stems;
    if (stems == null || stems == state.stems) return;
    // Without its tracks, the size was only that of the mix.
    emit(DownloadSheetState(isOnline: state.isOnline, stems: stems));
    unawaited(_ask());
  }

  Future<void> _ask() async {
    final access = _console.access;
    if (access == null ||
        !state.isOnline ||
        state.stems != StemsStatus.ready ||
        _isAsking ||
        state.bytes != null) {
      return;
    }
    _retry?.cancel();
    _isAsking = true;
    final bytes = await _takes.bytesOf(
      _takeId,
      access: access,
      files: TakeFiles.everyTrack,
    );
    _isAsking = false;
    if (isClosed) return;
    if (state.stems != StemsStatus.ready) return;
    emit(
      DownloadSheetState(
        bytes: bytes,
        isOnline: state.isOnline,
        stems: state.stems,
      ),
    );
    if (bytes == null) _retry = Timer(_again, _ask);
  }

  @override
  Future<void> close() async {
    _screen.release(this);
    _retry?.cancel();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}

/// What is known before a download.
class const DownloadSheetState({
  required final bool isOnline,

  /// How much comes, or null until the console said it.
  final int? bytes,

  /// Whether the console has its tracks. They are ready until it says
  /// otherwise.
  final StemsStatus stems = StemsStatus.ready,
}) extends Equatable {
  @override
  List<Object?> get props => [isOnline, bytes, stems];
}
