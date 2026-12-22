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
import 'package:segno/looper/view/foot_hold_card.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/looper/view/stage_top_bar.dart' show footModeName;
import 'package:segno/theme/theme.dart';

/// Setup › Appearance › Pedal strip, On (`Pedal strip`): a row under the
/// Tracks columns naming what each of the six other pedals does next.
/// Rec/Play, Undo and Clear act on the selected track; in Mute, Rec/Play
/// brings the loops back instead.
class TracksPedalStrip extends StatelessWidget {
  /// Creates a [TracksPedalStrip].
  const new({super.key});

  /// The row's height, its 16 px bottom margin included.
  static const double height = 112;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank,
    );
    final mode = context.select<ControlCubit, InteractionMode>(
      (cubit) => cubit.state.mode,
    );
    final modePress = context.select<ControlCubit, InteractionMode?>(
      (cubit) => cubit.state.pedalSetupUnavailable
          ? null
          : cubit.state.pedalSetup.modePress,
    );
    final chosen = context.select<ControlCubit, bool>(
      (cubit) => cubit.state.parkedResume.isNotEmpty,
    );
    final next = context.select<LooperBloc, _Next>(
      (bloc) => _Next.of(bloc.state, cursor),
    );
    final bringBack = context.select<LooperBloc, _BringBack>(
      (bloc) => _BringBack.of(bloc.state, chosen: chosen),
    );
    final name = l10n.displayTrackName(
      context.select<TracksCubit, String>(
        (cubit) => cubit.state.nameOf(cursor),
      ),
      cursor,
    );
    final overdub = footOverdubColour(context);
    final (recPlay, recPlayColour) = switch (next) {
      _ when mode == InteractionMode.mute => switch (bringBack) {
        _BringBack.nothing => (_nothing, StagePalette.dim),
        _BringBack.chosen => (l10n.tracksStripPlayChosen, StagePalette.play),
        _BringBack.all => (l10n.tracksStripPlayAll, StagePalette.play),
      },
      _Next(muted: true) => (l10n.tracksStripUnmute(name), StagePalette.play),
      _Next(state: TrackState.empty) => (
        l10n.tracksStripRecord(name),
        StagePalette.rec,
      ),
      _Next(state: TrackState.recording, recDub: true) ||
      _Next(
        state: TrackState.playing,
      ) => (l10n.tracksStripOverdub(name), overdub),
      _Next() => (l10n.tracksStripPlay(name), StagePalette.play),
    };
    return SizedBox(
      key: const Key('tracks_pedal_strip'),
      height: height,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            for (final (button, pedalName, verb, colour) in [
              (
                PedalButton.recPlay,
                footPedalName(l10n, PedalButton.recPlay),
                recPlay,
                recPlayColour,
              ),
              (
                PedalButton.stop,
                footPedalName(l10n, PedalButton.stop),
                l10n.tracksStripStopAll,
                StagePalette.ink,
              ),
              (
                PedalButton.undo,
                footPedalName(l10n, PedalButton.undo),
                l10n.tracksStripUndo(name),
                StagePalette.ink,
              ),
              (
                PedalButton.mode,
                footPedalName(l10n, PedalButton.mode),
                _modeWord(l10n, mode, modePress),
                StagePalette.ink,
              ),
              (
                PedalButton.clear,
                l10n.tracksStripClearHold,
                l10n.tracksStripClear(name),
                StagePalette.ink,
              ),
              (
                PedalButton.bank,
                footPedalName(l10n, PedalButton.bank),
                l10n.tracksStripBank(bank == 0 ? 'B' : 'A'),
                StagePalette.ink,
              ),
            ])
              Expanded(
                child: _StripCell(
                  key: Key('tracks_strip_${button.name}'),
                  button: button,
                  pedal: pedalName,
                  verb: verb,
                  verbColour: colour,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// What a pedal that does nothing now reads.
const String _nothing = '—';

/// Where the Mode pedal goes from [mode] when its press is set to [press]: a
/// press on the state it is already in goes back to Record.
String _modeWord(
  AppLocalizations l10n,
  InteractionMode mode,
  InteractionMode? press,
) {
  final landing = press == mode ? InteractionMode.record : press;
  return switch (landing) {
    null => _nothing,
    _ when landing == mode => _nothing,
    InteractionMode.record => l10n.plateStateRecord,
    InteractionMode.mute => l10n.plateStateMute,
    _ => footModeName(l10n, landing),
  };
}

/// What Rec/Play brings back in Mute.
enum _BringBack {
  /// Nothing is recorded, or a Song plays its one section.
  nothing,

  /// The tracks chosen while the loop is parked.
  chosen,

  /// Every recorded track.
  all;

  factory of(LooperState looper, {required bool chosen}) {
    if (!looper.tracks.any((track) => track.hasContent)) return nothing;
    if (isParked(looper)) return chosen ? _BringBack.chosen : all;
    return looper.transport.looperMode == LooperMode.song ? nothing : all;
  }
}

/// What Rec/Play does next depends on: the selected track's state, its
/// mute, and whether a take closes into an overdub.
class _Next extends Equatable {
  const new({required this.state, required this.muted, required this.recDub});

  factory of(LooperState looper, int channel) {
    final track = looper.tracks
        .where((track) => track.channel == channel)
        .firstOrNull;
    return _Next(
      state: track?.state ?? TrackState.empty,
      muted: track?.muted ?? false,
      recDub: looper.transport.recDub,
    );
  }

  final TrackState state;
  final bool muted;
  final bool recDub;

  @override
  List<Object?> get props => [state, muted, recDub];
}

/// One pedal: its LED colour as a bar, its name small over what it does.
class _StripCell extends StatelessWidget {
  const new({
    required this.button,
    required this.pedal,
    required this.verb,
    required this.verbColour,
    super.key,
  });

  final PedalButton button;
  final String pedal;
  final String verb;
  final Color verbColour;

  @override
  Widget build(BuildContext context) {
    final led = footPedalColour(context, button, InteractionMode.record);
    final mode = button == PedalButton.mode;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: StagePalette.cellDark,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          width: 2,
          color: mode ? StagePalette.ink : StagePalette.cellInert,
        ),
      ),
      child: Row(
        spacing: 14,
        children: [
          Container(
            width: 10,
            margin: const EdgeInsets.symmetric(vertical: 18),
            decoration: BoxDecoration(
              color: mode ? StagePalette.ink : led,
              borderRadius: BorderRadius.circular(5),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppText(
                  pedal,
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: StagePalette.dim,
                  ),
                ),
                FootSwap(
                  child: AppText(
                    verb,
                    key: ValueKey(verb),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 30,
                      height: 1.15,
                      fontWeight: FontWeight.w800,
                      color: verbColour,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
