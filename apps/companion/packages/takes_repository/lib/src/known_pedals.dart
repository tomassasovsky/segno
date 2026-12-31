import 'package:companion_protocol/companion_protocol.dart';
import 'package:equatable/equatable.dart';

/// What the console said of the pedals of a take.
class KnownPedals extends Equatable {
  /// Creates [KnownPedals].
  const new({this.taken = const {}, this.changed = const {}});

  /// Reads [KnownPedals].
  ///
  /// Throws: a [CompanionFormatException] when [json] is something else.
  factory fromJson(Map<String, Object?> json) => switch (json['changed']) {
    final Map<String, Object?> changed => KnownPedals(
      taken: TakePedalsReply.fromJson(json).tracks,
      changed: {
        for (final MapEntry(key: track, :value) in changed.entries)
          track: ChangedBoard.fromJson(_object(value, track)),
      },
    ),
    _ => throw const CompanionFormatException('changed'),
  };

  static Map<String, Object?> _object(Object? value, String field) =>
      value is Map<String, Object?>
      ? value
      : throw CompanionFormatException(field);

  /// The board of each track as the take has it, by its `BoardPlace.text`.
  final Map<String, TakeBoard> taken;

  /// The last one with other pedals, of each track that has them.
  final Map<String, ChangedBoard> changed;

  /// These as JSON, which [KnownPedals.fromJson] reads.
  Map<String, Object?> toJson() => {
    ...TakePedalsReply(taken).toJson(),
    'changed': {
      for (final MapEntry(key: track, :value) in changed.entries)
        track: value.toJson(),
    },
  };

  @override
  List<Object?> get props => [taken, changed];
}

/// The [board] of a track with the pedals of [ask] in place of its own.
class ChangedBoard extends Equatable {
  /// Creates a [ChangedBoard].
  const new({required this.ask, required this.board});

  /// Reads a [ChangedBoard].
  ///
  /// Throws: a [CompanionFormatException] when [json] is something else.
  factory fromJson(Map<String, Object?> json) => ChangedBoard(
    ask: PedalsAsk.fromJson(KnownPedals._object(json['ask'], 'ask')),
    board: TakeBoard.fromJson(KnownPedals._object(json['board'], 'board')),
  );

  /// What was asked for.
  final PedalsAsk ask;

  /// What the console made of it.
  final TakeBoard board;

  /// This as JSON, which [ChangedBoard.fromJson] reads.
  Map<String, Object?> toJson() => {
    'ask': ask.toJson(),
    'board': board.toJson(),
  };

  @override
  List<Object?> get props => [ask, board];
}
