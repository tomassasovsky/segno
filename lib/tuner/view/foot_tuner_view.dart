import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_tuner.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

/// The notice for a foot Tuner press that changed nothing.
String footTunerRefusalText(AppLocalizations l10n, FootTunerRefusal refusal) =>
    switch (refusal) {
      FootTunerRefusal.limit => l10n.footTunerAtLimit,
      FootTunerRefusal.saveFailed => l10n.footTunerSaveFailed,
      FootTunerRefusal.armFailed => l10n.footTunerStartFailed,
    };

/// The Tuner foot mode on the stage (`STAGE / Tuner foot mode`): the note
/// and its needle over the full width, and the four inputs of the page in
/// the columns' places, each track pedal tuning its input.
class FootTunerView extends StatelessWidget {
  /// Creates a [FootTunerView].
  const new({super.key});

  /// The height of the reading on top.
  static const double readingHeight = 440;

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final selection = context.select<ControlCubit, FootTunerSelection>(
      (cubit) => cubit.state.footTuner,
    );
    final preferences = context.select<ControlCubit, TunerPreferences>(
      (cubit) => cubit.state.tunerPreferences,
    );
    final projection = context.select<LooperBloc, FootTunerProjection>(
      (bloc) => projectFootTuner(bloc.state, selection, preferences),
    );
    final names = context.select<InputsCubit, Map<int, String>>(
      (cubit) => cubit.state.names,
    );
    final l10n = context.l10n;
    final source = projection.hasSource
        ? l10n.inputName(names, projection.source)
        : null;
    final contacts = FootContacts(
      pressed: control.footTunerPressed,
      released: control.footTunerReleased,
      cancelled: control.footTunerCancelled,
      activate: control.activateFootTunerPedal,
    );
    final hz =
        '${SettingsRepository.tunerReferenceDefaultHz} '
        '${l10n.footTunerHzUnit}';
    FootPedal strip(FootTunerPedal pedal) => switch (pedal.role) {
      FootTunerRole.mute when source != null => FootPedal(
        button: pedal.button,
        press: projection.muted
            ? l10n.footTunerUnmuteOf(source)
            : l10n.footTunerMuteOf(source),
      ),
      FootTunerRole.referenceDown => FootPedal(
        button: pedal.button,
        press: l10n.footTunerA4Down,
        hold: hz,
      ),
      FootTunerRole.referenceUp => FootPedal(
        button: pedal.button,
        press: l10n.footTunerA4Up,
        hold: hz,
      ),
      FootTunerRole.nextPage when pedal.available => FootPedal(
        button: pedal.button,
        press: l10n.footTunerNextInputs,
      ),
      FootTunerRole.exit => FootPedal(
        button: pedal.button,
        press: l10n.actionModeExit,
      ),
      _ => FootPedal(
        button: pedal.button,
        press: '',
        kind: FootPedalKind.inert,
        enabled: false,
      ),
    };
    return FootStage(
      key: const Key('foot_tuner_view'),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          SizedBox(
            height: readingHeight,
            child: _Reading(projection: projection, source: source),
          ),
          Expanded(
            child: FootColumns(
              children: [
                for (final button in PedalBindingKey.trackButtons)
                  _InputColumn(
                    number:
                        projection.page * FootTunerProjection.pageSize +
                        button.index -
                        PedalButton.track1.index +
                        1,
                    pedal: projection[button],
                    contacts: contacts,
                  ),
              ],
            ),
          ),
        ],
      ),
      strip: FootStrip(
        mode: InteractionMode.tuner,
        contacts: contacts,
        pedals: {
          for (final button in const [
            PedalButton.recPlay,
            PedalButton.stop,
            PedalButton.undo,
            PedalButton.mode,
            PedalButton.clear,
            PedalButton.bank,
          ])
            button: strip(projection[button]),
        },
      ),
    );
  }
}

/// The reading: what is tuned and the reference on the first line, then the
/// note, the needle over its ticks, and how far off it is.
class _Reading extends StatelessWidget {
  const new({required this.projection, required this.source});

  final FootTunerProjection projection;
  final String? source;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tuner = context.watch<TunerCubit>().state;
    final source = this.source;
    final pitch = source != null && tuner.input == projection.source
        ? tuner.pitch
        : null;
    final words = pitch == null
        ? (source == null
              ? l10n.tunerNoTunableInput
              : l10n.footTunerPlayOneNote)
        : pitch.isInTune
        ? l10n.footTunerInTune
        : '${pitch.cents < 0 ? l10n.footTunerFlat : l10n.footTunerSharp}'
              ' · ${l10n.footTunerCents('${pitch.cents.abs().round()}')}';
    final noteColour = pitch != null && tuner.isStale
        ? context.stagePalette.dim
        : context.stagePalette.ink;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.stagePalette.column,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Stack(
        children: [
          if (source != null)
            PositionedDirectional(
              start: 24,
              top: 22,
              end: 400,
              child: AppText.rich(
                TextSpan(
                  children: [
                    TextSpan(text: '${l10n.footTunerTuning} '),
                    TextSpan(
                      text:
                          '$source · '
                          '${l10n.inputChannelLabel(projection.source + 1)}',
                      style: TextStyle(color: context.stagePalette.ink),
                    ),
                    TextSpan(
                      text: projection.muted
                          ? ' · ${l10n.footTunerMutedLower}'
                          : ' · ${l10n.footTunerAudibleLower}',
                    ),
                  ],
                ),
                key: const Key('foot_tuner_source_status'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 20, color: context.stagePalette.dim),
              ),
            ),
          PositionedDirectional(
            end: 24,
            top: 22,
            child: Semantics(
              key: const Key('foot_tuner_reference'),
              label:
                  '${l10n.footTunerReference} ${projection.referenceHz} '
                  '${l10n.footTunerHzUnit}',
              child: ExcludeSemantics(
                child: AppText.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: '${l10n.footTunerReference} '),
                      TextSpan(
                        text:
                            '${projection.referenceHz} '
                            '${l10n.footTunerHzUnit}',
                        style: TextStyle(color: context.stagePalette.ink),
                      ),
                    ],
                  ),
                  style: TextStyle(
                    fontSize: 20,
                    color: context.stagePalette.dim,
                  ),
                ),
              ),
            ),
          ),
          Center(
            child: Column(
              key: const Key('foot_tuner_reading'),
              mainAxisSize: MainAxisSize.min,
              spacing: 22,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    AppText(
                      pitch?.note ?? '—',
                      key: const Key('foot_tuner_note'),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 150,
                        height: 1,
                        fontWeight: FontWeight.w600,
                        color: noteColour,
                      ),
                    ),
                    if (pitch != null)
                      AppText(
                        '${pitch.octave}',
                        key: const Key('foot_tuner_octave'),
                        style: TextStyle(
                          fontSize: 56,
                          color: context.stagePalette.dim,
                        ),
                      ),
                  ],
                ),
                _Needle(cents: pitch?.cents),
                AppText(
                  words,
                  key: const Key('foot_tuner_direction'),
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w500,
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

/// Twenty-one ticks from −50 to +50 cents, a box around the in-tune
/// middle, and the needle.
class _Needle extends StatelessWidget {
  const new({required this.cents});

  final double? cents;

  static const double width = 1400;
  static const double height = 100;

  @override
  Widget build(BuildContext context) {
    final cents = this.cents;
    return SizedBox(
      key: const Key('foot_tuner_meter'),
      width: width,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var tick = 0; tick <= 20; tick++)
            Positioned(
              left: tick * width / 20 - 1,
              top: tick % 5 == 0 ? 10 : 30,
              width: 2,
              height: tick % 5 == 0 ? 80 : 40,
              child: ColoredBox(
                color: tick == 10
                    ? context.stagePalette.dim
                    : context.stagePalette.tickOn,
              ),
            ),
          Positioned(
            left: width * 0.45,
            width: width * 0.1,
            top: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  width: 2,
                  color: context.stagePalette.tickOn,
                ),
              ),
            ),
          ),
          if (cents != null)
            AnimatedPositioned(
              key: const Key('foot_tuner_needle'),
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              left: (cents.clamp(-50, 50) + 50) / 100 * width - 3,
              top: 0,
              width: 6,
              height: height,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: context.stagePalette.ink,
                  borderRadius: const BorderRadius.all(Radius.circular(3)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One input of the page in a column's place: `INPUT 1`, its name and
/// channel, and its track pedal's card (outlined while it is tuned).
class _InputColumn extends StatelessWidget {
  const new({
    required this.number,
    required this.pedal,
    required this.contacts,
  });

  /// The slot's input number, counted from 1.
  final int number;
  final FootTunerPedal pedal;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final input = pedal.input;
    final names = context.select<InputsCubit, Map<int, String>>(
      (cubit) => cubit.state.names,
    );
    final tuned = pedal.lit;
    final name = input == null ? null : l10n.inputName(names, input);
    final card = input == null
        ? null
        : FootPedal(
            button: pedal.button,
            press: tuned ? l10n.footTunerTuningCard : l10n.footTunerTune(name!),
            kind: tuned ? FootPedalKind.same : FootPedalKind.lit,
            enabled: pedal.available,
          );
    final column = Opacity(
      opacity: input == null ? 0.45 : 1,
      child: AnimatedContainer(
        duration: footSwapDuration,
        curve: Curves.easeOut,
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 24),
        decoration: BoxDecoration(
          color: context.stagePalette.column,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            width: 2,
            color: tuned ? context.stagePalette.muted : Colors.transparent,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            AppText(
              l10n.footTunerInputsOne(number).toUpperCase(),
              maxLines: 1,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.4,
                color: context.stagePalette.faint,
              ),
            ),
            Expanded(
              child: input == null
                  ? FootSoft(
                      l10n.footTunerNoInput,
                      colour: context.stagePalette.faint,
                      maxLines: 2,
                    )
                  : Align(
                      alignment: AlignmentDirectional.topStart,
                      child: FootFigure(
                        text: name!,
                        size: 40,
                        colour: tuned
                            ? context.stagePalette.ink
                            : context.stagePalette.muted,
                        sub: [
                          l10n.inputChannelLabel(input + 1),
                          if (tuned) l10n.footTunerTuningNow,
                        ].join(' · '),
                      ),
                    ),
            ),
            if (card != null)
              FootTrackCard(
                pedal: card,
                mode: InteractionMode.tuner,
                outlined: tuned,
              ),
          ],
        ),
      ),
    );
    if (card == null) return column;
    return FootPedalTarget(pedal: card, contacts: contacts, child: column);
  }
}
