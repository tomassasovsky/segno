import 'package:companion_protocol/companion_protocol.dart' as wire;
import 'package:companion_protocol/companion_protocol.dart'
    show BoardPlace, BoardStage, KnobsInfo, LookInfo;
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/board_infos.dart';
import 'package:segno/companion/application/effect_sounds.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';

/// Reads the boards of the inputs, the tracks and the outputs for the companion
/// app, the way the console's own Sound page lays them out.
class EffectBoards {
  /// Creates [EffectBoards] that name their sounds out of [_sounds].
  new({
    required this._looper,
    required this._fxPersistence,
    required this._sounds,
  });

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final EffectSounds _sounds;

  final _looks = <(String?, int), String>{};
  final _shown = <(BoardPlace, AppLocalizations), _Shown>{};

  /// The cables of the board of [spot], or null when the rig has no such
  /// place.
  List<BoardCable>? cablesOf(BoardPlace spot) {
    final BoardPlace(:stage, :index) = spot;
    final state = _looper.lastState;
    final rig = SoundRig.of(state);
    return switch (stage) {
      BoardStage.input
          when [
            ...rig.inputs,
            ...rig.instruments,
          ].any((source) => source.input == index) =>
        [_inputCable(index)],
      BoardStage.track => switch (_trackOf(state, index)) {
        final track? => _trackCables(track),
        null => null,
      },
      BoardStage.allTracks => [_sharedCable(const FxDestination.allTracks())],
      BoardStage.output when index >= 0 && index < rig.buses => [
        _sharedCable(FxDestination.output(index)),
      ],
      // A loop's pedals are on the board of its track.
      BoardStage.input || BoardStage.output || BoardStage.loop => null,
    };
  }

  static Track? _trackOf(LooperState state, int channel) =>
      state.tracks.where((track) => track.channel == channel).firstOrNull;

  BoardCable _inputCable(int input) =>
      (input: input, chains: [_chainOf(FxDestination.liveInput(input))]);

  BoardCable _sharedCable(FxDestination destination) =>
      (input: null, chains: [_chainOf(destination)]);

  List<BoardCable> _trackCables(Track track) {
    final inputs = boardInputs(track);
    final spot = ChainSpot(FxDestination.recordedTrack(track.channel));
    return [
      for (final run in boardRuns(spot, inputs))
        (
          input: inputs.length == 1 ? inputs.single.input : run.input,
          chains: [for (final each in run.chains) _chainOf(each)],
        ),
    ];
  }

  BoardChain _chainOf(FxDestination destination) {
    final address = destination.address!;
    final (:entries, :on) = chainAt(address);
    return BoardChain(
      destination,
      entries,
      on: on && !_looper.fxChainHeld(address),
    );
  }

  /// The pedals of the chain at [address] and its saved switch. It reads what
  /// the repository remembers, never the engine.
  ({List<TrackEffect> entries, bool on}) chainAt(FxAddress address) {
    final FxAddress(:index, :lane) = address;
    final (chain, on) = switch (address.stage) {
      FxStage.input => (
        _looper.monitorEffects(index),
        _looper.monitorChainEnabled(index),
      ),
      FxStage.loop => (
        _looper.laneEffects(index, lane!),
        _looper.laneChainEnabled(index, lane),
      ),
      FxStage.track => (
        _looper.trackEffects(index),
        _looper.trackChainEnabled(index),
      ),
      FxStage.allTracks => (
        _looper.allTracksEffects,
        _looper.allTracksChainEnabled,
      ),
      FxStage.output => (
        _looper.outputEffects(index),
        _looper.outputChainEnabled(index),
      ),
    };
    return (entries: _fxPersistence.withoutTrials(address, chain), on: on);
  }

  /// The boards that several sources run through.
  wire.SharedBoardsInfo sharedBoards() => wire.SharedBoardsInfo({
    for (final spot in [
      const BoardPlace.allTracks(),
      for (var bus = 0; bus < SoundRig.of(_looper.lastState).buses; bus++)
        BoardPlace.output(bus),
    ])
      spot.text: looksOf(spot),
  });

  /// Whether the echoes of each input and track ring out after Stop. One
  /// without pedals has none.
  wire.TrailsInfo trails() {
    final state = _looper.lastState;
    final rig = SoundRig.of(state);
    return wire.TrailsInfo({
      for (final spot in [
        for (final source in [...rig.inputs, ...rig.instruments])
          BoardPlace.input(source.input),
        for (final track in state.tracks) BoardPlace.track(track.channel),
      ])
        if (BoardTrails.of([
              for (final cable in cablesOf(spot) ?? const <BoardCable>[])
                for (final chain in cable.chains) ...chain.entries,
            ])
            case final trails?)
          spot.text: switch (trails) {
            BoardTrails.on => wire.Trails.on,
            BoardTrails.off => wire.Trails.off,
            BoardTrails.mixed => wire.Trails.mixed,
          },
    });
  }

  /// The small pictures of the pedals of [spot]. It is asked for every track
  /// and input at each change, so an input is not looked up first.
  List<LookInfo> looksOf(BoardPlace spot) => [
    for (final cable
        in spot.stage == BoardStage.input
            ? [_inputCable(spot.index)]
            : cablesOf(spot) ?? const <BoardCable>[])
      for (final chain in cable.chains)
        for (final entry in chain.entries)
          LookInfo(
            look: _lookOf(entry),
            on: chain.on && entry.effectiveEnabled,
          ),
  ];

  String _lookOf(TrackEffect entry) =>
      _looks[(entry.module, entry.typeCode)] ??= effectLook(entry);

  /// The pedals of [spot] and how they are set, or null when the rig has no
  /// such place. The same objects come again while nothing changes.
  ({wire.BoardInfo board, KnobsInfo knobs})? boardOf(
    BoardPlace spot,
    AppLocalizations l10n,
  ) {
    final cables = cablesOf(spot);
    if (cables == null) {
      _shown.remove((spot, l10n));
      return null;
    }
    final from = [
      _sounds.version,
      for (final cable in cables) ...[
        cable.input,
        for (final chain in cable.chains) ...[
          chain.destination,
          chain.on,
          ...chain.entries,
        ],
      ],
    ];
    final last = _shown[(spot, l10n)];
    if (last != null && last.isOf(from)) return last.value;
    final value = (
      board: boardInfoOf(
        cables,
        l10n,
        sound: _soundOf(cables),
        lookOf: _lookOf,
      ),
      knobs: knobsInfoOf(cables, l10n),
    );
    _shown[(spot, l10n)] = _Shown(from, value);
    return value;
  }

  wire.BoardSound _soundOf(List<BoardCable> cables) {
    final sound = _sounds.nameOf(_soundHomeOf(cables).entries);
    return wire.BoardSound(
      id: sound.saved?.id ?? sound.preset?.id,
      // One of the ready-made ones ends in a space.
      name: sound.name?.trim(),
      changed: sound.changed,
    );
  }

  /// The chain whose sound names the board: the last one, unless every pedal
  /// is in what a lone input recorded.
  static BoardChain _soundHomeOf(List<BoardCable> cables) {
    final chains = cables.last.chains;
    return cables.length == 1 && chains.last.entries.isEmpty
        ? chains.first
        : chains.last;
  }
}

/// What was shown of a board, and what it was made from.
class _Shown {
  const new(this._from, this.value);

  final List<Object?> _from;
  final ({wire.BoardInfo board, KnobsInfo knobs}) value;

  /// Whether [from] is the same. A pedal that changes is another object, so
  /// none is looked into.
  bool isOf(List<Object?> from) {
    if (from.length != _from.length) return false;
    for (final (i, each) in from.indexed) {
      final other = _from[i];
      if (identical(each, other)) continue;
      if (each is TrackEffect || each != other) return false;
    }
    return true;
  }
}
