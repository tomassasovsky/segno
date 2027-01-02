import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// What the board alone does not say: that an input is not heard live, or
/// which of the inputs of a track has the cable that shows and where the
/// others join it. Nothing on most boards.
class const BoardNote({super.key}) extends StatelessWidget {
  static String? _words(SoundsState state, AppLocalizations l10n) {
    final joining = state.joining;
    if (joining.isNotEmpty) {
      final names = joining.join(', ');
      return switch (state.cable.joined) {
        final pedal? => l10n.soundsJoinBefore(
          joining.length,
          names,
          pedal.name,
        ),
        null => l10n.soundsJoinAtSpeaker(joining.length, names),
      };
    }
    return switch (state.input) {
      InputInfo(heard: InputHeard.off, :final name) => l10n.soundsNotHeard(
        name,
      ),
      InputInfo(heard: InputHeard.auto, :final name) =>
        l10n.soundsHeardWhileRecording(name),
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BlocBuilder<SoundsCubit, SoundsState>(
      buildWhen: (previous, current) =>
          _words(previous, l10n) != _words(current, l10n) ||
          previous.shownInput != current.shownInput ||
          !listEquals(previous.cable.inputs, current.cable.inputs) ||
          !mapEquals(previous.inputs, current.inputs),
      builder: (context, state) {
        final words = _words(state, l10n);
        final shown = state.shownInput;
        // An input that is gone has no name to say, but its cable stays.
        final hasChoice = shown != null && state.cable.inputs.length > 1;
        if (words == null && !hasChoice) return const SizedBox.shrink();
        return Padding(
          padding: EdgeInsets.symmetric(vertical: context.scale(4)),
          child: Wrap(
            spacing: context.scale(14),
            runSpacing: context.scale(6),
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (hasChoice)
                Semantics(
                  container: true,
                  explicitChildNodes: true,
                  label: l10n.soundsWhoseCable,
                  child: CompanionSegmented<int>(
                    segments: {
                      for (final input in state.cable.inputs)
                        input: state.inputs[input]?.name ?? '${input + 1}',
                    },
                    selected: shown,
                    onSelected: context.read<SoundsCubit>().chooseInput,
                  ),
                ),
              if (words != null)
                Text(
                  words,
                  style: context.type.small.copyWith(color: context.colors.sub),
                ),
            ],
          ),
        );
      },
    );
  }
}
