import 'dart:async';
import 'dart:typed_data';

import 'package:bloc/bloc.dart';
import 'package:companion/pedals/board/board_cable.dart';
import 'package:companion/sounds/cubit/switches.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'sounds_state.dart';

/// What sets a control of the board of a spot to a value. Null where the spot
/// does not have that control.
typedef _CommandAt = Command? Function(BoardPlace spot, double value);

/// The pedals of the inputs, the tracks and the outputs: which board shows, and
/// what the player turns on it.
class SoundsCubit extends Cubit<SoundsState> {
  new({required this._console}) : super(const SoundsState()) {
    _hear(_hearing, _console.watchValue<RigInfo>(StateKeys.rig), _hearTracks);
    _hear(_hearing, _console.inputs, _hearInputs);
    _hear(
      _hearing,
      _console.watchValue<RoutingInfo>(StateKeys.routing),
      _hearOutputs,
    );
    _hear(
      _hearing,
      _console.watchValue<SharedBoardsInfo>(StateKeys.sharedBoards),
      (shared) => _shared = shared,
    );
    _hear(
      _hearing,
      _console.watchValue<TransportInfo>(StateKeys.transport),
      (transport) => _isPlaying = transport?.playing ?? false,
    );
    _hear(
      _hearing,
      _console.watchValue<ShelfInfo>(StateKeys.shelf),
      (shelf) => _shelf = shelf,
    );
    _hear(
      _hearing,
      _console.watchValue<ListenInfo>(StateKeys.listen),
      (listen) => _listen = listen,
    );
    // Each change of the player is another step to undo.
    _hear(_hearing, _console.undoDepth, (_) => _done = null);
    // Read as a whole when it shows, but for the session of the moves.
    _hear(
      _hearing,
      _console.clock.changes,
      (_) => _session = _console.clock.epoch,
    );
    _show();
  }

  final ConsoleRepository _console;
  final List<StreamSubscription<void>> _hearing = [];
  final List<StreamSubscription<void>> _hearingTracks = [];
  final List<StreamSubscription<void>> _hearingInputs = [];
  final List<StreamSubscription<void>> _hearingOutputs = [];
  final List<StreamSubscription<void>> _hearingBoard = [];

  /// The fingers on the page's controls, each by what it turns.
  final Map<Object, ControlHold> _holds = {};

  late final Switches _switches = Switches(console: _console);

  /// What there is, in order. One is null until the console says it.
  Map<int, InputInfo?> _inputs = {};
  Map<int, TrackInfo?> _tracks = {};
  List<OutputInfo> _outputs = const [];
  Map<int, OutputMixInfo?> _outputMixes = {};
  SharedBoardsInfo? _shared;
  late ({String boot, int revision})? _session = _console.clock.epoch;
  BoardPlace? _spot;

  /// Whether the player chose [_spot]. Until then it is the first there is,
  /// and the console says the inputs after the tracks.
  bool _isPicked = false;
  BoardInfo? _board;

  /// The moves that the console did not answer yet, in order.
  final List<MovePedal> _moves = [];

  /// The swaps whose new pedal is not on the board yet.
  final List<SwapPedal> _swaps = [];
  Map<String, String> _swapped = const {};
  SoundsDone? _done;
  KnobsInfo? _knobs;
  int? _pickedInput;
  bool _isPlaying = false;
  ShelfInfo? _shelf;
  ListenInfo? _listen;

  void _hear<T>(
    List<StreamSubscription<void>> among,
    Stream<T> stream,
    void Function(T value) keep,
  ) => among.add(
    stream.listen((value) {
      keep(value);
      _show();
    }),
  );

  static void _stop(List<StreamSubscription<void>> hearing) {
    for (final heard in hearing) {
      unawaited(heard.cancel());
    }
    hearing.clear();
  }

  void _hearTracks(RigInfo? rig) {
    final count = rig?.trackCount ?? 0;
    if (count == _tracks.length) return;
    _stop(_hearingTracks);
    _tracks = {for (var channel = 0; channel < count; channel++) channel: null};
    for (final channel in _tracks.keys) {
      _hear(
        _hearingTracks,
        _console.watchValue<TrackInfo>(StateKeys.track(channel)),
        (track) => _tracks[channel] = track,
      );
    }
  }

  void _hearInputs(List<int> ids) {
    _stop(_hearingInputs);
    _inputs = {for (final id in ids) id: _inputs[id]};
    for (final id in ids) {
      _hear(
        _hearingInputs,
        _console.watchValue<InputInfo>(StateKeys.input(id)),
        (input) => _inputs[id] = input,
      );
    }
  }

  void _hearOutputs(RoutingInfo? routing) {
    _stop(_hearingOutputs);
    _outputs = routing?.outputs ?? const [];
    _outputMixes = {
      for (final OutputInfo(:id) in _outputs) id: _outputMixes[id],
    };
    for (final id in _outputMixes.keys) {
      _hear(
        _hearingOutputs,
        _console.watchValue<OutputMixInfo>(StateKeys.output(id)),
        (mix) => _outputMixes[id] = mix,
      );
    }
  }

  void _show() {
    if (isClosed) return;
    final inputs = _known(_inputs);
    final tracks = _known(_tracks);
    final isGone = switch (_spot) {
      // Nothing is gone before the console says what there is.
      null => false,
      _ when _tracks.isEmpty => false,
      BoardPlace(stage: BoardStage.input, :final index) => !_inputs.containsKey(
        index,
      ),
      BoardPlace(stage: BoardStage.track, :final index) => !_tracks.containsKey(
        index,
      ),
      // The console says these after the tracks.
      BoardPlace(:final text) =>
        _shared != null && !_shared!.looks.containsKey(text),
    };
    // What is unplugged takes its board along.
    if (isGone) _isPicked = false;
    if (!_isPicked) {
      final first = switch ((
        inputs.keys.firstOrNull,
        tracks.keys.firstOrNull,
      )) {
        (final int input, _) => BoardPlace.input(input),
        (_, final int track) => BoardPlace.track(track),
        _ => null,
      };
      if (first != _spot) _open(first);
    }
    final channel = switch (_spot) {
      BoardPlace(stage: BoardStage.track, :final index) => index,
      _ => null,
    };
    final clock = _console.clock;
    emit(
      SoundsState(
        inputs: inputs,
        tracks: tracks,
        outputs: {
          for (final OutputInfo(:id, :name) in _outputs)
            if (_outputMixes[id] case final mix?)
              id: BoardOutput(name: name, mix: mix),
        },
        shared: _shared,
        session: _session,
        spot: _spot,
        board: _moves.fold(_board, _moved),
        knobs: _knobs,
        pickedInput: _pickedInput,
        isPlaying: _isPlaying,
        loop: channel == null ? null : clock.track(channel),
        picture: channel == null ? null : clock.picture(channel),
        shelf: _shelf,
        listen: _listen,
        swapped: _swapped,
        done: _done,
      ),
    );
  }

  /// [board] as it is once [move] is done, or as it is when it cannot be.
  static BoardInfo? _moved(BoardInfo? board, MovePedal move) {
    final MovePedal(:chain, :slot, :to, :index) = move;
    final pedal = board.pedals
        .where((pedal) => pedal.slot == slot && pedal.chain == chain)
        .firstOrNull;
    if (board == null ||
        pedal == null ||
        !board.runs.any((run) => run.chains.contains(to))) {
      return board;
    }
    return BoardInfo(
      sound: board.sound,
      runs: [
        for (final BoardRun(:input, :chains, :pedals) in board.runs)
          BoardRun(
            input: input,
            chains: chains,
            pedals: [
              // Its pedals are in the order of its chains.
              for (final each in chains)
                ...[
                  for (final other in pedals)
                    if (other.chain == each && other != pedal) other,
                ].withAt(each == to ? index : null, pedal.on(to)),
            ],
          ),
      ],
    );
  }

  static Map<int, T> _known<T extends Object>(Map<int, T?> all) => {
    for (final MapEntry(:key, :value) in all.entries) key: ?value,
  };

  void _open(BoardPlace? spot) {
    _releaseAll();
    _stop(_hearingBoard);
    _spot = spot;
    _pickedInput = null;
    _swaps.clear();
    _swapped = const {};
    _board = null;
    _knobs = null;
    _console.showBoard(spot?.text);
    if (spot == null) return;
    // What is known of it shows at once.
    _board = _console.value<BoardInfo>(StateKeys.board(spot.text));
    _knobs = _console.value<KnobsInfo>(StateKeys.knobs(spot.text));
    _hear(
      _hearingBoard,
      _console.watchValue<BoardInfo>(StateKeys.board(spot.text)),
      _hearBoard,
    );
    _hear(
      _hearingBoard,
      _console.watchValue<KnobsInfo>(StateKeys.knobs(spot.text)),
      (knobs) => _knobs = knobs,
    );
  }

  void _hearBoard(BoardInfo? board) {
    final before = {for (final pedal in _board.pedals) pedal.slot};
    final now = {for (final pedal in board.pedals) pedal.slot};
    // One that is back stands for itself.
    _swapped = {
      for (final MapEntry(key: old, value: slot) in _swapped.entries)
        if (!now.contains(old)) old: slot,
    };
    for (final swap in [..._swaps]) {
      final SwapPedal(:chain, :slot) = swap;
      if (now.contains(slot)) continue;
      final pedal = board.pedals
          .where((pedal) => pedal.chain == chain)
          .where((pedal) => !before.contains(pedal.slot))
          .firstOrNull;
      if (pedal == null) continue;
      _swaps.remove(swap);
      _swapped = {..._swapped, slot: pedal.slot};
    }
    _board = board;
  }

  /// Shows the board of [spot].
  void choose(BoardPlace spot) {
    _isPicked = true;
    if (spot == _spot) return;
    _open(spot);
    _show();
  }

  /// Shows the cable of [input], of a track that several record to.
  void chooseInput(int input) {
    _pickedInput = input;
    _show();
  }

  /// The finger turns the level of the chosen one to a linear [gain].
  void turnLevel(double gain) => _turn(_levelOf, from: state.gain, to: gain);

  /// The finger leaves the level.
  void releaseLevel() => _release(_levelOf);

  static Command? _levelOf(BoardPlace spot, double gain) =>
      switch (spot.stage) {
        BoardStage.input => SetInputLevel(input: spot.index, gain: gain),
        BoardStage.track ||
        BoardStage.loop => SetTrackLevel(channel: spot.index, gain: gain),
        BoardStage.output => SetOutputLevel(output: spot.index, gain: gain),
        BoardStage.allTracks => null,
      };

  /// The finger moves the chosen one to [pan].
  void turnPan(double pan) => _turn(_panOf, from: state.pan, to: pan);

  /// The finger leaves the pan.
  void releasePan() => _release(_panOf);

  static Command? _panOf(BoardPlace spot, double pan) => switch (spot.stage) {
    BoardStage.input => SetInputPan(input: spot.index, pan: pan),
    BoardStage.track ||
    BoardStage.loop => SetTrackPan(channel: spot.index, pan: pan),
    BoardStage.output => SetOutputPan(output: spot.index, pan: pan),
    BoardStage.allTracks => null,
  };

  /// The finger turns [control] of [pedal] to [setting].
  void turnKnob(PedalInfo pedal, PedalControl control, double setting) => _turn(
    _knobOf(pedal, control),
    from: state.settingsOf(pedal)?.values[control.index]?.setting,
    to: setting,
  );

  /// The finger leaves [control] of [pedal].
  void releaseKnob(PedalInfo pedal, PedalControl control) =>
      _release(_knobOf(pedal, control));

  static _CommandAt _knobOf(PedalInfo pedal, PedalControl control) =>
      (_, setting) => SetKnob(
        chain: pedal.chain,
        slot: pedal.slot,
        index: control.index,
        setting: setting,
      );

  void _turn(_CommandAt command, {required double? from, required double to}) {
    final spot = _spot;
    // The console did not say how it stands yet.
    if (spot == null || from == null) return;
    if ((command(spot, to), command(spot, from)) case (
      final turned?,
      final back?,
    )) {
      (_holds[turned.control] ??= _console.hold(back: back)).turn(turned);
    }
  }

  void _release(_CommandAt command) {
    if (_spot case final spot?) {
      final hold = _holds.remove(command(spot, 0)?.control);
      if (hold != null) unawaited(hold.release());
    }
  }

  void _releaseAll() {
    final holds = _holds.values.toList();
    _holds.clear();
    for (final hold in holds) {
      unawaited(hold.release());
    }
  }

  /// Switches [pedal] on or off.
  void switchPedal(PedalInfo pedal) {
    final settings = _knobs?.pedals[pedal.slot];
    if (settings == null) return;
    unawaited(
      _console.send(
        SetPedalOn(chain: pedal.chain, slot: pedal.slot, on: !settings.on),
      ),
    );
  }

  /// Puts a new pedal at the end of the board: on the cable that all inputs of
  /// a track share, when it has several. [look] is that of its choice.
  void addPedal(String look) {
    final end = state.cable.end;
    if (end == null) return;
    unawaited(
      _console.send(AddPedal(chain: end.chain, index: end.index, look: look)),
    );
  }

  /// Takes [pedal] off the board.
  void removePedal(PedalInfo pedal) => unawaited(
    _console.send(RemovePedal(chain: pedal.chain, slot: pedal.slot)),
  );

  /// Puts a new pedal where [pedal] is, and on its footswitches. [look] is that
  /// of its choice.
  Future<void> swapPedal(PedalInfo pedal, String look) async {
    final swap = SwapPedal(chain: pedal.chain, slot: pedal.slot, look: look);
    _swaps.add(swap);
    final answer = await _console.send(swap);
    if (answer.status != ResultStatus.ok) _swaps.remove(swap);
  }

  /// Puts a copy of [pedal], set as it is, at the end of the board of [to].
  Future<void> copyPedal(PedalInfo pedal, BoardPlace to) => _do(
    CopyPedal(chain: pedal.chain, slot: pedal.slot, to: to.text),
    (canUndo) => PedalCopied(pedal: pedal.name, to: to, canUndo: canUndo),
  );

  /// Puts every control of [pedal] back to how it comes.
  Future<void> resetPedal(PedalInfo pedal) => _do(
    ResetPedal(chain: pedal.chain, slot: pedal.slot),
    (canUndo) => PedalReset(canUndo: canUndo),
  );

  Future<void> _do(
    Command command,
    SoundsDone Function(bool canUndo) doneOf,
  ) async {
    final answer = await _console.send(command);
    if (answer.status != ResultStatus.ok) return;
    _done = doneOf(answer.undo != null);
    _show();
  }

  /// Takes the last change back.
  void undo() => unawaited(_console.undo());

  /// Lets the time of [pedal] follow the beat, or run free and as long as it is
  /// now.
  void setOnBeat(PedalInfo pedal, {required bool onBeat}) => unawaited(
    _console.send(
      SetPedalOnBeat(chain: pedal.chain, slot: pedal.slot, onBeat: onBeat),
    ),
  );

  /// Moves [pedal] along the cable that shows, so that [to] of its other pedals
  /// stand before it. It is there at once, until the console answers.
  Future<void> movePedal(PedalInfo pedal, int to) async {
    final cable = state.cable;
    // It can be in another chain by now.
    final PedalInfo(:slot, :chain) = cable.pedals.firstWhere(
      (other) => other.slot == pedal.slot,
      orElse: () => pedal,
    );
    final place = cable.placeOf(pedal, to);
    if (place == null) return;
    final move = MovePedal(
      chain: chain,
      slot: slot,
      to: place.chain,
      index: place.index,
    );
    _moves.add(move);
    _show();
    await _console.send(move);
    // What the console made of it came before its answer.
    _moves.remove(move);
    _show();
  }

  /// Puts the pedals of the ready sound with the id [sound] in place of all on
  /// the board, or none when it is null.
  void loadSound(String? sound) {
    final spot = _spot;
    if (spot == null) return;
    unawaited(_console.send(LoadSound(spot: spot.text, sound: sound)));
  }

  /// Saves what the board plays under [name], over the saved sound [replacing]
  /// when that has it.
  Future<void> saveSound(String name, {SoundInfo? replacing}) async {
    final spot = _spot;
    if (spot == null) return;
    await _do(
      SaveSound(spot: spot.text, name: name, replacing: replacing?.id),
      // A replaced one keeps its name.
      (canUndo) => SoundSaved(name: replacing?.name ?? name, canUndo: canUndo),
    );
  }

  /// Calls the saved sound with the id [sound], which the board has, [name].
  /// The one with the id [replacing], which has that name, goes.
  void renameSound(String sound, String name, {String? replacing}) {
    final spot = _spot;
    if (spot == null) return;
    unawaited(
      _console.send(
        RenameSound(
          spot: spot.text,
          sound: sound,
          name: name,
          replacing: replacing,
        ),
      ),
    );
  }

  /// Deletes the saved [sound]. The board keeps its pedals.
  Future<void> deleteSound(SoundInfo sound) => _do(
    DeleteSound(sound.id),
    (canUndo) => SoundDeleted(name: sound.name, canUndo: canUndo),
  );

  /// Switches every pedal of the board off, or on again when none is on.
  void switchEffects() {
    final spot = _spot;
    if (spot == null) return;
    unawaited(
      _console.send(SetEffectsOn(spot: spot.text, on: state.areEffectsOff)),
    );
  }

  /// Silences the chosen one, or lets it be heard again.
  void switchMute() {
    switch (_spot) {
      case BoardPlace(stage: BoardStage.input, :final index):
        unawaited(
          _switches.turn(
            (muted) => SetInputMute(input: index, muted: muted),
            now: _inputs[index]?.muted,
          ),
        );
      case BoardPlace(stage: BoardStage.track, :final index):
        unawaited(_console.switchTrackMute(index));
      case BoardPlace(stage: BoardStage.output, :final index):
        unawaited(
          _switches.turn(
            (muted) => SetOutputMute(output: index, muted: muted),
            now: _outputMixes[index]?.muted,
          ),
        );
      case BoardPlace(stage: BoardStage.allTracks) || null:
        return;
    }
  }

  /// Lets both sides of the chosen output play the same when [mono], or each
  /// its own.
  void setMono({required bool mono}) {
    if (_spot case BoardPlace(stage: BoardStage.output, :final index)) {
      unawaited(
        _switches.turn(
          (mono) => SetOutputMono(output: index, mono: mono),
          now: _outputMixes[index]?.mono,
          to: mono,
        ),
      );
    }
  }

  /// Lets the chosen track play alone, or with the others again.
  void switchSolo() {
    if (_spot case BoardPlace(stage: BoardStage.track, :final index)) {
      unawaited(
        _switches.turn(
          (solo) => SetTrackSolo(channel: index, solo: solo),
          now: state.isSolo,
        ),
      );
    }
  }

  /// Lets [input] record to the track [channel], or no longer.
  void switchRecords({required int input, required int channel}) {
    // A track that records says no, and the player reads why.
    unawaited(
      _switches.turn(
        (on) => SetInputRecords(input: input, channel: channel, on: on),
        now: _tracks[channel]?.inputs.contains(input),
      ),
    );
  }

  @override
  Future<void> close() async {
    _releaseAll();
    [
      _hearing,
      _hearingTracks,
      _hearingInputs,
      _hearingOutputs,
      _hearingBoard,
    ].forEach(_stop);
    await super.close();
  }
}

extension on List<PedalInfo> {
  /// These with [pedal] at [index], or as they are when that is null.
  List<PedalInfo> withAt(int? index, PedalInfo pedal) =>
      index == null ? this : [...take(index), pedal, ...skip(index)];
}

extension on PedalInfo {
  /// This pedal in [chain].
  PedalInfo on(String chain) => PedalInfo(
    slot: slot,
    chain: chain,
    look: look,
    name: name,
    plugin: plugin,
    controls: controls,
  );
}
