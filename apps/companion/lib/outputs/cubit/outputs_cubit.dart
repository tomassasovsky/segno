import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'outputs_state.dart';

/// What plays in which output of the console.
class OutputsCubit extends Cubit<OutputsState> {
  new({required this._console}) : super(const OutputsState()) {
    _hearing = [
      _console.watchValue<RoutingInfo>(StateKeys.routing).listen((_) {
        _hearSources();
        _show();
      }),
      _console.watchValue<ListenInfo>(StateKeys.listen).listen((_) => _show()),
    ];
    _hearSources();
    _show();
  }

  final ConsoleRepository _console;
  late final List<StreamSubscription<void>> _hearing;

  /// The values of the inputs and the tracks, by their keys.
  final Map<String, StreamSubscription<void>> _values = {};

  /// What the last tap on each square asked for, until the console answers. A
  /// quick second tap turns that around, not what the console said before.
  final Map<(PlaySource, int), ({int tap, bool on})> _asked = {};

  /// When the last tap asked to monitor through each track, until the console
  /// answers.
  final Map<int, ({int tap, MonitorThrough mode})> _askedThrough = {};
  int _lastTap = 0;

  RoutingInfo? get _routing => _console.value(StateKeys.routing);
  ListenInfo? get _listen => _console.value(StateKeys.listen);

  List<PlaySource> get _sources => [
    for (final source in _routing?.plays.keys ?? const <String>[])
      ?PlaySource.tryParse(source),
  ];

  static String? _keyOf(PlaySource source) => switch (source) {
    PlaySource(kind: .input, :final index!) => StateKeys.input(index),
    PlaySource(kind: .track, :final index!) => StateKeys.track(index),
    _ => null,
  };

  void _hearSources() {
    final keys = {for (final source in _sources) ?_keyOf(source)};
    for (final key in _values.keys.toSet().difference(keys)) {
      unawaited(_values.remove(key)?.cancel());
    }
    for (final key in keys) {
      _values[key] ??= _console
          .watchValue<StateValue>(key)
          .listen((_) => _show());
    }
  }

  // Read as a whole each time: the values of one patch are told one by one,
  // and all of them are there with the first.
  void _show() {
    if (isClosed) return;
    final routing = _routing;
    final sources = _sources;
    final tracks = {
      for (final source in sources)
        if (source case PlaySource(kind: .track, :final index!))
          index: ?_console.value<TrackInfo>(StateKeys.track(index)),
    };
    emit(
      OutputsState(
        outputs: routing?.outputs ?? const [],
        sources: [
          for (final source in sources)
            ?_sourceOf(source, tracks, plays: routing!.plays[source.text]!),
        ],
      ),
    );
  }

  /// Null for an input or a track that the console did not describe yet.
  OutputSource? _sourceOf(
    PlaySource source,
    Map<int, TrackInfo> tracks, {
    required List<int> plays,
  }) {
    switch (source) {
      case PlaySource(kind: .input, :final index!):
        final input = _console.value<InputInfo>(StateKeys.input(index));
        if (input == null) return null;
        return OutputSource(
          source: source,
          plays: plays,
          name: input.name,
          plugged: input.source,
          // A console that says nothing of listening cannot change this.
          heard: _listen == null ? null : input.heard,
          track: [
            for (final MapEntry(key: channel, value: track) in tracks.entries)
              if (track.inputs.contains(index)) channel,
          ].firstOrNull,
        );
      case PlaySource(kind: .track, :final index!):
        final track = tracks[index];
        if (track == null) return null;
        return OutputSource(
          source: source,
          plays: plays,
          name: track.name,
          track: index,
          through: _listen?.tracks.elementAtOrNull(index)?.through,
        );
      case PlaySource():
        return OutputSource(source: source, plays: plays);
    }
  }

  /// Lets [source] play in [output], or no longer.
  Future<void> switchPlays(PlaySource source, OutputInfo output) async {
    final plays = _routing?.plays[source.text];
    if (plays == null) return;
    final square = (source, output.id);
    final on = !(_asked[square]?.on ?? plays.contains(output.id));
    final tap = ++_lastTap;
    _asked[square] = (tap: tap, on: on);
    // The answer to a change carries the way back, and one that changes nothing
    // is no step to undo.
    await _console.send(
      SetPlaysIn(source: source.text, output: output.id, on: on),
    );
    if (_asked[square]?.tap == tap) _asked.remove(square);
  }

  /// Hears the live [input] when [heard] says.
  Future<void> hear(int input, InputHeard heard) async {
    // As in [switchPlays], the answer carries the way back.
    await _console.send(SetInputHeard(input: input, heard: heard));
  }

  /// Sends what the track at [channel] records through its pedals, for the
  /// player to hear, when [mode] says.
  Future<void> monitorThrough(int channel, MonitorThrough mode) async {
    final before =
        _askedThrough[channel]?.mode ??
        _listen?.tracks.elementAtOrNull(channel)?.through;
    if (before == null || before == mode) return;
    final tap = ++_lastTap;
    _askedThrough[channel] = (tap: tap, mode: mode);
    await _console.edit(
      SetMonitorThrough(channel: channel, mode: mode),
      back: SetMonitorThrough(channel: channel, mode: before),
    );
    if (_askedThrough[channel]?.tap == tap) _askedThrough.remove(channel);
  }

  @override
  Future<void> close() async {
    await Future.wait([
      for (final heard in _hearing) heard.cancel(),
      for (final heard in _values.values) heard.cancel(),
    ]);
    await super.close();
  }
}
