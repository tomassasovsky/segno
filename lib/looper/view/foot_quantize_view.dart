import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_quantize.dart';
import 'package:segno/control/model/foot_record_contact.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_reading.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/looper/view/loop_note_marks.dart';

/// What a Quantize press that changed nothing says.
String footQuantizeRefusalText(
  AppLocalizations l10n,
  FootQuantizeRefusal refusal,
) => switch (refusal) {
  FootQuantizeRefusal.select => l10n.footQuantizeRefusedSelect,
  FootQuantizeRefusal.empty => l10n.footQuantizeRefusedEmpty,
  FootQuantizeRefusal.off => l10n.footQuantizeRefusedOff,
  FootQuantizeRefusal.failed => l10n.footQuantizeRefusedFailed,
};

/// A note value as a column prints it, its "triplet" apart as a small unit.
({String value, String? unit}) footQuantizeFigure(
  AppLocalizations l10n,
  LoopQuantizeNote note,
) => switch (note) {
  LoopQuantizeNote.off => (value: l10n.loopQuantizeOff, unit: null),
  LoopQuantizeNote.quarter => (value: l10n.loopQuantizeQuarter, unit: null),
  LoopQuantizeNote.eighth => (value: l10n.loopQuantizeEighth, unit: null),
  LoopQuantizeNote.eighthTriplet => (
    value: l10n.loopQuantizeEighth,
    unit: l10n.footQuantizeTriplet,
  ),
  LoopQuantizeNote.sixteenth => (value: l10n.loopQuantizeSixteenth, unit: null),
  LoopQuantizeNote.sixteenthTriplet => (
    value: l10n.loopQuantizeSixteenth,
    unit: l10n.footQuantizeTriplet,
  ),
};

/// The words under [track]'s note value. With no track selected, one set to
/// Off invites a press.
String footQuantizeNote(
  AppLocalizations l10n,
  FootQuantizeProjection projection,
  FootQuantizeTrack track,
) {
  final amount = track.setting.note == LoopQuantizeNote.off
      ? null
      : track.setting.amount;
  if (projection.missingBeat != null || projection.asPlayed) {
    return l10n.loopQuantizeAsPlayed;
  }
  if (track.state == TrackState.recording) {
    return amount == null
        ? l10n.footQuantizeRecording
        : l10n.footQuantizeAfterTake(amount);
  }
  // A loop with no beat grid of its own: nothing is being prepared.
  if (track.moves && track.status == LoopQuantizeState.asPlayed) {
    return l10n.loopQuantizeAsPlayed;
  }
  // The setting in force does not sound yet, or no longer applies.
  final changed = track.moves
      ? track.status != LoopQuantizeState.corrected
      : track.status != LoopQuantizeState.asPlayed;
  if (track.state == TrackState.overdubbing) {
    return switch ((amount, changed)) {
      (null, false) => l10n.footQuantizeOverdubbing,
      (null, true) => l10n.footQuantizeAfterOverdub,
      (final amount?, false) => l10n.footQuantizeAmountOverdubbing(amount),
      (final amount?, true) => l10n.footQuantizeAmountAfterOverdub(amount),
    };
  }
  if (changed) return l10n.footQuantizePreparing;
  if (amount != null) return l10n.loopQuantizeAmount(amount);
  return projection.selection.channels.isEmpty ? l10n.footSelect : '';
}

/// Whether a track's note value is not what is heard, so it is drawn grey.
bool footQuantizeQuiet(
  FootQuantizeProjection projection,
  FootQuantizeTrack track,
) =>
    projection.missingBeat != null ||
    projection.asPlayed ||
    track.setting.note == LoopQuantizeNote.off ||
    track.state == TrackState.recording ||
    track.moves && track.status != LoopQuantizeState.corrected;

/// The Quantize foot mode on the stage (SEG-306): each column shows the note
/// value its loop's notes move to, and where they were played and are heard.
/// The track pedals select loops in both banks; Undo and Clear move the
/// selected ones to a coarser and a finer value, the encoder sets their
/// amount, and Rec/Play's hold plays every loop as played and back.
class FootQuantizeView extends StatelessWidget {
  /// Creates a [FootQuantizeView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final (selection, bank, cursor) = context
        .select<ControlCubit, (FootQuantizeSelection, int, int)>(
          (cubit) => (
            cubit.state.footQuantize,
            cubit.state.activeBank,
            cubit.state.cursor,
          ),
        );
    final projection = context.select<LooperBloc, FootQuantizeProjection>(
      (bloc) => projectFootQuantize(bloc.state, selection, bank: bank),
    );
    final cursorName = context.select<TracksCubit, String>(
      (cubit) =>
          context.l10n.displayTrackName(cubit.state.nameOf(cursor), cursor),
    );
    // Then Rec/Play acts as the foot lands, with no hold.
    final onContact = context.select<LooperBloc, bool>(
      (bloc) => recordsOnContact(bloc.state, cursor),
    );
    final elsewhere = projection.selected
        .where((track) => track.channel ~/ ControlState.tracksPerBank != bank)
        .length;
    final l10n = context.l10n;
    final otherBank = bank == 0 ? 'B' : 'A';
    final contacts = FootContacts(
      pressed: control.footQuantizePressed,
      released: control.footQuantizeReleased,
      cancelled: control.footQuantizeCancelled,
      activate: control.activateFootQuantizePedal,
    );
    // With no beat the pedal names no value it could lead to.
    String target(int delta, String way) =>
        switch (projection.missingBeat == null
        ? projection.target(delta)
        : null) {
          FootQuantizeTo(:final note) => _short(l10n, note),
          FootQuantizeLimit() => l10n.footTransposeLimit,
          FootQuantizeEach() || null => way,
        };
    FootPedal step(PedalButton button, int delta, String way) => FootPedal(
      button: button,
      press: target(delta, way),
      hold: l10n.loopQuantizeOff,
      pressAvailable: projection.editable,
      holdAvailable: projection.editable,
    );
    return FootStage(
      key: const Key('foot_quantize_view'),
      body: FootColumns(
        children: [
          for (var slot = 0; slot < ControlState.tracksPerBank; slot++)
            _QuantizeColumn(
              key: ValueKey(projection.channelAt(slot)),
              slot: slot,
              projection: projection,
              contacts: contacts,
            ),
        ],
      ),
      strip: FootStrip(
        mode: InteractionMode.quantize,
        contacts: contacts,
        pedals: {
          // The white edges mark the selection here, so the card says which
          // track Rec/Play works on.
          PedalButton.recPlay: FootPedal(
            button: PedalButton.recPlay,
            press: cursorName,
            hold: onContact
                ? null
                : projection.asPlayed
                ? l10n.footQuantizeHoldOn
                : l10n.loopQuantizeAsPlayed,
            holdAvailable: projection.missingBeat == null,
          ),
          PedalButton.undo: step(
            PedalButton.undo,
            -1,
            l10n.footQuantizeCoarser,
          ),
          PedalButton.clear: step(PedalButton.clear, 1, l10n.footQuantizeFiner),
          PedalButton.mode: FootPedal(
            button: PedalButton.mode,
            press: l10n.actionModeExit,
          ),
          PedalButton.bank: FootPedal(
            button: PedalButton.bank,
            press: elsewhere == 0
                ? l10n.footFadeBank(otherBank)
                : l10n.footQuantizeBankSelected(otherBank, elsewhere),
          ),
        },
      ),
    );
  }

  /// A note value in a pedal card's one line.
  static String _short(AppLocalizations l10n, LoopQuantizeNote note) =>
      switch (note) {
        LoopQuantizeNote.eighthTriplet => l10n.footQuantizeEighthTripletShort,
        LoopQuantizeNote.sixteenthTriplet =>
          l10n.footQuantizeSixteenthTripletShort,
        _ => footQuantizeFigure(l10n, note).value,
      };
}

class _QuantizeColumn extends StatelessWidget {
  const new({
    required this.slot,
    required this.projection,
    required this.contacts,
    super.key,
  });

  final int slot;
  final FootQuantizeProjection projection;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final track = projection.trackAt(slot);
    final selection = projection.selection.channels;
    final selected = selection.contains(track.channel);
    final figure = footQuantizeFigure(l10n, track.setting.note);
    return FootColumn(
      channel: track.channel,
      mode: InteractionMode.quantize,
      selected: selected,
      dimmed: selection.isNotEmpty && !selected,
      contacts: contacts,
      pedal: FootPedal(
        button: PedalButton.values[PedalButton.track1.index + slot],
        press: selected ? l10n.footSelected : l10n.footSelect,
        kind: FootPedalKind.same,
      ),
      body: track.available
          ? FootReading(
              channel: track.channel,
              value: figure.value,
              unit: figure.unit,
              note: footQuantizeNote(l10n, projection, track),
              quiet: footQuantizeQuiet(projection, track),
              well: LoopNoteMarks(
                channel: track.channel,
                note: track.setting.note,
                lines: projection.missingBeat == null,
                corrected: track.status == LoopQuantizeState.corrected,
              ),
            )
          : FootMeter(channel: track.channel),
    );
  }
}
