import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_record_contact.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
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
    final cursorName = context.select<TracksCubit, String>(
      (cubit) =>
          context.l10n.displayTrackName(cubit.state.nameOf(cursor), cursor),
    );
    // Then Rec/Play acts as the foot lands, with no hold.
    final onContact = context.select<LooperBloc, bool>(
      (bloc) => recordsOnContact(bloc.state, cursor),
    );
    // The selection spans both banks and moves together, so the Bank card
    // says how many of it are out of sight.
    final elsewhere = projection.selected
        .where((track) => track.channel ~/ ControlState.tracksPerBank != bank)
        .length;
    final l10n = context.l10n;
    final otherBank = bank == 0 ? 'B' : 'A';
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
          // The white edges mark the selection here, so the card says which
          // track Rec/Play works on.
          PedalButton.recPlay: FootPedal(
            button: PedalButton.recPlay,
            press: cursorName,
            hold: onContact
                ? null
                : projection.bypassed
                ? l10n.footTransposeHoldEnable
                : l10n.footTransposeHoldBypass,
          ),
          if (projection.usable(PedalButton.undo))
            PedalButton.undo: FootPedal(
              button: PedalButton.undo,
              press: projection.atLimit(-1)
                  ? l10n.footTransposeLimit
                  : l10n.footTransposeDown,
              hold: l10n.footTransposeHoldReset,
            ),
          if (projection.usable(PedalButton.clear))
            PedalButton.clear: FootPedal(
              button: PedalButton.clear,
              press: projection.atLimit(1)
                  ? l10n.footTransposeLimit
                  : l10n.footTransposeUp,
              hold: l10n.footTransposeHoldReset,
            ),
          PedalButton.mode: FootPedal(
            button: PedalButton.mode,
            press: l10n.actionModeExit,
          ),
          PedalButton.bank: FootPedal(
            button: PedalButton.bank,
            press: elsewhere == 0
                ? l10n.footFadeBank(otherBank)
                : l10n.footTransposeBankSelected(otherBank, elsewhere),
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
    final button = PedalButton.values[PedalButton.track1.index + slot];
    final track = projection.trackAt(slot);
    final selection = projection.selection.channels;
    final selected = selection.contains(track.channel);
    final note = switch (track.status) {
      // Said at pitch 0 too, where there is nothing to hear either way.
      _ when projection.bypassed => l10n.footTransposeBypassed,
      TransposeStatus.pending => l10n.footTransposeRendering,
      TransposeStatus.refused => l10n.footTransposeUnavailable,
      TransposeStatus.sounding
          when track.stored.abs() == FootTransposeProjection.limit =>
        l10n.footTransposeLimit,
      _ => selection.isEmpty ? l10n.footSelect : '',
    };
    return FootColumn(
      channel: track.channel,
      mode: InteractionMode.transpose,
      selected: selected,
      dimmed: selection.isNotEmpty && !selected,
      contacts: contacts,
      pedal: FootPedal(
        button: button,
        press: selected ? l10n.footSelected : l10n.footSelect,
        kind: FootPedalKind.same,
        enabled: projection.usable(button),
      ),
      body: track.available
          ? FootReading(
              channel: track.channel,
              value: transposeFigure(track.stored),
              unit: l10n.footTransposeUnit,
              note: note,
              quiet:
                  projection.bypassed ||
                  track.status != TransposeStatus.sounding,
            )
          : FootMeter(channel: track.channel),
    );
  }
}
