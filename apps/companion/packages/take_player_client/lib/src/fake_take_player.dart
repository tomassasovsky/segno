import 'dart:async';

import 'package:take_player_client/src/take_player.dart';
import 'package:take_player_client/src/voice_plan.dart';

/// A [TakePlayer] that plays nothing and remembers what it was asked.
class FakeTakePlayer implements TakePlayer {
  /// Creates a [FakeTakePlayer] with files of these [lengths], by path.
  new({this.lengths = const {}});

  /// How long each file plays. It cannot open another one.
  final Map<String, Duration> lengths;

  final StreamController<Duration> _position = StreamController.broadcast(
    sync: true,
  );

  /// The files that are open, by path.
  final Set<String> open = {};

  /// The moments of [endAt] since the last [stopAll].
  final List<Duration> ends = [];

  /// The voices since the last [stopAll], in the order they were planned,
  /// without those that [endAt] took back.
  final List<({PlayerSource source, VoicePlan plan})> voices = [];

  /// How often it was stopped.
  int stops = 0;

  void Function()? _onLost;

  /// Moves the clock to [position].
  void moveTo(Duration position) => _position.add(position);

  @override
  Future<PlayerSource> load(String path) async {
    final length = lengths[path];
    if (length == null) throw TakePlayerException(path);
    open.add(path);
    return PlayerSource(path: path, length: length);
  }

  @override
  void schedule(PlayerSource source, VoicePlan plan) =>
      voices.add((source: source, plan: plan));

  @override
  void endAt(Duration at) {
    ends.add(at);
    voices.removeWhere((voice) => voice.plan.at >= at);
  }

  @override
  Future<void> claim(void Function() onLost) {
    final before = _onLost;
    _onLost = onLost;
    if (before != onLost) before?.call();
    return stopAll();
  }

  @override
  Future<void> stopAll() async {
    voices.clear();
    ends.clear();
    stops++;
  }

  @override
  Future<void> close(PlayerSource source) async {
    open.remove(source.path);
    voices.removeWhere((voice) => voice.source == source);
  }

  @override
  Stream<Duration> get position => _position.stream;
}
