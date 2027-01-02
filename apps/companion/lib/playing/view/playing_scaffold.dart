import 'dart:async';

import 'package:companion/common/device_time.dart';
import 'package:companion/playing/cubit/playing_cubit.dart';
import 'package:companion/playing/cubit/transport_cubit.dart';
import 'package:companion/playing/view/bar_strip.dart';
import 'package:companion/playing/view/playing_header.dart';
import 'package:companion/playing/view/session_question_dialog.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// A page that is played on: Mix, Sounds, Beat, Loop and Words. The song, the
/// tempo and Play are above [child], the same on each.
class const PlayingScaffold({required final Widget child, super.key})
    extends StatelessWidget {
  /// Asks before a session opens. The other tabs keep their pages, and only
  /// the one that shows may ask.
  static Future<void> _ask(
    BuildContext context,
    SessionQuestion question,
  ) async {
    if (!TickerMode.getValuesNotifier(context).value.enabled) return;
    final playing = context.read<PlayingCubit>();
    final yes = await showSessionQuestion(context, question);
    if (yes) {
      playing.openAnyway();
    } else {
      playing.dropQuestion();
    }
  }

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) =>
        TransportCubit(console: context.read<ConsoleRepository>()),
    child: BlocListener<PlayingCubit, PlayingState>(
      listenWhen: (previous, current) =>
          current.question != null && current.question != previous.question,
      listener: (context, state) => unawaited(_ask(context, state.question!)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PlayingHeader(),
          Padding(
            padding: context.isWide
                ? EdgeInsets.fromLTRB(
                    context.scale(28),
                    0,
                    context.scale(28),
                    context.scale(12),
                  )
                : const EdgeInsets.fromLTRB(14, 0, 14, 10),
            child: BlocBuilder<TransportCubit, TransportState>(
              buildWhen: (previous, current) =>
                  previous.bars != current.bars ||
                  previous.loop != current.loop,
              builder: (context, state) => BarStrip(
                bars: state.bars,
                loop: state.loop,
                now: DeviceTime.of(context),
              ),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    ),
  );
}
