import 'dart:async';

import 'package:companion/outputs/outputs.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The outputs of the console. Those that [source] plays in are chosen.
class const LoopOutputs({required final PlaySource source, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocBuilder<OutputsCubit, OutputsState>(
    buildWhen: (previous, current) =>
        previous.outputs != current.outputs ||
        previous.find(source) != current.find(source),
    builder: (context, state) => CompanionChoices<OutputInfo>(
      choices: {for (final output in state.outputs) output: output.name},
      chosen: {
        for (final output in state.outputs)
          if (state.find(source)?.plays.contains(output.id) ?? false) output,
      },
      areToggles: true,
      onTap: (output) =>
          unawaited(context.read<OutputsCubit>().switchPlays(source, output)),
    ),
  );
}
