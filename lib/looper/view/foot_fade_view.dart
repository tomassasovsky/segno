import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fade.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/fade_time_label.dart';
import 'package:segno/looper/view/fade_unit_choice.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

/// The Fade foot mode on the stage (`STAGE / Fade foot mode`): each column
/// shows its loop's fade against its Mixer level, its state and its fade
/// time; its track pedal fades it out or in, and a hold picks its time for
/// Undo and Clear to change. The well shows the envelope, not live audio:
/// a faded-out loop reads empty, a loop at full level reaches the line.
class FootFadeView extends StatelessWidget {
  /// Creates a [FootFadeView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final durations = context.watch<FadeDurationsCubit>().state;
    final selection = context.select<ControlCubit, FootFadeSelection>(
      (cubit) => cubit.state.footFade,
    );
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank,
    );
    final projection = context.select<LooperBloc, FootFadeProjection>(
      (bloc) => projectFootFade(
        bloc.state,
        selection,
        bank: bank,
        durations: durations,
      ),
    );
    final tracks = context.watch<TracksCubit>().state;
    final l10n = context.l10n;
    final control = context.read<ControlCubit>();
    String name(int channel) =>
        l10n.displayTrackName(tracks.nameOf(channel), channel);
    final contacts = FootContacts(
      pressed: control.footFadePressed,
      released: control.footFadeReleased,
      cancelled: control.footFadeCancelled,
      activate: control.activateFootFadePedal,
    );
    final timeChannel = projection.selection.timeChannel;
    final reset = timeChannel == null
        ? l10n.footFadeResetDefault
        : l10n.footFadeReset(name(timeChannel));
    final strip = {
      PedalButton.undo: FootPedal(
        button: PedalButton.undo,
        press: l10n.footFadeTimeDown,
        hold: reset,
        enabled: projection.usable(PedalButton.undo),
      ),
      PedalButton.mode: FootPedal(
        button: PedalButton.mode,
        press: l10n.actionModeExit,
      ),
      PedalButton.clear: FootPedal(
        button: PedalButton.clear,
        press: l10n.footFadeTimeUp,
        // The unit a hold switches to, as Bank names the bank it shows.
        hold: fadeUnitLabel(
          l10n,
          (durations ?? FadeDurations.defaults).unit.other,
        ),
        enabled: projection.usable(PedalButton.clear),
      ),
      PedalButton.bank: FootPedal(
        button: PedalButton.bank,
        press: l10n.footFadeBank(projection.bank == 0 ? 'B' : 'A'),
        hold: l10n.footFadeDefaultTimeShort,
      ),
    };
    const mode = InteractionMode.fade;
    return FootStage(
      key: const Key('foot_fade_view'),
      body: FootColumns(
        children: [
          for (var slot = 0; slot < 4; slot++)
            _FadeColumn(
              key: ValueKey(projection.channelAt(slot)),
              slot: slot,
              track: projection.trackAt(slot),
              projection: projection,
              name: name(projection.channelAt(slot)),
              contacts: contacts,
            ),
        ],
      ),
      strip: Stack(
        children: [
          FootStrip(pedals: strip, mode: mode, contacts: contacts),
          // Rec/Play and Stop work as in Tracks: their places are free.
          if (durations != null)
            Positioned(
              left: 24,
              top: 6,
              width: 600,
              height: FootStripCell.pressHeight,
              child: _FadeUnitRow(unit: durations.unit),
            ),
        ],
      ),
    );
  }
}

/// What the fade times count in, by its name.
class _FadeUnitRow extends StatelessWidget {
  const new({required this.unit});

  final FadeUnit unit;

  @override
  Widget build(BuildContext context) => Row(
    spacing: 20,
    children: [
      Flexible(
        child: AppText(
          context.l10n.footFadeTimeHold,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 24, color: context.stagePalette.dim),
        ),
      ),
      FadeUnitChoice(unit: unit, height: 58, fontSize: 24, padding: 24),
    ],
  );
}

class _FadeColumn extends StatelessWidget {
  const new({
    required this.slot,
    required this.track,
    required this.projection,
    required this.name,
    required this.contacts,
    super.key,
  });

  final int slot;
  final FootFadeTrack track;
  final FootFadeProjection projection;
  final String name;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final button = PedalButton.values[PedalButton.track1.index + slot];
    final timeChannel = projection.selection.timeChannel;
    final selected = track.available && timeChannel == track.channel;
    final pedal = projection.usable(button)
        ? FootPedal(
            button: button,
            press: track.target >= 1 ? l10n.footFadeOut : l10n.footFadeIn,
            hold: l10n.footFadeTimeHold,
          )
        : FootPedal(
            button: button,
            press: '',
            kind: FootPedalKind.inert,
            enabled: false,
          );
    return FootColumn(
      channel: track.channel,
      mode: InteractionMode.fade,
      pedal: pedal,
      contacts: contacts,
      selected: selected,
      body: track.available
          ? _FadeBody(
              track: track,
              unit: (projection.durations ?? FadeDurations.defaults).unit,
              name: name,
              selected: selected,
              // With the default time picked, the loops that use it show it.
              showsTime: selected || (timeChannel == null && !track.custom),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: context.stagePalette.well,
                      borderRadius: const BorderRadius.all(Radius.circular(10)),
                    ),
                  ),
                ),
                FootSoft(l10n.readoutStateEmpty, size: 26),
              ],
            ),
    );
  }
}

class _FadeBody extends StatelessWidget {
  const new({
    required this.track,
    required this.unit,
    required this.name,
    required this.selected,
    required this.showsTime,
  });

  final FootFadeTrack track;
  final FadeUnit unit;
  final String name;
  final bool selected;
  final bool showsTime;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final volume = context.select<LooperBloc, double>(
      (bloc) =>
          bloc.state.tracks
              .where((t) => t.channel == track.channel)
              .firstOrNull
              ?.volume ??
          1,
    );
    // On the Mixer's scale: 100% at half the well, 200% at the top.
    final line = (volume / 2).clamp(0.0, 1.0);
    final fill = line * track.amount.clamp(0.0, 1.0);
    final String status;
    var lit = true;
    if (track.moving) {
      status = track.target > track.amount
          ? l10n.footFadeFadingIn
          : l10n.footFadeFadingOut;
    } else if (track.amount >= 1) {
      status = l10n.footFadeFullLevel;
    } else if (track.amount <= 0) {
      status = l10n.footFadeFadedOut;
      lit = false;
    } else {
      status = l10n.footMixerPercent((track.amount * 100).round());
      lit = false;
    }
    final time = switch (track.time) {
      null => '—',
      final time => fadeTimeLabel(l10n, unit, time),
    };
    final source = track.custom
        ? l10n.footFadeCustom
        : l10n.footFadeUsesDefault;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: ColoredBox(
              color: context.stagePalette.well,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final h = constraints.maxHeight;
                  return Stack(
                    children: [
                      Positioned(
                        key: const Key('foot_fade_level'),
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: h * fill,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: context.stagePalette.meterGrey,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: h * line,
                        height: 2,
                        child: ColoredBox(color: context.stagePalette.dim),
                      ),
                      Positioned(
                        left: 12,
                        bottom: h * line + 6,
                        child: AppText(
                          l10n.footFadeMixerLevel,
                          style: TextStyle(
                            fontSize: 16,
                            color: context.stagePalette.dim,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        AppText(
          status,
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w500,
            color: lit ? context.stagePalette.ink : context.stagePalette.dim,
          ),
        ),
        if (showsTime)
          FootFigure(
            key: const Key('foot_fade_selected_time'),
            text: time,
            sub: selected
                ? '${l10n.footFadeTrackTime(name)} · $source'
                : l10n.footFadeDefaultTime,
          )
        else
          Text.rich(
            TextSpan(
              text: '$time · ',
              children: [
                TextSpan(
                  text: source,
                  style: TextStyle(color: context.stagePalette.faint),
                ),
              ],
            ),
            maxLines: 1,
            style: TextStyle(
              fontSize: 20,
              height: 1.35,
              color: context.stagePalette.dim,
            ),
          ),
      ],
    );
  }
}
