import 'package:companion_protocol/companion_protocol.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:takes_repository/takes_repository.dart';

/// The boards of the tracks of an edit, from what the console said of the
/// pedals of its take.
extension TrackBoards on KnownPedals {
  /// The pedals that [track] has: its own, or those of the take. Null while the
  /// console did not say those.
  PedalChains? chainsOf(EditTrack track) =>
      track.pedals?.chains ?? _takenOf(track);

  PedalChains? _takenOf(EditTrack track) => switch (taken[track.place]) {
    TakeBoard(:final board) => board.chains,
    null => null,
  };

  /// Whether the player changed the pedals of [track].
  bool isChanged(EditTrack track) => switch (track.pedals) {
    final pedals? => !pedals.areIn(_takenOf(track) ?? const {}),
    null => false,
  };

  /// The board of [track], or null while the console did not say it.
  ///
  /// Until it answers for a change, that is shown with the texts from before.
  TakeBoard? boardOf(EditTrack track) {
    final own = taken[track.place];
    if (own == null || !isChanged(track)) return own;
    final chains = track.pedals!.chains;
    final last = changed[track.place];
    if (last?.ask == PedalsAsk(chains.asked)) return last!.board;
    return own._with(chains, texts: last?.board ?? own);
  }

  /// These with [board] for [chains] on the track at [place].
  KnownPedals withChanged(String place, PedalChains chains, TakeBoard board) =>
      KnownPedals(
        taken: taken,
        changed: {
          ...changed,
          place: ChangedBoard(ask: PedalsAsk(chains.asked), board: board),
        },
      );
}

/// The pedals of a board as the take has them.
extension BoardChains on BoardInfo {
  PedalChains get chains => {
    for (final run in runs)
      for (final chain in run.chains)
        chain: [
          for (final pedal in run.pedals)
            if (pedal.chain == chain) EditPedal(pedal.slot),
        ],
  };
}

/// What the console is asked for.
extension AskedChains on PedalChains {
  Map<String, List<TakePedal>> get asked => {
    for (final MapEntry(key: chain, value: pedals) in entries)
      chain: [
        for (final EditPedal(:slot, :look, :on, :values) in pedals)
          TakePedal(slot, look: look, on: on, values: values),
      ],
  };
}

/// The names of what a track sounds like, as an edit keeps them.
extension SoundOfNames on RemadeNames {
  RemadeSound get sound => RemadeSound(played: played, unmuted: unmuted);
}

/// How the pedals of a board move during the take.
extension BoardInTime on TakeBoard {
  /// Whether the pedal in [slot] is on at [frame] of the take.
  bool isOnAt(int frame, String slot) => presses
      .lastWhere(
        (press) => press.slot == slot && press.frame <= frame,
        orElse: () => PedalPress(
          frame: 0,
          slot: slot,
          on: knobs.pedals[slot]?.on ?? false,
        ),
      )
      .on;

  /// This board of a take with [chains] in place of its own pedals. What the
  /// controls say is from [texts], the last thing the console said.
  TakeBoard _with(PedalChains chains, {required TakeBoard texts}) {
    final infos = <String, PedalInfo>{
      for (final TakeBoard(:board) in [this, texts])
        for (final run in board.runs)
          for (final pedal in run.pedals) pedal.slot: pedal,
    };
    final pedals = [for (final pedals in chains.values) ...pedals];
    return TakeBoard(
      board: BoardInfo(
        sound: board.sound,
        runs: [
          for (final run in board.runs)
            BoardRun(
              input: run.input,
              chains: run.chains,
              pedals: [
                for (final chain in run.chains)
                  for (final pedal in chains[chain] ?? const <EditPedal>[])
                    _infoOf(pedal, chain, infos[pedal.slot]),
              ],
            ),
        ],
      ),
      knobs: KnobsInfo({
        for (final pedal in pedals)
          pedal.slot: _settingsOf(
            pedal,
            own: knobs.pedals[pedal.slot],
            last: texts.knobs.pedals[pedal.slot],
          ),
      }),
      presses: [
        for (final press in presses)
          if (pedals.any((it) => it.slot == press.slot && it.on == null)) press,
      ],
    );
  }

  static PedalInfo _infoOf(EditPedal pedal, String chain, PedalInfo? known) {
    final EditPedal(:slot, :look) = pedal;
    final info = look == null || look == known?.look ? known : null;
    return PedalInfo(
      slot: slot,
      chain: chain,
      look: look ?? info?.look ?? '',
      // One that was just added gets its own name and its controls in a moment.
      name: info?.name ?? look ?? '',
      plugin: info?.plugin ?? false,
      controls: info?.controls ?? const [],
    );
  }

  static PedalSettings _settingsOf(
    EditPedal pedal, {
    required PedalSettings? own,
    required PedalSettings? last,
  }) {
    final values = (last ?? own)?.values ?? const <int, KnobValue>{};
    return PedalSettings(
      on: pedal.on ?? own?.on ?? true,
      values: {
        ...values,
        for (final MapEntry(key: index, :value) in pedal.values.entries)
          index: KnobValue(value, values[index]?.text ?? ''),
      },
    );
  }
}
