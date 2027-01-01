import 'package:companion_protocol/companion_protocol.dart';

import '../playing/scripted_console.dart';

/// Main and Monitor.
const List<OutputInfo> twoOutputs = [
  OutputInfo(id: 0, name: 'Main', jacks: 'Outputs 1–2'),
  OutputInfo(id: 1, name: 'Monitor', jacks: 'Outputs 3–4'),
];

/// As many as [count], of which the first has a long name and the others none.
List<OutputInfo> manyOutputs(int count) => [
  const OutputInfo(id: 0, name: 'Front of house left', jacks: 'Outputs 1–2'),
  for (var id = 1; id < count; id++)
    OutputInfo(
      id: id,
      name: 'Outputs ${id * 2 + 1}–${id * 2 + 2}',
      jacks: 'Outputs ${id * 2 + 1}–${id * 2 + 2}',
    ),
];

extension Routing on ScriptedConsole {
  /// Everything plays in the first of [outputs], but for what is in [plays].
  void route({
    List<OutputInfo> outputs = twoOutputs,
    Map<String, List<int>> plays = const {},
  }) => say(
    StateKeys.routing,
    RoutingInfo(
      outputs: outputs,
      plays: {
        for (final source in [
          'input:0',
          'input:1',
          for (var channel = 0; channel < 8; channel++) 'track:$channel',
          'backing',
          'click',
        ])
          source: plays[source] ?? const [0],
      },
    ),
  );
}
