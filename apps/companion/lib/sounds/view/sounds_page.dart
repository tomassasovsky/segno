import 'dart:math' as math;

import 'package:companion/app/router/routes.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion/sounds/board/sound_board.dart';
import 'package:companion/sounds/cubit/levels_cubit.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/show_sounds_dialog.dart';
import 'package:companion/sounds/dialogs/sounds_add_pedal_dialog.dart';
import 'package:companion/sounds/dialogs/sounds_knobs_dialog.dart';
import 'package:companion/sounds/view/board_note.dart';
import 'package:companion/sounds/view/sounds_done_listener.dart';
import 'package:companion/sounds/view/sounds_header.dart';
import 'package:companion/sounds/view/sounds_strip.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// The pedals of the inputs, the tracks and the outputs.
class const SoundsPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    providers: [
      BlocProvider(
        create: (context) =>
            SoundsCubit(console: context.read<ConsoleRepository>()),
      ),
      BlocProvider(
        create: (context) =>
            LevelsCubit(console: context.read<ConsoleRepository>()),
      ),
      BlocProvider(
        create: (context) =>
            OutputsCubit(console: context.read<ConsoleRepository>()),
      ),
    ],
    child: const _AskedBoard(child: PlayingScaffold(child: SoundsView())),
  );
}

/// Opens the board that another page asks for: `/sounds?board=track:3`.
class const _AskedBoard({required final Widget child}) extends StatefulWidget {
  @override
  State<_AskedBoard> createState() => _AskedBoardState();
}

class _AskedBoardState extends State<_AskedBoard> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final asked = GoRouterState.of(context).uri.queryParameters['board'];
    if (asked == null) return;
    if (BoardPlace.tryParse(asked) case final spot?) {
      context.read<SoundsCubit>().choose(spot);
    }
    // Once: the page keeps its place, and another way back to it asks nothing.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.go(const SoundsRoute().location);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class const SoundsView({super.key}) extends StatelessWidget {
  /// The least that a speaker with its numbers and its outputs needs, and the
  /// pedals beside it.
  static const double _leastBoard = 378;

  @override
  Widget build(BuildContext context) {
    final isWide = context.isWide;
    final strip = SoundsStrip.heightOf(context);
    final side = EdgeInsets.symmetric(horizontal: isWide ? 24 : 14);
    return Padding(
      padding: EdgeInsets.only(bottom: isWide ? 18 : 8),
      // A low screen scrolls down to the strip.
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          child: SizedBox(
            height: math.max(
              constraints.maxHeight,
              strip + context.scale(80) + _leastBoard,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!isWide) const SizedBox(height: 8),
                Padding(padding: side, child: const SoundsHeader()),
                Padding(padding: side, child: const BoardNote()),
                Expanded(
                  child: Padding(
                    padding: side,
                    child: const SoundsDoneListener(child: _Board()),
                  ),
                ),
                SizedBox(height: isWide ? 12 : 8),
                Padding(
                  padding: isWide ? side : EdgeInsets.zero,
                  child: const SoundsStrip(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The board with the buttons that open its dialogs.
class const _Board() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final hasPedals = context.select<SoundsCubit, bool>(
      (cubit) => cubit.state.shelf?.groups.isNotEmpty ?? false,
    );
    return SoundBoard(
      onAdd: hasPedals
          ? () => showSoundsDialog(context, const SoundsAddPedalDialog())
          : null,
      onAllKnobs: (pedal) => showSoundsDialog(
        context,
        SoundsKnobsDialog(pedal: pedal),
        // Somebody can take it off on the console.
        staysWhile: (state) =>
            state.board == null || state.pedalIn(pedal.slot) != null,
      ),
    );
  }
}
