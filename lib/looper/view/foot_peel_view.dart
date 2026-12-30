import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_peel.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/theme/theme.dart';

/// Why a Peel press was refused, for the band's notice.
String footPeelRefusalText(AppLocalizations l10n, FootPeelRefusal refusal) =>
    switch (refusal) {
      FootPeelRefusal.empty => l10n.footPeelRefusedEmpty,
      FootPeelRefusal.originalOnly => l10n.footPeelRefusedOriginalOnly,
      FootPeelRefusal.busy => l10n.footPeelRefusedBusy,
      FootPeelRefusal.failed => l10n.footPeelFailure,
    };

/// The Peel foot mode on the stage (`STAGE / Peel foot mode`): each column
/// lists its loop's layers, newest first, and its track pedal peels the
/// newest one. A quiet mode: no cards and no strip.
class FootPeelView extends StatelessWidget {
  /// Creates a [FootPeelView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank,
    );
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final peeled = context.select<ControlCubit, List<FootPeeled>>(
      (cubit) => cubit.state.footPeeled,
    );
    final projection = context.select<LooperBloc, FootPeelProjection>(
      (bloc) => projectFootPeel(bloc.state, bank: bank, peeled: peeled),
    );
    final control = context.read<ControlCubit>();
    final contacts = FootContacts(
      pressed: control.footPeelPressed,
      released: control.footPeelReleased,
      cancelled: control.footPeelCancelled,
      activate: (button, {hold = false}) =>
          control.activateFootPeelPedal(button),
    );
    return FootStage(
      key: const Key('foot_peel_view'),
      body: FootColumns(
        children: [
          for (var slot = 0; slot < 4; slot++)
            _PeelColumn(
              key: ValueKey(projection.channelAt(slot)),
              slot: slot,
              track: projection.trackAt(slot),
              selected: projection.channelAt(slot) == cursor,
              undoes: projection.channelAt(slot) == projection.undoChannel,
              contacts: contacts,
            ),
        ],
      ),
    );
  }
}

class _PeelColumn extends StatelessWidget {
  const new({
    required this.slot,
    required this.track,
    required this.selected,
    required this.undoes,
    required this.contacts,
    super.key,
  });

  final int slot;
  final FootPeelTrack track;
  final bool selected;

  /// Whether Undo brings a peeled layer back to this track now.
  final bool undoes;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final button = PedalButton.values[PedalButton.track1.index + slot];
    final note = switch (track.refusal) {
      null => l10n.footPeelUndoNote,
      FootPeelRefusal.originalOnly when undoes => l10n.footPeelUndoNote,
      FootPeelRefusal.busy => l10n.footPeelBusyNote,
      FootPeelRefusal.originalOnly => l10n.footPeelOriginalNote,
      FootPeelRefusal.empty || FootPeelRefusal.failed => '',
    };
    return FootColumn(
      channel: track.channel,
      mode: InteractionMode.peel,
      selected: selected && track.hasContent,
      contacts: contacts,
      pedal: FootPedal(
        button: button,
        press: l10n.footPeelLayerAction(track.layers),
        kind: FootPedalKind.same,
        enabled: track.available,
      ),
      body: FootPanel(
        selected: track.available,
        child: track.hasContent
            ? _Layers(
                layers: track.layers,
                peelable: track.available,
                note: note,
              )
            : Align(
                alignment: AlignmentDirectional.topStart,
                child: FootSoft(l10n.readoutStateEmpty, size: 26),
              ),
      ),
    );
  }
}

class _Layers extends StatelessWidget {
  const new({required this.layers, required this.peelable, required this.note});

  final int layers;
  final bool peelable;
  final String note;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        FootSoft(
          l10n.footPeelHeading,
          size: 16,
          colour: context.stagePalette.faint,
        ),
        // The rows scroll out of sight below rather than overflow; the
        // newest layers, the ones Peel acts on, stay on top.
        Expanded(
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              maxHeight: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var layer = layers; layer >= 1; layer--)
                    _LayerRow(
                      key: ValueKey(layer),
                      layer: layer,
                      next: peelable && layer == layers,
                    ),
                ],
              ),
            ),
          ),
        ),
        if (note.isNotEmpty) FootSoft(note, size: 20),
      ],
    );
  }
}

class _LayerRow extends StatelessWidget {
  const new({required this.layer, required this.next, super.key});

  final int layer;
  final bool next;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final original = layer == 1;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.stagePalette.bandRule)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(
            child: AppText(
              original ? l10n.footPeelOriginal : l10n.footPeelLayer(layer),
              style: TextStyle(
                fontSize: 26,
                fontWeight: next ? FontWeight.w600 : FontWeight.w500,
                color: next
                    ? context.stagePalette.ink
                    : original
                    ? context.stagePalette.segmentGrey
                    : context.stagePalette.muted,
              ),
            ),
          ),
          AppText(
            next
                ? l10n.footPeelNext
                : original
                ? l10n.footPeelStays
                : '',
            style: TextStyle(
              fontSize: 18,
              color: next
                  ? context.stagePalette.ink
                  : context.stagePalette.faint,
            ),
          ),
        ],
      ),
    );
  }
}
