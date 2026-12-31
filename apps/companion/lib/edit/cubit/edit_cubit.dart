import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion/edit/beat/beat_taps.dart';
import 'package:companion/edit/cubit/pedal_sounds.dart';
import 'package:companion/edit/edit_places.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:companion/edit/pedals/edit_pedals.dart';
import 'package:companion/edit/pedals/pedal_changes.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion/pedals/board/board_cable.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

part 'edit_state.dart';

/// Edits one take: each change is a step to take back, is saved at once and is
/// heard at once.
class EditCubit extends Cubit<EditState> {
  new({
    required this._takeId,
    required this._takes,
    required this._edits,
    required this._console,
    required String language,
  }) : super(const EditOpening()) {
    _pedals = PedalSounds(
      takeId: _takeId,
      takes: _takes,
      edits: _edits,
      console: _console,
      language: language,
      onShown: _onShown,
      onAnswered: _onAnswered,
      onPiece: _onPiece,
      onTrouble: _onTrouble,
    );
  }

  final String _takeId;
  final TakesRepository _takes;
  final EditRepository _edits;
  final ConsoleRepository _console;

  late final PedalSounds _pedals;
  StreamSubscription<void>? _local;
  StreamSubscription<void>? _downloads;
  StreamSubscription<void>? _column;

  bool _isOpening = false;

  /// Whether the take has an edit: one was there, or the player made a step.
  bool _isEdited = false;
  bool _isDrawing = false;

  /// The channels whose sound without pedals is on this device.
  Set<int> _dry = const {};
  TakeDownload? _download;

  /// The change that waits for such a sound, and the edit it is of.
  ({TakeEdit edit, int channel, TakeEdit Function(TakeEdit edit) move})?
  _waiting;

  /// Which sound of the pedals of a track its pictures show.
  final Map<EditPictureKey, RemadeSound?> _drawn = {};

  final BeatTaps _taps = BeatTaps();

  /// Where the player was before [look].
  ({TakeEdit edit, EditLayout layout, EditPick? pick, EditScope scope})?
  _before;

  /// Opens the take, now or once its tracks are on this device.
  Future<void> open() async {
    // It has the player from here on.
    await _takes.pause();
    if (isClosed) return;
    _column = _edits.column.listen((column) {
      if (column != null) return _pedals.hear(column);
      _emitReady(
        (ready) => ready.copyWith(isPlaying: false, clicked: () => null),
      );
    });
    _downloads = _takes.download.listen(_onDownload);
    _local = _takes.local.listen(_onTakes);
  }

  void _onTakes(List<LocalTake> takes) {
    final take = takes.where((take) => take.id == _takeId).firstOrNull;
    final folder = take?.folder;
    _dry = folder?.dry ?? const {};
    if (state is EditReady) return _goOn();
    if (_isOpening) return;
    if (folder == null || folder.files != TakeFiles.everyTrack) {
      return emit(const EditUnavailable(EditHindrance.notHere));
    }
    _isOpening = true;
    unawaited(_open(take!, folder));
  }

  Future<void> _open(LocalTake take, TakeFolder folder) async {
    final isWhole = await _takes.isWhole(_takeId);
    if (isClosed) return;
    final told = _console.value<TakesInfo>(StateKeys.takes)?.items;
    final stems = told?.where((item) => item.id == _takeId).firstOrNull?.stems;
    if (!isWhole &&
        stems == StemsStatus.ready &&
        _console.state.link == ConsoleLinkStatus.online) {
      // Takes offers its tracks again, and it opens once they are here.
      _isOpening = false;
      return await _takes.lacksTracks(_takeId);
    }
    final isOnlyHere =
        told != null && (stems == null || stems == StemsStatus.none);
    final source = EditSource(takeId: take.id, folder: folder.path);
    TakeEdit? edit;
    EditNotice? notice;
    try {
      edit = await _edits.open(source);
      _isEdited = edit != null;
    } on EditDocumentException {
      notice = EditNotice(EditNoticeKind.unread);
    }
    try {
      // Without what is missing it would be saved so for good, while the
      // console may still have it.
      if (edit == null && (isWhole || isOnlyHere)) {
        edit = _begin(take, await _edits.read(source));
      }
    } on EditSourceException {
      // The same as a take without a track.
    }
    if (isClosed) return;
    if (edit == null || edit.tracks.isEmpty) {
      return emit(const EditUnavailable(EditHindrance.broken));
    }
    emit(
      EditReady(name: folder.name, history: EditHistory(edit), notice: notice),
    );
    unawaited(_pedals.open(edit));
    try {
      await _edits.prepare(edit);
    } on EditSourceException {
      // Play says it, to a player who wants to hear it.
    }
    await _draw();
  }

  /// [take] as it was played, with its trim and its balance.
  static TakeEdit _begin(LocalTake take, EditTake files) => asPlayed(
    files,
    trim: switch (take.trim) {
      TakeStretch(:final from, :final to) => files.wholeLoops((
        from: from,
        to: to,
      )),
      null => null,
    },
    trackGains: take.balance.tracks,
    inputGains: take.balance.inputs,
  );

  /// Draws the pictures that are needed and not there, one after the other:
  /// each reads a whole recording.
  Future<void> _draw() async {
    if (_isDrawing) return;
    _isDrawing = true;
    while (!isClosed) {
      final EditReady(:edit, :pictures, :pedals) = state as EditReady;
      bool isDrawn(EditPictureKey key) =>
          pictures.containsKey(key) &&
          // The old sound is heard until all of the new one is here.
          (pedals.coming.containsKey(key.track) ||
              _drawn.containsKey(key) &&
                  _drawn[key] == edit.tracks[key.track].pedals?.sound);
      final key = _picturesOf(edit).where((key) => !isDrawn(key)).firstOrNull;
      if (key == null) break;
      _drawn[key] = edit.tracks[key.track].pedals?.sound;
      EditPicture picture;
      try {
        picture = await _edits.picture(edit, track: key.track, dry: key.dry);
      } on EditSourceException {
        // It is not asked for again.
        picture = const EditPicture(framesPerPeak: 1, peaks: []);
      }
      _emitReady(
        (ready) => ready.copyWith(
          pictures: {...ready.pictures, key: TrackPicture(picture)},
        ),
      );
    }
    _isDrawing = false;
  }

  Iterable<EditPictureKey> _picturesOf(TakeEdit edit) sync* {
    for (var track = 0; track < edit.tracks.length; track++) {
      yield (track: track, dry: false);
    }
    for (final (track, EditTrack(:channel)) in edit.tracks.indexed) {
      if (_dry.contains(channel)) yield (track: track, dry: true);
    }
  }

  void _emitReady(EditReady Function(EditReady ready) change) {
    if (state case final EditReady ready when !isClosed) emit(change(ready));
  }

  // The changes.

  /// Makes one step: what [move] makes of the edit now.
  ///
  /// When that needs the sound of a track that was muted, it is got from the
  /// console first.
  void change(TakeEdit Function(TakeEdit edit) move) {
    release();
    final ready = state;
    if (ready is! EditReady) return;
    final edit = move(ready.edit);
    if (edit == ready.edit) return;
    // What it lacked before is not of this change.
    final track = _lacking(edit).difference(_lacking(ready.edit)).firstOrNull;
    if (track != null) return unawaited(_getDry(ready.edit, track, move));
    _step(ready, ready.history.change(edit));
  }

  /// Shows and plays what a finger makes of the edit with [move], until
  /// [release] makes a step of it.
  void turn(TakeEdit Function(TakeEdit edit) move) {
    _emitReady((ready) => ready.copyWith(held: () => move(ready.edit)));
    _playOn();
    if (state case EditReady(:final held?)) {
      _pedals.follow(held, isHeld: true);
    }
  }

  /// The finger is lifted.
  void release() {
    if (state case EditReady(:final held?, :final history) && final ready
        when !isClosed) {
      _step(ready, history.change(held));
    }
  }

  void undo() {
    release();
    if (state case final EditReady ready) _step(ready, ready.history.undo());
  }

  void redo() {
    release();
    if (state case final EditReady ready) _step(ready, ready.history.redo());
  }

  void _step(EditReady ready, EditHistory history) {
    final named = _pedals.named(history);
    final edit = named.edit;
    emit(
      ready.copyWith(
        history: named,
        held: () => null,
        pick: () => _stillIn(edit, ready.pick, before: ready.edit),
      ),
    );
    _isEdited = true;
    unawaited(_save(edit));
    _playOn();
    _pedals.follow(edit, isHeld: false);
    unawaited(_draw());
  }

  /// What was picked in [before] as it is in [edit], or null when it is not in
  /// there.
  static EditPick? _stillIn(
    TakeEdit edit,
    EditPick? pick, {
    required TakeEdit before,
  }) {
    final columns = edit.columns;
    switch (pick) {
      case SquarePick(:final square, :final bar):
        if (square.column >= columns.length) return null;
        final hasBar =
            bar != null &&
            columns[square.column].cells[square.track].on &&
            bar < edit.barsIn(square);
        return SquarePick(square, bar: hasBar ? bar : null);
      case PartPick(:final column):
        // It can be at another place now.
        final part = before.columns[column].part;
        final from = columns.indexWhere((column) => column.part == part);
        return from < 0 ? null : PartPick(from);
      case TrackPick() || null:
        return pick;
    }
  }

  Future<void> _save(TakeEdit edit) async {
    try {
      await _edits.save(edit);
    } on EditDocumentException {
      _tell(EditNoticeKind.unkept);
    }
  }

  void _tell(EditNoticeKind kind, {int? track}) => _emitReady(
    (ready) => ready.copyWith(
      notice: EditNotice(
        kind,
        track: track == null ? '' : ready.edit.tracks[track].name,
      ),
    ),
  );

  // The pedals.

  /// The player will hear [column] next. New sounds come from there on.
  void hearNext(double column) => _pedals.hear(column);

  /// Shows the pedals of the picked track, or its levels again.
  void togglePedals() {
    release();
    _emitReady((ready) => ready.copyWith(isPedalsOpen: !ready.isPedalsOpen));
  }

  /// Switches the pedal in [slot] of [track] from what it is at [column], for
  /// the whole track.
  void switchPedal(int track, String slot, {required double column}) {
    release();
    if (state case EditReady(:final edit, :final pedals)) {
      final board = pedals.known.boardOf(edit.tracks[track]);
      if (board == null) return;
      final isOn = board.isOnAt(edit.heardFrame(column, track), slot);
      _changePedals(track, (chains) => chains.switched(slot, on: !isOn));
    }
  }

  /// The finger turns the control at [index] of the pedal in [slot].
  void turnKnob(int track, String slot, int index, double setting) =>
      turn(_withPedals(track, (chains) => chains.turned(slot, index, setting)));

  /// Puts a new pedal that looks as [look] at the end of the cable of [track].
  void addPedal(int track, String look) {
    if (_cableOf(track)?.end case final end?) {
      _changePedals(track, (chains) => chains.added(look, end));
    }
  }

  /// Takes the pedal in [slot] off [track].
  void removePedal(int track, String slot) =>
      _changePedals(track, (chains) => chains.without(slot));

  /// Moves [pedal] along the cable of [track], so that [to] of its other pedals
  /// stand before it. [input] is that of the cable that shows.
  void movePedal(int track, PedalInfo pedal, int to, {int? input}) {
    if (_cableOf(track, input: input)?.placeOf(pedal, to) case final place?) {
      _changePedals(track, (chains) => chains.moved(pedal.slot, place));
    }
  }

  /// Gives [track] the pedals back that it was played with.
  void playAsPlayed(int track) => change((edit) => edit.resetPedals(track));

  BoardCable? _cableOf(int track, {int? input}) => switch (state) {
    EditReady(:final edit, :final pedals) => BoardCable(
      board: pedals.known.boardOf(edit.tracks[track])?.board,
      picked: input,
    ),
    _ => null,
  };

  void _changePedals(int track, PedalChains Function(PedalChains chains) to) =>
      change(_withPedals(track, to));

  /// What gives [track] the pedals that [to] makes of those it has. Before the
  /// console said those it changes nothing.
  TakeEdit Function(TakeEdit edit) _withPedals(
    int track,
    PedalChains Function(PedalChains chains) to,
  ) => (edit) {
    final chains = switch (state) {
      EditReady(:final pedals) => pedals.known.chainsOf(edit.tracks[track]),
      _ => null,
    };
    return chains == null ? edit : edit.setPedals(track, to(chains));
  };

  void _onShown(EditPedals pedals) {
    final before = state;
    _emitReady((ready) => ready.copyWith(pedals: pedals));
    if (before is! EditReady) return;
    final done = before.pedals.coming.keys.where(
      (track) => !pedals.coming.containsKey(track),
    );
    if (done.isEmpty) return;
    // Their pictures are of the sound from before.
    _drawn.removeWhere((key, _) => done.contains(key.track));
    unawaited(_draw());
  }

  /// The console said what changed pedals sound like. That is no step.
  void _onAnswered() {
    final ready = state;
    if (ready is! EditReady || isClosed) return;
    final named = _pedals.named(ready.history);
    if (named == ready.history) return;
    emit(ready.copyWith(history: named));
    // An older take gets the sound of its own pedals. That is no edit.
    if (_isEdited) unawaited(_save(named.edit));
    if (ready.held != null) return;
    _playOn();
    _pedals.follow(named.edit, isHeld: false);
    // A sound can be whole here already.
    unawaited(_draw());
  }

  /// More of a new sound is here.
  void _onPiece() {
    _edits
        .piecesChanged()
        .onError<EditSourceException>((_, _) => _tell(EditNoticeKind.noFile))
        .ignore();
  }

  void _onTrouble(RemadeStep why, int track) => _tell(switch (why) {
    RemadeStep.noRoomOnConsole => EditNoticeKind.pedalsConsoleSpace,
    RemadeStep.noRoomHere => EditNoticeKind.drySpace,
    _ => EditNoticeKind.pedalsFailed,
  }, track: track);

  // What was muted in the take.

  /// The tracks of [edit] that sound without their pedals while that sound is
  /// not on this device.
  Set<int> _lacking(TakeEdit edit) => {
    for (final (index, EditTrack(:channel, :lanes)) in edit.tracks.indexed)
      if (channel != null &&
          (!_dry.contains(channel) || lanes.any((lane) => lane.dry == null)) &&
          edit.columns.any((column) {
            final cell = column.cells[index];
            return cell.on && cell.dry;
          }))
        index,
  };

  /// Gets the sound of [track] from the console, and makes [move] then.
  Future<void> _getDry(
    TakeEdit edit,
    int track,
    TakeEdit Function(TakeEdit edit) move,
  ) async {
    final EditTrack(:channel, :lanes) = edit.tracks[track];
    if (lanes.any((lane) => lane.dry == null)) {
      return _tell(EditNoticeKind.dryGone, track: track);
    }
    final access = _console.access;
    if (access == null) {
      return _tell(EditNoticeKind.dryNeedsConsole, track: track);
    }
    // There is one at a time: another change waits, or another take or all of
    // this one comes. One that ended for good is in nobody's way.
    final isBusy = switch (_download) {
      TakeDownload(halt: DownloadHalt.gone || DownloadHalt.space) => false,
      TakeDownload(:final takeId, :final files) =>
        takeId != _takeId || files != null,
      null => false,
    };
    if (_waiting != null || isBusy) {
      return _tell(EditNoticeKind.dryBusy, track: track);
    }
    _waiting = (edit: edit, channel: channel!, move: move);
    _emitReady((ready) => ready.copyWith(fetch: () => DryFetch(track: track)));
    await _takes.getDry(_takeId, access: access, channel: channel);
  }

  void _onDownload(TakeDownload? download) {
    _download = download;
    if (_waiting == null) return;
    // It is over, and nothing came.
    if (download == null) return _giveUp(EditNoticeKind.dryGone);
    final halt = download.halt;
    if (halt == DownloadHalt.gone || halt == DownloadHalt.space) {
      // Nobody else would end it, and it is in the way of others.
      unawaited(_takes.stopDownload());
      return _giveUp(
        halt == DownloadHalt.space
            ? EditNoticeKind.drySpace
            : EditNoticeKind.dryGone,
      );
    }
    _emitReady(
      (ready) => ready.copyWith(
        fetch: () => DryFetch(track: ready.fetch!.track, halt: halt),
      ),
    );
  }

  void _giveUp(EditNoticeKind why) {
    _waiting = null;
    if (state case EditReady(:final fetch?)) _tell(why, track: fetch.track);
    _emitReady((ready) => ready.copyWith(fetch: () => null));
  }

  /// Makes the change that waited, now that its sound may be here.
  void _goOn() {
    final waiting = _waiting;
    if (waiting == null || !_dry.contains(waiting.channel)) return;
    _waiting = null;
    _emitReady((ready) => ready.copyWith(fetch: () => null));
    if (state case EditReady(:final edit)
        when _isLaidOutAs(edit, waiting.edit)) {
      change(waiting.move);
    }
  }

  /// Whether the same columns are at the same places: a square is still the one
  /// it was.
  static bool _isLaidOutAs(TakeEdit edit, TakeEdit other) =>
      edit.columns.length == other.columns.length &&
      edit.columns.indexed.every(
        (entry) => entry.$2.start == other.columns[entry.$1].start,
      );

  // What is picked.

  /// Picks [square], or lets go of it when it is picked. One that is empty
  /// sounds from now on.
  void tapSquare(EditSquare square) {
    release();
    final ready = state;
    if (ready is! EditReady) return;
    final EditReady(:edit, :pick, :scope) = ready;
    final picked = pick is SquarePick ? pick.square : null;
    if (square == picked) return letGo();
    final cell = edit.columns[square.column].cells[square.track];
    if (ready.isBlank(square)) {
      letGo();
      final isBlankAll = Iterable<int>.generate(
        edit.columns.length,
      ).every((column) => ready.isBlank((column: column, track: square.track)));
      return _tell(
        isBlankAll ? EditNoticeKind.nothingPlayed : EditNoticeKind.nothingHere,
        track: square.track,
      );
    }
    _pick(
      ready,
      SquarePick(square),
      scope: picked?.track == square.track ? scope : EditScope.here,
    );
    if (!cell.on) change((edit) => edit.bringIn(square, EditScope.here));
  }

  /// Picks [bar] of the picked square, or lets go of it when it is picked.
  void tapBar(int bar) => _emitReady((ready) {
    final pick = ready.pick;
    if (pick is! SquarePick) return ready;
    return ready.copyWith(
      pick: () => SquarePick(pick.square, bar: pick.bar == bar ? null : bar),
    );
  });

  /// Picks the part that begins at [column], or lets go of it.
  void tapPart(int column) => _toggle(PartPick(column));

  /// Picks the track at [track], or lets go of it.
  void tapTrack(int track) => _toggle(TrackPick(track));

  void _toggle(EditPick pick) {
    if (state case final EditReady ready) {
      _pick(ready, ready.pick == pick ? null : pick);
    }
  }

  void letGo() {
    if (state case final EditReady ready) _pick(ready, null);
  }

  void _pick(EditReady ready, EditPick? pick, {EditScope? scope}) {
    _before = null;
    emit(
      ready.copyWith(
        pick: () => pick,
        scope: scope,
        // They stay open from one track to the next.
        isPedalsOpen: ready.isPedalsOpen && pick is TrackPick,
      ),
    );
    if (ready.isLooping) _playOn();
  }

  /// Shows the take as [layout]. Nothing is picked in the other one.
  void show(EditLayout layout) {
    release();
    if (state case final EditReady ready when ready.layout != layout) {
      _pick(ready.copyWith(layout: layout), null);
    }
  }

  /// Shows the dock with what is to check, or goes back to where the player was
  /// before that.
  void look() {
    release();
    final ready = state;
    if (ready is! EditReady) return;
    final EditReady(:edit, :layout, :pick, :scope) = ready;
    final before = _before;
    if (layout != EditLayout.loops || pick != null) {
      _pick(ready.copyWith(layout: EditLayout.loops), null);
      _before = (edit: edit, layout: layout, pick: pick, scope: scope);
    } else if (before != null) {
      _pick(
        ready.copyWith(layout: before.layout),
        _stillIn(edit, before.pick, before: before.edit),
        scope: before.scope,
      );
    }
  }

  void setScope(EditScope scope) =>
      _emitReady((ready) => ready.copyWith(scope: scope));

  // The beat.

  /// The player taps on a beat. From the fourth one on the loops are read as
  /// the taps say.
  void tapBeat() {
    final beat = _taps.tapAt(_console.clock.now);
    if (beat != null) change((edit) => edit.readAsTapped(beat));
  }

  // The sound.

  /// Plays from the column [from]: at the end it begins again.
  Future<void> play({required double from}) => _play(from);

  /// Plays the column at [column] over and over, with a click on each beat.
  Future<void> playWithClick(int column) =>
      _play(column.toDouble(), clicked: column);

  Future<void> _play(double from, {int? clicked}) async {
    release();
    final before = state;
    if (before is! EditReady) return;
    final ready = before.copyWith(isPlaying: true, clicked: () => clicked);
    final EditReady(:edit, :loop) = ready;
    emit(ready);
    // What was heard last is a frame of the screen before the end: with less
    // than 50 ms left it is over.
    final isOver = edit.length - edit.frameAt(from) < edit.sampleRate ~/ 20;
    try {
      await _edits.play(
        edit,
        fromColumn: isOver ? 0 : from,
        loop: loop,
        click: clicked != null,
      );
    } on EditSourceException {
      _tell(EditNoticeKind.noFile);
      // What played before goes on.
      _emitReady(
        (now) => now.copyWith(
          isPlaying: before.isPlaying,
          clicked: () => before.clicked,
        ),
      );
    }
  }

  Future<void> stop() async {
    // Nothing else says it when the files are still being opened.
    _emitReady(
      (ready) => ready.copyWith(isPlaying: false, clicked: () => null),
    );
    await _edits.stop();
  }

  void toggleLoop() {
    _emitReady((ready) => ready.copyWith(isLooping: !ready.isLooping));
    _playOn();
  }

  /// Goes on with what the edit is now.
  void _playOn() {
    if (state case EditReady(
      isPlaying: true,
      :final edit,
      :final loop,
      :final clicked,
    )) {
      _edits
          .change(edit, loop: loop, click: clicked != null)
          .onError<EditSourceException>((_, _) => _tell(EditNoticeKind.noFile))
          .ignore();
    }
  }

  @override
  Future<void> close() async {
    // A finger that is still down made a change too.
    release();
    unawaited(_pedals.close());
    unawaited(_local?.cancel());
    unawaited(_downloads?.cancel());
    unawaited(_column?.cancel());
    unawaited(_edits.stop());
    await super.close();
  }
}
