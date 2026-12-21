import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_stage.dart';

/// The Mute foot mode on the stage (`STAGE / Mute mode`): the loops keep
/// their own colours, green while they sound and grey when muted, and each
/// track pedal's card says whether it mutes or brings its loop back. Under
/// the columns, Rec/Play and Mode; Stop, Undo, Clear and Bank work as in Tracks and leave their places
/// empty.
class FootMuteView extends StatelessWidget {
  /// Creates a [FootMuteView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = context.read<ControlCubit>();
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.bankBaseChannel,
    );
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final setup = context.select<ControlCubit, PedalSetup?>(
      (cubit) =>
          cubit.state.pedalSetupUnavailable ? null : cubit.state.pedalSetup,
    );
    final loops = context.select<LooperBloc, _MuteLoops>(
      (bloc) => _MuteLoops.of(bloc.state, bank),
    );
    final tracks = context.watch<TracksCubit>().state;
    String name(int channel) =>
        l10n.displayTrackName(tracks.nameOf(channel), channel);
    final clearHold = setup?.trackHold == TrackHold.clearTrack;
    final contacts = FootContacts(
      pressed: control.footMutePressed,
      released: control.footMuteReleased,
      cancelled: control.footMuteCancelled,
      activate: control.activateFootMutePedal,
    );
    final modeHold = setup?.modeHold;
    return FootStage(
      key: const Key('foot_mute_view'),
      body: FootColumns(
        children: [
          for (var slot = 0; slot < 4; slot++)
            _MuteColumn(
              key: ValueKey(bank + slot),
              channel: bank + slot,
              selected: bank + slot == cursor,
              contacts: contacts,
              pedal: FootPedal(
                button: PedalButton.values[PedalButton.track1.index + slot],
                press: loops.muted[slot]
                    ? l10n.footUnmuteTrack(name(bank + slot))
                    : l10n.footMuteTrack(name(bank + slot)),
                hold: clearHold
                    ? l10n.footMuteClearTrack(name(bank + slot))
                    : null,
                kind: loops.recorded[slot]
                    ? FootPedalKind.lit
                    : FootPedalKind.inert,
                enabled: loops.recorded[slot],
              ),
            ),
        ],
      ),
      strip: FootStrip(
        mode: InteractionMode.mute,
        contacts: contacts,
        pedals: {
          PedalButton.recPlay: FootPedal(
            button: PedalButton.recPlay,
            press: loops.parked
                ? l10n.footMuteBringBackChosen
                : l10n.footMuteBringBackAll,
            hold: setup == null || setup.recordHold == RecordHold.none
                ? null
                : l10n.actionUndo,
          ),
          PedalButton.mode: FootPedal(
            button: PedalButton.mode,
            press: footMuteModeLabel(
              l10n,
              setup?.modePress ?? InteractionMode.mute,
            ),
            hold: modeHold == null ? null : footMuteModeLabel(l10n, modeHold),
          ),
        },
      ),
    );
  }
}

/// Where the Mode pedal goes from Mute when it is set to enter [target]:
/// entering the mode it is already in returns to Tracks.
String footMuteModeLabel(AppLocalizations l10n, InteractionMode target) =>
    target == InteractionMode.mute || target == InteractionMode.record
    ? l10n.footMuteTracksMode
    : controlActionLabel(l10n, const [], ModeAction(target));

class _MuteColumn extends StatelessWidget {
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
    mode: InteractionMode.mute,
    selected: selected,
    loopColours: true,
    pedal: pedal,
    contacts: contacts,
    body: FootMeter(channel: channel, loopColours: true),
  );
}

/// What the Mute stage reads off the looper for the shown bank.
class _MuteLoops extends Equatable {
  const new({
    required this.recorded,
    required this.muted,
    required this.parked,
  });

  factory of(LooperState looper, int base) {
    Track? at(int channel) =>
        looper.tracks.where((t) => t.channel == channel).firstOrNull;
    return _MuteLoops(
      recorded: [
        for (var slot = 0; slot < 4; slot++)
          at(base + slot)?.hasContent ?? false,
      ],
      muted: [
        for (var slot = 0; slot < 4; slot++) at(base + slot)?.muted ?? false,
      ],
      parked: isParked(looper),
    );
  }

  final List<bool> recorded;
  final List<bool> muted;
  final bool parked;

  @override
  List<Object?> get props => [recorded, muted, parked];
}
