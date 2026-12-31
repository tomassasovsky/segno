import 'package:companion_protocol/companion_protocol.dart';
import 'package:equatable/equatable.dart';

/// Where a pedal goes: into a chain, after so many of its other pedals.
typedef PedalPlace = ({String chain, int index});

/// The cable of a [board] that shows. A track that several inputs record to has
/// one for each of them, and they come together on the way to the speaker.
class const BoardCable({
  required final BoardInfo? board,

  /// The input whose cable the player chose, or null.
  final int? picked,
}) extends Equatable {
  /// The inputs that each have a cable on this board. Empty when it has one
  /// cable from end to end.
  List<int> get inputs => switch (board) {
    BoardInfo(:final runs) when runs.length > 1 => [
      for (final run in runs) ?run.input,
    ],
    _ => const [],
  };

  /// The one of [inputs] whose cable shows, or null without any.
  int? get input => inputs.contains(picked) ? picked : inputs.firstOrNull;

  /// The pedals on the cable that shows: those of its input, then those that
  /// all share.
  List<PedalInfo> get pedals => [
    for (final run in board?.runs ?? const <BoardRun>[])
      if (inputs.isEmpty || run.input == null || run.input == input)
        ...run.pedals,
  ];

  /// The pedal where the cables of the other inputs come together with the one
  /// that shows, or null when they do at the speaker.
  PedalInfo? get joined => [
    for (final run in board?.runs ?? const <BoardRun>[])
      if (run.input == null) ...run.pedals,
  ].firstOrNull;

  /// Where a new pedal goes: to the end, on the cable that all inputs share
  /// when there are several. Null without a board.
  PedalPlace? get end => switch (board?.runs.lastOrNull) {
    BoardRun(:final chains, :final pedals) when chains.isNotEmpty => (
      chain: chains.last,
      // The cable can run through the chain of an input first.
      index: pedals.where((pedal) => pedal.chain == chains.last).length,
    ),
    _ => null,
  };

  /// Where [pedal] goes on the cable that shows so that [to] of its other
  /// pedals stand before it, or null when it is there already or gone.
  ///
  /// The cable can run through several chains. As on the console, a pedal stays
  /// in its own while it is beside another one of it.
  PedalPlace? placeOf(PedalInfo pedal, int to) {
    final others = [...pedals];
    final from = others.indexWhere((other) => other.slot == pedal.slot);
    if (from < 0 || from == to) return null;
    final chain = others.removeAt(from).chain;
    final before = to > 0 ? others[to - 1].chain : null;
    final after = to < others.length ? others[to].chain : null;
    final home = before == chain || after == chain
        ? chain
        : after ?? board!.runs.last.chains.last;
    return (
      chain: home,
      index: others.take(to).where((other) => other.chain == home).length,
    );
  }

  @override
  List<Object?> get props => [board, picked];
}
