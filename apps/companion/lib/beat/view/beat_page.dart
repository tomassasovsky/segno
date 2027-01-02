import 'package:companion/beat/cubit/beat_cubit.dart';
import 'package:companion/beat/view/beat_controls.dart';
import 'package:companion/beat/view/drum_pads.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

class const BeatPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => BeatCubit(console: context.read<ConsoleRepository>()),
    child: const PlayingScaffold(child: BeatView()),
  );
}

/// The pads of a drum kit, and what the player keeps time by.
class const BeatView({super.key}) extends StatelessWidget {
  /// Lower than this the pads get no room over the controls: a phone on its
  /// side.
  static const double _low = 330;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = context.scale;
      final size = constraints.biggest;
      final beside =
          context.isWide || (size.height < _low && size.width > size.height);
      if (beside) {
        return Padding(
          padding: EdgeInsets.fromLTRB(scale(24), 0, scale(24), scale(18)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: scale(26),
            children: [
              const Expanded(child: _Pads(wide: true)),
              SizedBox(
                width: scale(size.width <= 1100 ? 200 : 216),
                child: const _FillingControls(),
              ),
            ],
          ),
        );
      }
      final side = context.spacing.pagePhone;
      return Padding(
        padding: EdgeInsets.fromLTRB(side, 0, side, scale(10)),
        child: Column(
          spacing: scale(12),
          children: [
            const Expanded(child: _Pads(wide: false)),
            ConstrainedBox(
              // With large letters they scroll, and the pads stay.
              constraints: BoxConstraints(maxHeight: size.height * .6),
              child: const SingleChildScrollView(
                child: BeatControls(wide: false),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// The controls over the whole height, and scrolling when that is too little.
class const _FillingControls() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: const IntrinsicHeight(child: BeatControls(wide: true)),
      ),
    ),
  );
}

class const _Pads({required final bool wide}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final pads = context.select<BeatCubit, List<PadInfo>?>(
      (cubit) => cubit.state.kit?.pads,
    );
    if (pads == null) return const _NoKit();
    return DrumPads(
      pads: pads,
      wide: wide,
      onHit: context.read<BeatCubit>().hit,
    );
  }
}

/// Where the pads would be, on a console with no drum kit.
class const _NoKit() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final (hasInstruments, canAdd) = context.select<BeatCubit, (bool, bool)>(
      (cubit) => (cubit.state.instruments != null, cubit.state.canAddKit),
    );
    return DashedBox(
      radius: scale(18),
      child: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(scale(16)),
          child: Column(
            spacing: scale(14),
            children: [
              Text(
                hasInstruments ? l10n.beatNoKit : l10n.beatNoInstruments,
                textAlign: TextAlign.center,
                style: context.type.name,
              ),
              if (canAdd)
                CompanionButton(
                  label: l10n.beatAddKit,
                  icon: CompanionIcons.add,
                  ground: CompanionButtonGround.ink,
                  onPressed: context.read<BeatCubit>().addKit,
                )
              else if (hasInstruments)
                Text(
                  l10n.beatNoRoom,
                  textAlign: TextAlign.center,
                  style: context.type.label.copyWith(color: context.colors.sub),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
