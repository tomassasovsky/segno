import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'outputs_state.dart';

/// What plays in which output of the console.
class OutputsCubit extends Cubit<OutputsState> {
  new({required this._console}) : super(const OutputsState()) {
    _routes = _console.watchValue<RoutingInfo>(StateKeys.routing).listen((_) {
      _hearSources();
      _show();
    });
    _hearSources();
    _show();
  }

  final ConsoleRepository _console;
  late final StreamSubscription<void> _routes;

  /// The values of the inputs and the tracks, by their keys.
  final Map<String, StreamSubscription<void>> _values = {};

  RoutingInfo? get _routing => _console.value(StateKeys.routing);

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
        );
      case PlaySource():
        return OutputSource(source: source, plays: plays);
    }
  }

  /// Lets [source] play in [output], or no longer.
  void switchPlays(PlaySource source, OutputInfo output) {
    final plays = _routing?.plays[source.text];
    if (plays == null) return;
    final on = plays.contains(output.id);
    SetPlaysIn to({required bool on}) =>
        SetPlaysIn(source: source.text, output: output.id, on: on);
    unawaited(
      _console.edit(
        to(on: !on),
        back: to(on: on),
      ),
    );
  }

  @override
  Future<void> close() async {
    await Future.wait([
      _routes.cancel(),
      for (final heard in _values.values) heard.cancel(),
    ]);
    await super.close();
  }
}
