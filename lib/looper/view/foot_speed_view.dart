import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_speed.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_reading.dart';
import 'package:segno/looper/view/foot_stage.dart';

/// The Speed foot mode on the stage: every loop plays at one speed, so each
/// recorded column shows the same factor and the pitch it brings. The track
/// pedals set ½×, 2×, 4× and 8× and Undo 1×; the card of the factor in force
/// is on. With nothing recorded there is no speed to set, so no card is
/// drawn.
class FootSpeedView extends StatelessWidget {
  /// Creates a [FootSpeedView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank,
    );
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final projection = context.select<LooperBloc, FootSpeedProjection>(
      (bloc) => projectFootSpeed(bloc.state),
    );
    final l10n = context.l10n;
    final control = context.read<ControlCubit>();
    final contacts = FootContacts(
      pressed: control.footSpeedPressed,
      released: control.footSpeedReleased,
      cancelled: control.footSpeedCancelled,
      activate: (button, {hold = false}) =>
          control.activateFootSpeedPedal(button),
    );
    return FootStage(
      key: const Key('foot_speed_view'),
      body: FootColumns(
        children: [
          for (var slot = 0; slot < ControlState.tracksPerBank; slot++)
            _SpeedColumn(
              key: ValueKey(bank * ControlState.tracksPerBank + slot),
              channel: bank * ControlState.tracksPerBank + slot,
              cursor: cursor,
              projection: projection,
              contacts: contacts,
            ),
        ],
      ),
      strip: FootStrip(
        mode: InteractionMode.speed,
        contacts: contacts,
        pedals: {
          PedalButton.undo: _factorPedal(l10n, PedalButton.undo, projection),
          PedalButton.mode: FootPedal(
            button: PedalButton.mode,
            press: l10n.actionModeExit,
          ),
        },
      ),
    );
  }
}

/// The pedal that sets one factor: on while that factor is in force, and
/// nothing while no loop is recorded. A factor is one choice of five, so its
/// card shows that it is on by its colours alone and its text never moves; a
/// screen reader still says On.
FootPedal _factorPedal(
  AppLocalizations l10n,
  PedalButton button,
  FootSpeedProjection projection,
) {
  final factor = FootSpeedProjection.pedalRoles[button]!.factor!;
  final on = factor == projection.speed;
  final usable = projection.usable(button);
  final words = switch (factor) {
    SpeedFactor.half => l10n.footSpeedHalf,
    SpeedFactor.normal => l10n.footSpeedNormal,
    SpeedFactor.twice => l10n.footSpeedDouble,
    SpeedFactor.fourfold => l10n.footSpeedFourfold,
    SpeedFactor.eightfold => l10n.footSpeedEightfold,
  };
  return FootPedal(
    button: button,
    press: on ? '$words, ${l10n.footFxOn}' : words,
    kind: usable ? FootPedalKind.lit : FootPedalKind.inert,
    enabled: usable,
    switched: (name: speedFactorLabel(factor), state: '', on: on, held: false),
    centred: true,
  );
}

class _SpeedColumn extends StatelessWidget {
  const new({
    required this.channel,
    required this.cursor,
    required this.projection,
    required this.contacts,
    super.key,
  });

  final int channel;
  final int cursor;
  final FootSpeedProjection projection;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final recorded = context.select<LooperBloc, bool>(
      (bloc) => bloc.state.tracks.any(
        (track) => track.channel == channel && track.hasContent,
      ),
    );
    final semitones = speedSemitones(projection.speed);
    return FootColumn(
      channel: channel,
      mode: InteractionMode.speed,
      // Rec/Play works on this one, as in Tracks.
      selected: channel == cursor,
      holdSpace: false,
      contacts: contacts,
      pedal: _factorPedal(
        l10n,
        PedalButton.values[PedalButton.track1.index +
            channel % ControlState.tracksPerBank],
        projection,
      ),
      body: recorded
          ? FootReading(
              channel: channel,
              value: speedFactorLabel(projection.speed),
              note: l10n.pitchSemitones(
                semitones < 0
                    ? '−'
                    : semitones > 0
                    ? '+'
                    : '',
                semitones.abs(),
              ),
            )
          : FootMeter(channel: channel),
    );
  }
}
