import 'dart:convert';

import 'package:audio_values/audio_values.dart';
import 'package:crypto/crypto.dart';

/// The pedals of one lane of a track, to make it again with.
class RemakeLane {
  /// Creates a [RemakeLane].
  const new({required this.lane, required this.effects, this.isClean = false});

  /// The number of the lane.
  final int lane;

  /// Its pedals, in their order, as they stand when the take begins.
  final List<EffectSnapshot> effects;

  /// Whether to play its clean recording, where the take has the sound of its
  /// pedals recorded as well.
  final bool isClean;
}

/// A switch or a setting of a pedal that changes in the take.
class RemakeMove {
  /// The pedal goes [on] or off.
  const new switched({
    required this.frame,
    required this.lane,
    required this.slot,
    required bool on,
  }) : param = null,
       value = on ? 1 : 0;

  /// The setting [param] of the pedal goes to [value], from 0 to 1.
  const new set({
    required this.frame,
    required this.lane,
    required this.slot,
    required int this.param,
    required this.value,
  });

  /// When, in frames from the start of the take.
  final int frame;

  /// The lane whose pedal it is, or null for one of the whole track or of an
  /// input.
  final int? lane;

  /// Which pedal of the lane or the track it is.
  final int slot;

  /// Which setting it is, or null for the switch.
  final int? param;

  /// Where it goes. A switch is on at 1.
  final num value;
}

/// What it takes to make a track of a take again with other pedals (SEG-349).
class TrackRemake {
  /// Creates a [TrackRemake].
  new({
    required int this.channel,
    this.isUnmuted = false,
    this.isCentred = false,
    this.lanes = const [],
    this.effects = const [],
    this.moves = const [],
  }) : input = null;

  /// Creates the [TrackRemake] of an input, which was recorded live. It has no
  /// lanes: [effects] and [moves] are of its own pedals.
  new live({
    required int this.input,
    this.effects = const [],
    this.moves = const [],
  }) : channel = null,
       isUnmuted = false,
       isCentred = false,
       lanes = const [];

  /// Another number whenever the engine makes another sound out of the same
  /// pedals: what somebody kept of the old one is not taken for the new.
  static const _render = 2;

  /// The looper track, or null for an input.
  final int? channel;

  /// The input, or null for a looper track.
  final int? input;

  /// Whether to leave out the mutes of the track, and the solo of others.
  final bool isUnmuted;

  /// Whether to leave out the pans of its lanes, for who places it anew: a
  /// track that was at one side has nothing on the other.
  final bool isCentred;

  /// Its lanes that have pedals.
  final List<RemakeLane> lanes;

  /// The pedals of the whole track or the input, in their order, as they stand
  /// when the take begins.
  final List<EffectSnapshot> effects;

  /// What changes after that. Those of one frame are in their order.
  final List<RemakeMove> moves;

  /// The name of the sound: the same for everything that sounds the same.
  late final String name = sha256
      .convert(utf8.encode('$_render $spec'))
      .toString()
      .substring(0, 32);

  /// It all as `EnginePerformanceCapture.remakeBegin` reads it.
  late final String spec = jsonEncode({
    if (input != null) ...{
      'input': input,
      'effects': _heard(effects),
    } else ...{
      'channel': channel,
      'unmuted': isUnmuted,
      'centred': isCentred,
      'lanes': [
        for (final RemakeLane(:lane, :isClean, :effects) in lanes)
          {'lane': lane, 'clean': isClean, 'effects': _heard(effects)},
      ],
      'track': {'effects': _heard(effects)},
    },
    'moves': [
      for (final (_, move)
          in moves.indexed.toList()
            // Those of one frame stay in their order.
            ..sort(
              (a, b) => switch (a.$2.frame.compareTo(b.$2.frame)) {
                0 => a.$1.compareTo(b.$1),
                final order => order,
              },
            ))
        [move.frame, move.lane ?? -1, move.slot, move.param ?? -1, move.value],
    ],
  });

  /// What is heard of [effects]. What a pedal is called makes no other sound.
  static List<Map<String, Object?>> _heard(List<EffectSnapshot> effects) => [
    for (final effect in effects)
      if (effect.toJson() case final entry)
        {
          for (final key in const [
            'type',
            'enabled',
            'params',
            'placement',
            'channels',
            'rackPath',
          ])
            key: ?entry[key],
          if (entry['rack'] case {'id': final Object id}) 'rack': {'id': id},
        },
  ];
}
