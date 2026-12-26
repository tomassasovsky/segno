import 'package:companion_protocol/companion_protocol.dart' as wire;
import 'package:companion_protocol/companion_protocol.dart'
    show BoardPlace, BoardStage, KnobValue, KnobsInfo, LookInfo, PedalSettings;
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_art/pedal_art.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/effect_sounds.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/looper/model/board_control.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';

/// A chain on a board, as it is now.
class BoardChain {
  /// Creates a [BoardChain].
  const new(this.destination, this.entries, {required this.on});

  /// Whose chain it is.
  final FxDestination destination;

  /// Its pedals, without one that the console only tries out.
  final List<TrackEffect> entries;

  /// Whether its switch lets them be heard.
  final bool on;

  /// Its address on the rig. Every chain of a board has one.
  FxAddress get address => destination.address!;

  /// How messages name it.
  String get text => switch (destination) {
    FxDestination(kind: FxDestinationKind.liveInput, :final index) =>
      BoardPlace.input(index).text,
    FxDestination(:final index, part: FxRecordedPart(:final lane)) =>
      BoardPlace.loop(index, lane).text,
    FxDestination(:final index) => BoardPlace.track(index).text,
  };
}

/// A cable of a board: the chains it runs through, and the one input it comes
/// from, or null when several share it.
typedef BoardCable = ({int? input, List<BoardChain> chains});

/// Reads the boards of the tracks and the inputs for the companion app, the
/// way the console's own Sound page lays them out.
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
  /// track or input.
  List<BoardCable>? cablesOf(BoardPlace spot) {
    final state = _looper.lastState;
    if (spot.stage == BoardStage.input) {
      final rig = SoundRig.of(state);
      final there = [
        ...rig.inputs,
        ...rig.instruments,
      ].any((source) => source.input == spot.index);
      return there ? [_inputCable(spot.index)] : null;
    }
    if (spot.stage != BoardStage.track) return null;
    return switch (_trackOf(state, spot.index)) {
      final track? => _trackCables(track),
      null => null,
    };
  }

  static Track? _trackOf(LooperState state, int channel) =>
      state.tracks.where((track) => track.channel == channel).firstOrNull;

  BoardCable _inputCable(int input) =>
      (input: input, chains: [_chainOf(FxDestination.liveInput(input))]);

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
      // They are on no board of the app.
      FxStage.allTracks || FxStage.output => throw ArgumentError.value(address),
    };
    return (entries: _fxPersistence.withoutTrials(address, chain), on: on);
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
  /// such track or input. The same objects come again while nothing changes.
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
      board: _boardOf(cables, l10n),
      knobs: _knobsOf(cables, l10n),
    );
    _shown[(spot, l10n)] = _Shown(from, value);
    return value;
  }

  wire.BoardInfo _boardOf(List<BoardCable> cables, AppLocalizations l10n) {
    final sound = _sounds.nameOf(_soundHomeOf(cables).entries);
    return wire.BoardInfo(
      sound: wire.BoardSound(
        id: sound.saved?.id ?? sound.preset?.id,
        // One of the ready-made ones ends in a space.
        name: sound.name?.trim(),
        changed: sound.changed,
      ),
      runs: [
        for (final (:input, :chains) in cables)
          wire.BoardRun(
            input: input,
            chains: [for (final chain in chains) chain.text],
            pedals: [
              for (final chain in chains)
                for (final entry in chain.entries)
                  if (entry.slotId case final slot?)
                    wire.PedalInfo(
                      slot: slot,
                      chain: chain.text,
                      look: _lookOf(entry),
                      name: fxBlockName(l10n, entry),
                      plugin: entry is PluginEffect,
                      controls: _controlsOf(entry, l10n),
                    ),
            ],
          ),
      ],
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

  List<wire.PedalControl> _controlsOf(
    TrackEffect entry,
    AppLocalizations l10n,
  ) {
    final face = _faceOf(entry);
    return [
      for (final control in boardControls(l10n, entry))
        wire.PedalControl(
          index: control.index,
          label: control.label,
          rest: _rounded(control.resting),
          face: face.contains(control.index),
          choices: control.param.isStepped ? control.choices(l10n) : null,
        ),
    ];
  }

  /// The controls that [entry]'s drawn pedal has as knobs.
  static Set<int> _faceOf(TrackEffect entry) {
    final art = fxEntryArt(entry, live: false);
    final spec = kFxStompSpecs[art?.look];
    if (art == null || spec == null) return const {};
    return {
      for (final i in fxStompKnobs(
        art.look,
        art.controls,
        room: spec.face.maxKnobs,
      ))
        art.controls.params[i],
    };
  }

  static KnobsInfo _knobsOf(List<BoardCable> cables, AppLocalizations l10n) =>
      KnobsInfo({
        for (final cable in cables)
          for (final chain in cable.chains)
            for (final entry in chain.entries)
              ?entry.slotId: PedalSettings(
                on: chain.on && entry.effectiveEnabled,
                values: {
                  for (final control in boardControls(l10n, entry))
                    control.index: KnobValue(
                      _rounded(control.setting),
                      control.text(l10n),
                    ),
                },
              ),
      });

  /// A setting as it is sent: finer than any knob turns, and a third of the
  /// digits.
  static double _rounded(double setting) => (setting * 10000).round() / 10000;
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
