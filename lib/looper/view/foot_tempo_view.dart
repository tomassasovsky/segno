import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_tempo.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/tempo_step.dart';
import 'package:segno/looper/view/foot_reading.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/looper/view/stage_tempo_panel.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/notices/notices.dart';

/// What a refused Tempo pedal says: why, or for a refused Clear that the tempo
/// stayed, with why under it.
({NoticeText title, NoticeText? body}) footTempoRefusalText(
  FootTempoRefusal refusal, {
  required bool clearing,
}) => clearing
    ? (
        title: (l10n) => l10n.loopTempoClearRefused,
        body: _why(refusal, clearing: true),
      )
    : (
        title:
            _why(refusal, clearing: false) ??
            tempoRefusalReason(EngineResult.invalid),
        body: null,
      );

NoticeText? _why(FootTempoRefusal refusal, {required bool clearing}) =>
    switch (refusal) {
      FootTempoRefusal.clock => (l10n) => l10n.readoutPanelClock,
      FootTempoRefusal.noGrid => (l10n) => l10n.readoutPanelNoGrid,
      FootTempoRefusal.noFollower => (l10n) => l10n.readoutPanelNoFollower,
      FootTempoRefusal.busy => (l10n) => l10n.readoutPanelBusy,
      FootTempoRefusal.clickLocked => (l10n) => l10n.clickModeCaptureLocked,
      FootTempoRefusal.clickUnavailable => (l10n) => l10n.clickModeUnavailable,
      FootTempoRefusal.countInLocked => (l10n) => l10n.recordStartCaptureLocked,
      FootTempoRefusal.countInUnavailable => (
        l10n,
      ) => l10n.recordStartUnavailable,
      FootTempoRefusal.held => tempoClearRefusalReason(EngineResult.notReady),
      FootTempoRefusal.stopped =>
        clearing
            ? tempoClearRefusalReason(EngineResult.notRunning)
            : tempoRefusalReason(EngineResult.notRunning),
      FootTempoRefusal.tooSlow => tempoRefusalReason(EngineResult.capacity),
      FootTempoRefusal.failed => null,
    };

/// The Tempo foot mode on the stage: the tempo, when the click is heard and
/// the count-in, each over the track pedal that sets it, and the fourth pedal
/// halving and doubling. Undo and Clear step the tempo by 1 BPM; Clear's hold
/// clears it. What cannot change now is drawn faint.
class FootTempoView extends StatelessWidget {
  /// Creates a [FootTempoView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank,
    );
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final settings = context.watch<TempoCubit>().state;
    final projection = context.select<LooperBloc, FootTempoProjection>(
      (bloc) => projectFootTempo(bloc.state, settings),
    );
    final l10n = context.l10n;
    final control = context.read<ControlCubit>();
    final contacts = FootContacts(
      pressed: control.footTempoPressed,
      released: control.footTempoReleased,
      cancelled: control.footTempoCancelled,
      activate: control.activateFootTempoPedal,
    );
    return FootStage(
      key: const Key('foot_tempo_view'),
      body: FootColumns(
        children: [
          for (var slot = 0; slot < ControlState.tracksPerBank; slot++)
            _TempoColumn(
              key: ValueKey(bank * ControlState.tracksPerBank + slot),
              channel: bank * ControlState.tracksPerBank + slot,
              cursor: cursor,
              projection: projection,
              contacts: contacts,
            ),
        ],
      ),
      strip: FootStrip(
        mode: InteractionMode.tempo,
        contacts: contacts,
        pedals: {
          PedalButton.undo: FootPedal(
            button: PedalButton.undo,
            press: l10n.footTempoDown,
            enabled: projection.pressable(PedalButton.undo),
            pressAvailable: projection.available(FootTempoAction.slower),
          ),
          PedalButton.clear: FootPedal(
            button: PedalButton.clear,
            press: l10n.footTempoUp,
            hold: l10n.loopTempoClear,
            pressAvailable: projection.available(FootTempoAction.faster),
            holdAvailable: projection.available(FootTempoAction.clear),
          ),
          PedalButton.mode: FootPedal(
            button: PedalButton.mode,
            press: l10n.actionModeExit,
          ),
        },
      ),
    );
  }
}

/// The track pedal under [button]'s column. The click and the count-in are
/// switched: on unless Off, with the choice in force read over the card.
FootPedal _trackPedal(
  AppLocalizations l10n,
  PedalButton button,
  FootTempoProjection projection,
) {
  FootPedal setting(String name, String value, FootTempoAction action) =>
      FootPedal(
        button: button,
        press: '$name, $value',
        switched: (
          name: name,
          state: '',
          on: projection.isOn(button),
          held: false,
        ),
        centred: true,
        pressAvailable: projection.available(action),
      );
  return switch (button) {
    PedalButton.track1 => FootPedal(
      button: button,
      press: l10n.loopTempoTap,
      pressAvailable: projection.available(FootTempoAction.tap),
      onBeat: true,
    ),
    PedalButton.track2 => setting(
      l10n.loopTempoHearClick,
      hearClickLabel(l10n, projection.click),
      FootTempoAction.nextClick,
    ),
    PedalButton.track3 => setting(
      l10n.loopTempoCountIn,
      countInLabels(l10n)[projection.countInBars]!,
      FootTempoAction.nextCountIn,
    ),
    _ => FootPedal(
      button: button,
      press: l10n.stageTempoHalf,
      hold: l10n.stageTempoDouble,
      enabled: projection.pressable(button),
      pressAvailable: projection.available(FootTempoAction.halve),
      holdAvailable: projection.available(FootTempoAction.double),
    ),
  };
}

class _TempoColumn extends StatelessWidget {
  const new({
    required this.channel,
    required this.cursor,
    required this.projection,
    required this.contacts,
    super.key,
  });

  final int channel;
  final int cursor;
  final FootTempoProjection projection;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final button =
        PedalButton.values[PedalButton.track1.index +
            channel % ControlState.tracksPerBank];
    return FootColumn(
      channel: channel,
      mode: InteractionMode.tempo,
      // Rec/Play works on this one, as in Tracks.
      selected: channel == cursor,
      contacts: contacts,
      pedal: _trackPedal(l10n, button, projection),
      body: switch (button) {
        PedalButton.track1 => FootReading(
          channel: channel,
          value: tempoFigure(projection.bpm),
          unit: l10n.stageBpmUnit,
          note: switch (projection.lock) {
            FootTempoRefusal.clock => l10n.setupMidiClock,
            FootTempoRefusal.stopped ||
            null => projection.bpm > 0 ? '' : l10n.footSessionsNoTempo,
            _ => l10n.footTempoLocked,
          },
          quiet: projection.bpm <= 0,
        ),
        PedalButton.track2 => FootReading(
          channel: channel,
          value: hearClickLabel(l10n, projection.click),
          size: FootReading.words,
          note: '',
          quiet: !projection.isOn(button),
        ),
        PedalButton.track3 => FootReading(
          channel: channel,
          value: countInLabels(l10n)[projection.countInBars]!,
          size: FootReading.words,
          note: '',
          quiet: !projection.isOn(button),
        ),
        _ => FootMeter(channel: channel),
      },
    );
  }
}
