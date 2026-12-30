import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_custom.dart';
import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/performance/performance.dart';

/// The notice for a refused assigned [action]: a plain sentence for an action
/// this build cannot run (its saved key is never shown), else the catalogue
/// name.
String assignedActionRefusedText(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlAction action, {
  Map<String, String> instruments = const {},
}) => switch (action) {
  UnavailableAction() => l10n.assignedActionUnknownRefused,
  _ => l10n.assignedActionRefused(
    controlActionLabel(l10n, trackNames, action, instruments: instruments),
  ),
};

/// A caption for a pedal: an action this build cannot run reads as such,
/// never as its saved key, and a wrapped catalogue label keeps its separator
/// at the end of the first line (`Selected track ·` / `Mute`).
///
/// A mode or command takes its short foot name where the catalogue's would
/// wrap under the pedal in either language, so it reads on one line as a
/// caption and as a Hold line (#1590 FT-3). A track operation carries a track
/// name of any length and keeps its two lines. A command that acts on the
/// [selected] track alone names it ([selectedTrackCommandLabel]).
String footCustomActionLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlAction action, {
  required SelectedTrack selected,
  Map<String, String> instruments = const {},
}) => switch (action) {
  UnavailableAction() => l10n.footCustomUnavailableAction,
  InstrumentAction(:final instrument)
      when !instruments.containsKey(instrument) =>
    l10n.footCustomUnavailableAction,
  CommandAction(command: ControlCommand.recordPerformance) =>
    l10n.actionRecordPerformance,
  CommandAction(command: ControlCommand.clearAll) => l10n.footCustomClearAll,
  CommandAction(command: ControlCommand.cutSound) => l10n.footCustomCutSound,
  CommandAction(command: ControlCommand.nextBank) => l10n.footCustomNextBank,
  CommandAction(command: ControlCommand.trackFxOn) => l10n.footCustomTrackFxOn,
  CommandAction(command: ControlCommand.trackFxOff) =>
    l10n.footCustomTrackFxOff,
  // "Modo Mezclador de pie" does not fit a cell at 26 px: the mixer
  // reads by its short name.
  ModeAction(mode: InteractionMode.mixer) => l10n.stageFootModeChip(
    l10n.footCustomMixer,
  ),
  // Nor does "Modo Acompañamiento".
  ModeAction(mode: InteractionMode.backing) => l10n.stageFootModeChip(
    l10n.footCustomBacking,
  ),
  // "Selected track · Clear" does not fit a shared pedal's cell, and its cut
  // end is the verb.
  TrackOperationAction(
    operation: TrackOperation.clear,
    scope: SelectedTrackScope(),
  ) =>
    l10n.actionClearTrack,
  // Nor does "Todas las pistas · Fade".
  TrackOperationAction(
    operation: TrackOperation.fade,
    scope: AllTracksScope(),
  ) =>
    l10n.footCustomFadeAll,
  // The Record / Mute switch is no mode: it reads by its plain label.
  ModeAction(mode: InteractionMode.mute) => l10n.actionModeMute,
  ModeAction() => l10n.stageFootModeChip(
    controlActionLabel(l10n, trackNames, action, instruments: instruments),
  ),
  _ =>
    selectedTrackCommandLabel(l10n, trackNames, action, selected: selected) ??
        controlActionLabel(
          l10n,
          trackNames,
          action,
          instruments: instruments,
        ).replaceAll(' · ', '\u00a0· '),
};

/// The Custom foot mode on the stage (`STAGE / Custom foot mode`): each
/// pedal does what Setup › Pedals › Custom gives it. The columns show grey
/// meters and each track pedal's card; the strip shows all six other pedals,
/// those that act as in Tracks in a dark outline of their colour.
class FootCustomView extends StatelessWidget {
  /// Creates a [FootCustomView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final projection = context.select<ControlCubit, FootCustomProjection>(
      (cubit) => projectFootCustom(cubit.state),
    );
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final selected = context.select<LooperBloc, SelectedTrack>(
      (bloc) => selectedTrackOf(bloc.state, cursor),
    );
    final names = context.select<TracksCubit, List<String>>(
      (cubit) => cubit.state.names,
    );
    final armed = context.select<PerformanceRecorderCubit, bool>(
      (cubit) => cubit.state is PerformanceRecorderArmed,
    );
    final instruments = context.select<ControlCubit, Map<String, String>>(
      (cubit) => cubit.state.rig.instrumentNames,
    );
    final setlist = context.select<ControlCubit, FootSetlist?>(
      (cubit) => cubit.state.sessionCatalogue.setlist,
    );
    final l10n = context.l10n;
    // A switch assigned Record performance offers to stop the recording it
    // started, and one assigned the song that waits to take it back.
    String label(ControlAction action) => switch (action) {
      CommandAction(command: ControlCommand.recordPerformance) when armed =>
        l10n.footCustomStopCapture,
      CommandAction(command: ControlCommand.songNext)
          when setlist?.waiting != null &&
              setlist?.waiting == setlist?.songBy(1) =>
        l10n.cancel,
      CommandAction(command: ControlCommand.songPrevious)
          when setlist?.waiting != null &&
              setlist?.waiting == setlist?.songBy(-1) =>
        l10n.cancel,
      _ => footCustomActionLabel(
        l10n,
        names,
        action,
        selected: selected,
        instruments: instruments,
      ),
    };
    FootPedal pedal(FootCustomPedal pedal) {
      final press = pedal.press;
      final hold = pedal.hold;
      return switch (pedal.role) {
        FootCustomRole.exit => FootPedal(
          button: pedal.button,
          press: l10n.actionModeExit,
        ),
        FootCustomRole.nextBank => FootPedal(
          button: pedal.button,
          press: l10n.footFadeBank(projection.bank == 0 ? 'B' : 'A'),
          kind: FootPedalKind.same,
        ),
        FootCustomRole.assignment when !pedal.assigned => FootPedal(
          button: pedal.button,
          press: '—',
          kind: FootPedalKind.inert,
          enabled: false,
        ),
        FootCustomRole.assignment => FootPedal(
          button: pedal.button,
          // A hold-only pedal reads its own name over the hold.
          press: press != null
              ? label(press)
              : PedalBindingKey.trackButtons.contains(pedal.button)
              ? l10n.controlTrackSwitchName(
                  projection.bank * 4 +
                      pedal.button.index -
                      PedalButton.track1.index +
                      1,
                )
              : footPedalName(l10n, pedal.button),
          hold: hold == null ? null : label(hold),
          kind:
              ControlGesturePair(
                press: press,
                hold: hold,
              ).isUsualFor(pedal.button)
              ? FootPedalKind.same
              : FootPedalKind.lit,
        ),
      };
    }

    final contacts = FootContacts(
      pressed: control.footCustomPressed,
      released: control.footCustomReleased,
      cancelled: control.footCustomCancelled,
      activate: control.activateFootCustomPedal,
    );
    const mode = InteractionMode.custom;
    return FootStage(
      key: const Key('foot_custom_view'),
      body: FootColumns(
        children: [
          for (final (slot, button) in PedalBindingKey.trackButtons.indexed)
            _CustomColumn(
              key: ValueKey(projection.bank * 4 + slot),
              channel: projection.bank * 4 + slot,
              selected: projection.bank * 4 + slot == cursor,
              pedal: pedal(projection[button]),
              contacts: contacts,
            ),
        ],
      ),
      strip: FootStrip(
        mode: mode,
        contacts: contacts,
        full: true,
        pedals: {
          for (final button in const [
            PedalButton.recPlay,
            PedalButton.stop,
            PedalButton.undo,
            PedalButton.mode,
            PedalButton.clear,
            PedalButton.bank,
          ])
            button: pedal(projection[button]),
        },
      ),
    );
  }
}

class _CustomColumn extends StatelessWidget {
  const new({
    required this.channel,
    required this.selected,
    required this.pedal,
    required this.contacts,
    super.key,
  });

  final int channel;
  final bool selected;
  final FootPedal pedal;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) => FootColumn(
    channel: channel,
    mode: InteractionMode.custom,
    selected: selected,
    pedal: pedal,
    contacts: contacts,
    body: FootMeter(channel: channel),
  );
}
