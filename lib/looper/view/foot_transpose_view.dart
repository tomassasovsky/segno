import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_reading.dart';
import 'package:segno/looper/view/foot_stage.dart';

/// What a refused Transpose change says.
String footTransposeRefusalText(
  AppLocalizations l10n,
  FootTransposeRefusal refusal,
) => switch (refusal) {
  FootTransposeRefusal.empty => l10n.footTransposeRefusedEmpty,
  FootTransposeRefusal.limit => l10n.footTransposeRefusedLimit,
  FootTransposeRefusal.busy => l10n.footTransposeRefusedBusy,
};

/// The Transpose foot mode on the stage: each recorded column shows its pitch
/// in semitones. The track pedals select loops in both banks, as Multiply's
/// select one; Undo and Clear move the selected ones a semitone down and up,
/// and Rec/Play's hold turns every pitch off and back on.
class FootTransposeView extends StatelessWidget {
  /// Creates a [FootTransposeView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final (selection, bank, cursor) = context
        .select<ControlCubit, (FootTransposeSelection, int, int)>(
          (cubit) => (
            cubit.state.footTranspose,
            cubit.state.activeBank,
            cubit.state.cursor,
          ),
        );
    final projection = context.select<LooperBloc, FootTransposeProjection>(
      (bloc) => projectFootTranspose(bloc.state, selection, bank: bank),
    );
    // Then Rec/Play works as in Tracks, with no hold.
    final recordsOnContact = context.select<LooperBloc, bool>(
      (bloc) => transposeRecordsOnContact(bloc.state, cursor),
    );
    final l10n = context.l10n;
    final contacts = FootContacts(
      pressed: control.footTransposePressed,
      released: control.footTransposeReleased,
      cancelled: control.footTransposeCancelled,
      activate: control.activateFootTransposePedal,
    );
    return FootStage(
      key: const Key('foot_transpose_view'),
      body: FootColumns(
        children: [
          for (var slot = 0; slot < ControlState.tracksPerBank; slot++)
            _TransposeColumn(
              key: ValueKey(projection.channelAt(slot)),
              slot: slot,
              projection: projection,
              contacts: contacts,
            ),
        ],
      ),
      strip: FootStrip(
        mode: InteractionMode.transpose,
        contacts: contacts,
        pedals: {
          if (!recordsOnContact)
            PedalButton.recPlay: FootPedal(
              button: PedalButton.recPlay,
              press: l10n.footPedalRecPlay,
              hold: projection.bypassed
                  ? l10n.footTransposeHoldEnable
                  : l10n.footTransposeHoldBypass,
            ),
          // With no loop selected there is no pitch to move.
          if (projection.selected.isNotEmpty) ...{
            PedalButton.undo: FootPedal(
              button: PedalButton.undo,
              press: l10n.footTransposeDown,
              hold: l10n.footTransposeHoldReset,
            ),
            PedalButton.clear: FootPedal(
              button: PedalButton.clear,
              press: l10n.footTransposeUp,
              hold: l10n.footTransposeHoldReset,
            ),
          },
          PedalButton.mode: FootPedal(
            button: PedalButton.mode,
            press: l10n.actionModeExit,
          ),
          PedalButton.bank: FootPedal(
            button: PedalButton.bank,
            press: l10n.footFadeBank(bank == 0 ? 'B' : 'A'),
          ),
        },
      ),
    );
  }
}

class _TransposeColumn extends StatelessWidget {
  const new({
    required this.slot,
    required this.projection,
    required this.contacts,
    super.key,
  });

  final int slot;
  final FootTransposeProjection projection;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final track = projection.trackAt(slot);
    final selection = projection.selection.channels;
    final selected = selection.contains(track.channel);
    final note = switch (track.status) {
      TransposeStatus.bypassed => l10n.footTransposeBypassed,
      TransposeStatus.pending => l10n.footTransposeRendering,
      TransposeStatus.refused => l10n.footTransposeUnavailable,
      TransposeStatus.sounding
          when track.stored.abs() == FootTransposeProjection.limit =>
        l10n.footTransposeLimit,
      TransposeStatus.sounding => selection.isEmpty ? l10n.footSelect : '',
    };
    return FootColumn(
      channel: track.channel,
      mode: InteractionMode.transpose,
      selected: selected,
      dimmed: selection.isNotEmpty && !selected,
      contacts: contacts,
      pedal: FootPedal(
        button: PedalButton.values[PedalButton.track1.index + slot],
        press: selected ? l10n.footSelected : l10n.footSelect,
        kind: FootPedalKind.same,
        enabled: track.available,
      ),
      body: track.available
          ? FootReading(
              channel: track.channel,
              value: transposeFigure(track.stored),
              unit: l10n.footTransposeUnit,
              note: note,
              quiet: track.status != TransposeStatus.sounding,
            )
          : FootMeter(channel: track.channel),
    );
  }
}
