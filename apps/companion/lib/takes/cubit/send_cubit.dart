import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:takes_repository/takes_repository.dart';

part 'send_state.dart';

/// Writes a take, edited or else trimmed and balanced, to files that other apps
/// can read, and hands them over. What is not on this device comes first. It
/// stops when it is closed, and keeps the screen on until then.
class SendCubit extends Cubit<SendState> {
  new({
    required this._takeId,
    required this._name,
    required this._at,
    required this._console,
    required this._takes,
    required this._edits,
    required this._screen,
    this._edit,
  }) : super(const SendState()) {
    _screen.hold(this);
    _hearing = [
      _console.states.listen((_) => _look()),
      if (_edit == null) ...[
        _takes.local.listen(_found),
        _takes.download.listen(_came),
      ],
    ];
    _look();
  }

  final String _takeId;
  final String _name;
  final DateTime? _at;
  final ConsoleRepository _console;
  final TakesRepository _takes;
  final EditRepository _edits;
  final ScreenRepository _screen;

  /// What is sent in place of the take as it was played.
  final TakeEdit? _edit;
  late final List<StreamSubscription<void>> _hearing;
  StreamSubscription<void>? _writing;
  StreamSubscription<void>? _bringing;
  Completer<void>? _brought;

  /// How much of the way the sounds of changed pedals are, when they come
  /// first.
  static const _bringingShare = .5;
  LocalTake? _take;
  bool _isComing = false;
  bool _hasAsked = false;

  /// What the player wants to send.
  void choose(MixdownKind kind) {
    if (!state.isBusy) emit(state._with(kind: kind));
  }

  /// Sends it.
  Future<void> send() async {
    if (state.isBusy) return;
    if (_edit case final edit?) return await _write(() async => edit);
    if (_take case final take? when take.folder != null) {
      return await _write(() => _read(take));
    }
    final access = _console.access;
    if (access == null) return;
    emit(state._with(step: SendStep.fetching));
    await _takes.get(
      _takeId,
      access: access,
      files: TakeFiles.mix,
      name: _name,
      at: _at,
    );
  }

  void _look() {
    if (isClosed) return;
    emit(
      state._with(
        progress: state.progress,
        trouble: state.trouble,
        isWaiting: state.isWaiting,
        isThere: _console.state.link == ConsoleLinkStatus.online,
      ),
    );
  }

  /// How much has to come first.
  Future<void> _ask() async {
    final access = _console.access;
    if (_hasAsked || access == null) return;
    _hasAsked = true;
    final bytes = await _takes.bytesOf(
      _takeId,
      access: access,
      files: TakeFiles.mix,
    );
    if (isClosed || bytes == null || state.isBusy) return;
    emit(state._with(bytes: bytes));
  }

  void _found(List<LocalTake> local) {
    _take = local.where((take) => take.id == _takeId).firstOrNull;
    if (_take case final take? when take.folder != null) {
      if (state.step == SendStep.fetching) {
        unawaited(_write(() => _read(take)));
      }
    } else {
      unawaited(_ask());
    }
  }

  void _came(TakeDownload? download) {
    final wasComing = _isComing;
    _isComing = download?.takeId == _takeId;
    if (state.step != SendStep.fetching) return;
    // Another take came in between, or it does not come at all.
    if (wasComing && !_isComing ||
        _isComing &&
            (download?.halt == DownloadHalt.space ||
                download?.halt == DownloadHalt.gone)) {
      emit(state._with(step: SendStep.choosing));
    }
  }

  /// [take] as it was played, with what the player changed in Takes.
  Future<TakeEdit> _read(LocalTake take) async => _editOf(
    await _edits.read(EditSource(takeId: _takeId, folder: take.folder!.path)),
    take,
  );

  Future<void> _write(Future<TakeEdit> Function() read) async {
    emit(state._with(step: SendStep.writing));
    final String to;
    final TakeEdit edit;
    try {
      edit = await read();
      to = await _takes.sendFolder();
    } on EditSourceException {
      return _fail(SendTrouble.unreadable);
    } on Exception {
      // The folder cannot be made or emptied.
      return _fail(SendTrouble.noRoom);
    }
    if (isClosed) return;
    // Its log says that no track ever played.
    if (edit.tracks.isEmpty) return _fail(SendTrouble.unreadable);
    // Nothing would come out.
    if (!Iterable<int>.generate(edit.tracks.length)
        .any((track) => isHeard(edit, track))) {
      return _fail(SendTrouble.silent);
    }
    final (:whole, :trouble, :share) = await _withSounds(edit);
    if (isClosed) return;
    if (trouble != null) return _fail(trouble);
    _writing = _edits
        .render(
          whole,
          to: to,
          name: _name,
          kind: state.kind,
          // They are only made to be sent.
          replace: true,
        )
        .listen(
          (mixdown) => mixdown.files.isEmpty
              ? emit(
                  state._with(
                    step: SendStep.writing,
                    progress: share + (1 - share) * mixdown.progress,
                  ),
                )
              : unawaited(_share(mixdown.files)),
          onError: (Object error) => _fail(switch (error) {
            EditSourceException() => SendTrouble.unreadable,
            // It was there a moment ago.
            MissingSoundException() => SendTrouble.pedalsFailed,
            _ => SendTrouble.noRoom,
          }),
          cancelOnError: true,
        );
  }

  /// [edit] once the sounds of its changed pedals are here, as far as they are
  /// heard, or why they do not come. Getting them is `share` of the way.
  Future<({TakeEdit whole, SendTrouble? trouble, double share})> _withSounds(
    TakeEdit edit,
  ) async {
    var whole = edit;
    final missing = [
      for (final sound in await _edits.missingSounds(edit))
        if (isHeard(edit, sound.track)) sound,
    ];
    final tracks = {for (final sound in missing) sound.track};
    SendTrouble? trouble;
    for (final (index, track) in tracks.indexed) {
      (whole, trouble) = await _bring(
        whole,
        track,
        onProgress: (part) => (index + part) / tracks.length * _bringingShare,
      );
      if (trouble != null || isClosed) break;
    }
    return (
      whole: whole,
      trouble: trouble,
      share: tracks.isEmpty ? 0.0 : _bringingShare,
    );
  }

  /// Gets the sounds of the pedals of [track] from the console, which is told
  /// them first: it can have forgotten them. [onProgress] says how far all of
  /// it is when so much of these is here.
  Future<(TakeEdit, SendTrouble?)> _bring(
    TakeEdit edit,
    int track, {
    required double Function(double part) onProgress,
  }) async {
    final EditTrack(:place, :pedals) = edit.tracks[track];
    final access = _console.access;
    if (access == null) return (edit, SendTrouble.pedalsNeedConsole);
    final TakeBoard? board;
    try {
      board = await _takes.changePedals(
        _takeId,
        access: access,
        track: place!,
        chains: pedals!.chains.asked,
        // Nobody reads what its controls say.
        language: 'en',
      );
    } on PedalsRefusedException {
      return (edit, SendTrouble.pedalsFailed);
    }
    if (board == null) return (edit, SendTrouble.pedalsNeedConsole);
    final sound = board.sound?.sound;
    final named = edit.nameSound(track, pedals.chains, sound);
    // They are as the take has them.
    if (sound == null) return (named, null);
    final names = [sound.played, if (named.needsUnmuted(track)) sound.unmuted];
    for (final (index, name) in names.indexed) {
      if (isClosed) break;
      final step = await _fetch(
        access,
        place: place,
        name: name,
        onProgress: (part) => onProgress((index + part) / names.length),
      );
      final trouble = switch (step) {
        RemadeStep.whole => null,
        RemadeStep.noRoomHere => SendTrouble.noRoom,
        RemadeStep.noRoomOnConsole => SendTrouble.pedalsConsoleSpace,
        RemadeStep.unknown || RemadeStep.failed => SendTrouble.pedalsFailed,
        _ => SendTrouble.pedalsNeedConsole,
      };
      if (trouble != null) return (named, trouble);
    }
    return (named, null);
  }

  /// Gets the sound [name] of the track at [place], and says how it ended.
  Future<RemadeStep?> _fetch(
    ConsoleAccess access, {
    required String place,
    required String name,
    required double Function(double part) onProgress,
  }) async {
    final fetch = _takes.fetchRemade(
      _takeId,
      access: access,
      track: place,
      name: name,
      frame: 0,
    );
    RemadeStep? last;
    final done = _brought = Completer<void>();
    _bringing = fetch.progress.listen((progress) {
      final RemadeProgress(:step, :here, :total) = progress;
      last = step;
      emit(
        state._with(
          step: SendStep.writing,
          progress: onProgress(total == 0 ? 0 : here / total),
          isWaiting: step == RemadeStep.recording,
        ),
      );
    }, onDone: done.complete);
    await done.future;
    return last;
  }

  /// What came out of the console, as long as nobody wants it another way: the
  /// tracks do not have everything that is in there.
  TakeEdit _editOf(EditTake files, LocalTake take) {
    final trim = switch (take.trim) {
      TakeStretch(:final from, :final to) => (from: from, to: to),
      null => null,
    };
    final hasTracks = take.folder?.files == TakeFiles.everyTrack;
    return hasTracks &&
            (state.kind == MixdownKind.everyTrack || !take.balance.isAsPlayed)
        ? asPlayed(
            files,
            trim: trim,
            trackGains: take.balance.tracks,
            inputGains: take.balance.inputs,
          )
        : mixOf(files, trim: trim);
  }

  Future<void> _share(List<String> files) async {
    emit(state._with(step: SendStep.sharing));
    try {
      await _takes.share(files);
    } on ShareException {
      return _fail(SendTrouble.noMenu);
    }
    if (!isClosed) emit(state._with(step: SendStep.done));
  }

  void _fail(SendTrouble trouble) {
    if (!isClosed) {
      emit(state._with(step: SendStep.choosing, trouble: trouble));
    }
  }

  @override
  Future<void> close() async {
    _screen.release(this);
    final isFetching = state.step == SendStep.fetching;
    await Future.wait([
      for (final heard in _hearing) heard.cancel(),
      ?_bringing?.cancel(),
      // What is half written goes away.
      ?_writing?.cancel(),
      // Nobody waits for it any more.
      if (isFetching && _isComing) _takes.stopDownload(),
    ]);
    // A sound that was stopped does not say so.
    if (_brought case final brought? when !brought.isCompleted) {
      brought.complete();
    }
    await super.close();
  }
}
