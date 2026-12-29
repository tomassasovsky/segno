import 'package:equatable/equatable.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/capture_count.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/beat_clock.dart';
import 'package:segno/looper/view/capture_count_words.dart';
import 'package:segno/looper/view/foot_hold_card.dart';
import 'package:segno/looper/view/live_meter.dart';
import 'package:segno/looper/view/live_playhead.dart';
import 'package:segno/looper/view/live_take.dart';
import 'package:segno/looper/view/loop_count_words.dart';
import 'package:segno/looper/view/take_bar_segments.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

/// How a pedal reads in a foot mode (`Foot modes: the rules`).
enum FootPedalKind {
  /// It does something new in this mode: a flat card in its colour.
  lit,

  /// It works as in Tracks: its slot stays empty, or in Custom an outline
  /// in a darker shade of its colour.
  same,

  /// It does nothing in this mode.
  inert,
}

/// What one pedal does in the foot mode on screen.
class FootPedal {
  /// Creates a [FootPedal].
  const new({
    required this.button,
    required this.press,
    this.hold,
    this.holdPause = Duration.zero,
    this.kind = FootPedalKind.lit,
    this.enabled = true,
    this.switched,
    this.captioned = false,
    this.centred = false,
    this.pressAvailable = true,
    this.holdAvailable = true,
    this.onBeat = false,
  });

  /// The pedal.
  final PedalButton button;

  /// What a press does, in the board's words; empty when only a hold acts.
  final String press;

  /// What a hold does, or null when it has none.
  final String? hold;

  /// How long the hold waits before its fill starts: a Clear track hold
  /// fires [ControlCubit.clearTrackPause] after the hold time.
  final Duration holdPause;

  /// How the pedal reads.
  final FootPedalKind kind;

  /// Whether a touch runs it.
  final bool enabled;

  /// What the pedal turns on and off, drawn on its card in place of [press]
  /// (which a screen reader still says); null for a pedal that switches
  /// nothing.
  final FootSwitched? switched;

  /// Whether the strip writes the pedal's name over [press] when the two are
  /// the same word, so its card has two lines as its neighbours do.
  final bool captioned;

  /// Whether [switched]'s name is in the middle of its card, as a plain
  /// pedal's words are.
  final bool centred;

  /// Whether the press would change something now. An unavailable one is
  /// drawn faint, and still takes a touch, so it can say why.
  final bool pressAvailable;

  /// The same, for the hold.
  final bool holdAvailable;

  /// Whether the press card flashes on the beat (Tempo's Tap).
  final bool onBeat;
}

/// What a pedal turns on and off (`FootFxStates`): its name, how it reads in
/// words (`On`, `Chain off`; empty when the card's fill alone says it),
/// whether it is on, and whether it is on only while the pedal is held.
typedef FootSwitched = ({String name, String state, bool on, bool held});

/// A foot mode's way into `ControlCubit`: a touch on a pedal on screen is a
/// timed contact, as a footswitch is.
class FootContacts {
  /// Creates [FootContacts].
  const new({
    required this.pressed,
    required this.released,
    required this.cancelled,
    required this.activate,
  });

  /// Admits a contact identified by its token.
  final void Function(PedalButton button, Object contact) pressed;

  /// Completes the admitted contact.
  final void Function(PedalButton button, Object contact) released;

  /// Abandons the admitted contact without its short action.
  final void Function(PedalButton button, Object contact) cancelled;

  /// Runs the pedal at once, for assistive technology.
  final void Function(PedalButton button, {bool hold}) activate;
}

/// [button]'s own colour on screen, from Setup › Pedals › Pedal colours.
/// MODE shows [mode]'s colour.
Color footPedalColour(
  BuildContext context,
  PedalButton button,
  InteractionMode mode,
) {
  final colour = context.select<ControlCubit, PedalColor?>(
    // A setup that failed to read lights the default colours.
    (cubit) => cubit.state.pedalSetupUnavailable
        ? const PedalColours().of(button)
        : cubit.state.pedalSetup.colours.of(button),
  );
  if (colour == null) return context.stagePalette.footMode(mode);
  return Color.fromARGB(255, colour.r, colour.g, colour.b);
}

/// Whether Setup › Appearance › Foot mode colours is Loop colours: the
/// loops keep their state colours and the pedal cards turn dark with an
/// outline in the pedal's colour (`FootRules`). On Pedal colours, the
/// default, the loops are grey and the cards are filled.
bool footLoopColours(BuildContext context) =>
    context.select<AppearanceCubit, bool>(
      (cubit) => cubit.state.footModeColours == FootModeColours.loopColours,
    );

/// The colour an overdub is drawn in: amber, or red when Setup › Appearance
/// › Overdub colour is Red, as the LEDs and the track columns draw it.
Color footOverdubColour(BuildContext context) =>
    context.select<AppearanceCubit, bool>(
      (cubit) => cubit.state.overdubColour == OverdubColour.red,
    )
    ? context.stagePalette.rec
    : context.stagePalette.dub;

/// How long a pedal's card or cell takes to become its next action: its
/// colours ease and its label swaps in this time (brief rule 7).
const Duration footSwapDuration = Duration(milliseconds: 160);

/// [colour] mixed with black: a solid, darker version of the same light.
Color footShade(Color colour, double k) => Color.from(
  alpha: 1,
  red: colour.r * k,
  green: colour.g * k,
  blue: colour.b * k,
);

/// The stage under the band in a foot mode: the four columns, and under them
/// the strip of the other pedals unless the mode draws none (Reverse, Peel).
class FootStage extends StatelessWidget {
  /// Creates a [FootStage].
  const new({required this.body, this.strip, super.key});

  /// The columns, or the mode's own layout of them (Sessions, Tuner).
  final Widget body;

  /// The pedal strip, or null for a mode with none.
  final Widget? strip;

  @override
  Widget build(BuildContext context) {
    final strip = this.strip;
    return DefaultTextStyle.merge(
      style: TextStyle(
        fontFamily: SurfaceTheme.displayFont,
        color: context.stagePalette.ink,
        fontWeight: FontWeight.w400,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: body,
            ),
          ),
          if (strip != null) SizedBox(height: FootStrip.height, child: strip),
        ],
      ),
    );
  }
}

/// The four columns side by side, 16 apart.
class FootColumns extends StatelessWidget {
  /// Creates a [FootColumns].
  const new({required this.children, super.key});

  /// One widget per column.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 16,
    children: [for (final child in children) Expanded(child: child)],
  );
}

/// One loop's column in a foot mode: its number, name and counts, its loop
/// bar, then what the mode draws, and the card of its track pedal when that
/// pedal does something new. A touch on the column is a press of its pedal.
class FootColumn extends StatelessWidget {
  /// Creates a [FootColumn].
  const new({
    required this.channel,
    required this.body,
    required this.mode,
    this.pedal,
    this.contacts,
    this.selected = false,
    this.dimmed = false,
    this.holdSpace = true,
    this.inputName,
    super.key,
  });

  /// The loop's channel, or the input's in the Mixer's Inputs.
  final int channel;

  /// The input's name when the column shows an input, which has no loop.
  final String? inputName;

  /// What the mode draws in the column.
  final Widget body;

  /// The foot mode, for the card's colour.
  final InteractionMode mode;

  /// The column's track pedal, or null when it has none.
  final FootPedal? pedal;

  /// Where a touch on the column goes.
  final FootContacts? contacts;

  /// The selected loop: a white edge.
  final bool selected;

  /// A loop the mode does not act on: the column at 45%.
  final bool dimmed;

  /// Whether the pedal's card keeps a hold's place when it has none.
  final bool holdSpace;

  @override
  Widget build(BuildContext context) {
    final pedal = this.pedal;
    final contacts = this.contacts;
    final column = Opacity(
      opacity: dimmed ? 0.45 : 1,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 24),
        decoration: BoxDecoration(
          color: context.stagePalette.column,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            width: 2,
            color: selected ? context.stagePalette.ink : Colors.transparent,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            if (inputName case final name?) ...[
              _InputHeader(number: channel % 4 + 1, name: name),
              SizedBox(
                height: 6,
                child: _Segments(
                  beats: const [1],
                  progress: 0,
                  fill: context.stagePalette.segment,
                ),
              ),
            ] else ...[
              FootLoopHeader(channel: channel),
              FootLoopBar(channel: channel),
            ],
            Expanded(child: body),
            if (pedal != null && pedal.kind == FootPedalKind.lit)
              FootTrackCard(pedal: pedal, mode: mode, holdSpace: holdSpace),
          ],
        ),
      ),
    );
    if (pedal == null || contacts == null) return column;
    return FootPedalTarget(pedal: pedal, contacts: contacts, child: column);
  }
}

/// A column's first line: the number, the loop's name and its counts.
class FootLoopHeader extends StatelessWidget {
  /// Creates a [FootLoopHeader].
  const new({required this.channel, super.key});

  /// The loop's channel.
  final int channel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final facts = context.select<LooperBloc, _LoopFacts>(
      (bloc) => _LoopFacts.of(bloc.state, channel),
    );
    final name = context.select<TracksCubit, String>(
      (cubit) => l10n.displayTrackName(cubit.state.nameOf(channel), channel),
    );
    final quiet = facts.empty || facts.muted;
    final length = loopCountWords(l10n, bars: facts.bars, beats: facts.beats);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: 14,
      children: [
        AppText(
          '${channel % 4 + 1}',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w500,
            color: context.stagePalette.faint,
          ),
        ),
        Expanded(
          child: AppText(
            name,
            key: Key('foot_column_name_$channel'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 34,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.5,
              color: quiet
                  ? context.stagePalette.dim
                  : context.stagePalette.ink,
            ),
          ),
        ),
        if (facts.state == TrackState.recording)
          LiveTake<CaptureCount>(
            channel: channel,
            select: (take) => take.count,
            builder: (context, count) => _LoopCounts(
              l10n.footLoopCounts(captureCountText(l10n, count), facts.layers),
            ),
          )
        else
          _LoopCounts(
            facts.empty
                ? l10n.readoutStateEmpty
                : l10n.footLoopCounts(
                    '${length.figure} ${length.unit}',
                    facts.layers,
                  ),
          ),
      ],
    );
  }
}

/// The length and layers at the end of a column's first line.
class _LoopCounts extends StatelessWidget {
  const new(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    maxLines: 1,
    style: TextStyle(fontSize: 18, color: context.stagePalette.dim),
  );
}

/// An input column's first line: its slot and the input's name.
class _InputHeader extends StatelessWidget {
  const new({required this.number, required this.name});

  final int number;
  final String name;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    spacing: 14,
    children: [
      AppText(
        '$number',
        style: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w500,
          color: context.stagePalette.faint,
        ),
      ),
      Expanded(
        child: AppText(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 34,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.5,
          ),
        ),
      ),
    ],
  );
}

/// The loop's facts a column's header and bar draw.
class _LoopFacts extends Equatable {
  const new({
    required this.empty,
    required this.muted,
    required this.layers,
    required this.bars,
    required this.beats,
    required this.tsNum,
    required this.state,
  });

  factory of(LooperState looper, int channel) {
    final track = looper.tracks.where((t) => t.channel == channel).firstOrNull;
    if (track == null) {
      return const _LoopFacts(
        empty: true,
        muted: false,
        layers: 0,
        bars: null,
        beats: null,
        tsNum: 0,
        state: TrackState.empty,
      );
    }
    final transport = looper.transport;
    final rate = looper.status.sampleRate;
    final bars = track.wholeBars(transport: transport, sampleRate: rate);
    return _LoopFacts(
      empty: !track.hasContent && !track.isCapturing,
      muted: track.muted,
      layers: track.layers,
      bars: bars,
      beats: bars == null
          ? track.wholeBeats(transport: transport, sampleRate: rate)
          : null,
      tsNum: transport.tsNum,
      state: track.state,
    );
  }

  final bool empty;
  final bool muted;
  final int layers;
  final int? bars;
  final int? beats;
  final int tsNum;
  final TrackState state;

  /// The beats each segment of the loop's bar stands for: one segment a bar,
  /// the last one short when the beats do not make whole bars. As the track
  /// column does, a longer loop shares out [TrackBarSegments.maxSegments]
  /// equal segments.
  List<int> get segments {
    const most = TrackBarSegments.maxSegments;
    final count = beats;
    if (count == null || tsNum <= 0) {
      return List.filled((bars ?? 1).clamp(1, most), 1);
    }
    final whole = count ~/ tsNum;
    final rest = count % tsNum;
    if (whole + (rest > 0 ? 1 : 0) > most) return List.filled(most, 1);
    return [...List.filled(whole, tsNum), if (rest > 0) rest];
  }

  @override
  List<Object?> get props => [empty, muted, layers, bars, beats, tsNum, state];
}

/// The loop's bar: one segment per bar, filling with the loop's playhead, or
/// the take's own while it records.
class FootLoopBar extends StatelessWidget {
  /// Creates a [FootLoopBar].
  const new({required this.channel, super.key});

  /// The loop's channel.
  final int channel;

  @override
  Widget build(BuildContext context) {
    final facts = context.select<LooperBloc, _LoopFacts>(
      (bloc) => _LoopFacts.of(bloc.state, channel),
    );
    final segments = facts.segments;
    final overdub = footOverdubColour(context);
    final Color fill;
    if (footLoopColours(context)) {
      fill = facts.muted
          ? context.stagePalette.mute
          : switch (facts.state) {
              TrackState.recording => context.stagePalette.rec,
              TrackState.overdubbing => overdub,
              TrackState.playing => context.stagePalette.play,
              TrackState.stopped => context.stagePalette.ink,
              TrackState.empty => context.stagePalette.segmentMuted,
            };
    } else {
      fill = facts.empty || facts.muted
          ? context.stagePalette.segmentMuted
          : context.stagePalette.segmentGrey;
    }
    if (facts.state == TrackState.recording) {
      return TakeBarSegments(
        channel: channel,
        colour: fill,
        height: 6,
        gap: 4,
        radius: 3,
      );
    }
    return SizedBox(
      height: 6,
      child: facts.empty
          ? _Segments(beats: segments, progress: 0, fill: fill)
          : LivePlayhead<double>(
              key: ValueKey(channel),
              select: (playhead) => playhead.track(channel),
              builder: (context, progress) =>
                  _Segments(beats: segments, progress: progress, fill: fill),
            ),
    );
  }
}

class _Segments extends StatelessWidget {
  const new({required this.beats, required this.progress, required this.fill});

  /// The beats each segment stands for, its share of the width.
  final List<int> beats;
  final double progress;
  final Color fill;

  @override
  Widget build(BuildContext context) {
    var before = 0;
    final segments = [
      for (final count in beats) (start: (before += count) - count, count),
    ];
    final position = progress * before;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        for (final (count, :start) in segments)
          Expanded(
            flex: count,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: ColoredBox(
                color: context.stagePalette.segment,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FractionallySizedBox(
                    widthFactor: ((position - start) / count).clamp(0.0, 1.0),
                    heightFactor: 1,
                    child: ColoredBox(color: fill),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The loop's level as a meter in the column's well: grey, or in the loop's
/// colours when Setup › Appearance says so.
class FootMeter extends StatelessWidget {
  /// Creates a [FootMeter].
  const new({required this.channel, this.overlay, super.key});

  /// The loop's channel.
  final int channel;

  /// Drawn over the meter (Fade's Mixer level line).
  final Widget? overlay;

  @override
  Widget build(BuildContext context) {
    final facts = context.select<LooperBloc, _LoopFacts>(
      (bloc) => _LoopFacts.of(bloc.state, channel),
    );
    final dubMeter = footOverdubColour(context) == context.stagePalette.rec
        ? context.stagePalette.meterRec
        : context.stagePalette.meterDub;
    final List<Color> colours;
    if (footLoopColours(context)) {
      colours = facts.muted
          ? context.stagePalette.meterMute
          : facts.state == TrackState.overdubbing
          ? dubMeter
          : context.stagePalette.meterPlay;
    } else {
      colours = facts.muted
          ? context.stagePalette.meterGreyMuted
          : context.stagePalette.meterGrey;
    }
    final overlay = this.overlay;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: ColoredBox(
        color: context.stagePalette.well,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (!facts.empty)
              LiveMeter<double>(
                key: ValueKey(channel),
                select: (levels) => meterPeak(levels.track(channel).peak),
                builder: (context, peak) => Align(
                  alignment: Alignment.bottomCenter,
                  child: FractionallySizedBox(
                    heightFactor: peakMeterFill(peak),
                    widthFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: colours,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ?overlay,
          ],
        ),
      ),
    );
  }
}

/// The dark well a mode draws its own view in (FX's chain, Peel's layers).
class FootPanel extends StatelessWidget {
  /// Creates a [FootPanel].
  const new({
    required this.child,
    this.selected = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
    super.key,
  });

  /// What the panel holds.
  final Widget child;

  /// Edged in grey: the loop a press acts on next.
  final bool selected;

  /// The panel's padding.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: context.stagePalette.well,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(
        width: 2,
        color: selected ? context.stagePalette.muted : Colors.transparent,
      ),
    ),
    child: child,
  );
}

/// A track pedal's card at the foot of its column (Idea 4): the press on a
/// flat card in the pedal's colour, and the hold on a dark row edged in the
/// same colour with a HOLD tag. With no hold the row's place stays empty,
/// unless [holdSpace] is off. With only a hold there is no press card.
class FootTrackCard extends StatelessWidget {
  /// Creates a [FootTrackCard].
  const new({
    required this.pedal,
    required this.mode,
    this.outlined = false,
    this.holdSpace = true,
    super.key,
  });

  /// The pedal.
  final FootPedal pedal;

  /// The foot mode.
  final InteractionMode mode;

  /// Drawn dark with an outline in its colour (a Tuner input being tuned).
  final bool outlined;

  /// Whether the hold's place stays when the pedal has no hold, so the cards
  /// of a row line up.
  final bool holdSpace;

  /// The card's height.
  static const double cardHeight = 80;

  /// The hold row's height.
  static const double holdHeight = 52;

  @override
  Widget build(BuildContext context) {
    final colour = footPedalColour(context, pedal.button, mode);
    final ringed = !outlined && footLoopColours(context);
    final hold = pedal.hold;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (pedal.switched case final switched?)
          _Available(
            available: pedal.pressAvailable,
            child: FootSwitchedCard(
              switched,
              key: Key('foot_card_${pedal.button.name}'),
              colour: colour,
              height: cardHeight,
              centred: pedal.centred,
            ),
          )
        else if (pedal.press.isNotEmpty)
          _Available(
            available: pedal.pressAvailable,
            child: AnimatedContainer(
              key: Key('foot_card_${pedal.button.name}'),
              duration: footSwapDuration,
              curve: Curves.easeOut,
              height: cardHeight,
              decoration: BoxDecoration(
                color: outlined || ringed
                    ? context.stagePalette.cellDark
                    : colour,
                borderRadius: BorderRadius.circular(14),
                border: outlined
                    ? Border.all(width: 2, color: footShade(colour, 0.55))
                    : ringed
                    ? Border.all(width: 2, color: colour)
                    : null,
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Under the words, so they stay as they are.
                  if (pedal.onBeat)
                    BeatFlash(
                      colour: outlined || ringed
                          ? colour
                          : context.stagePalette.ink,
                      radius: outlined || ringed ? 12 : 14,
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Center(
                      child: FootSwap(
                        child: _CardWords(
                          pedal.press,
                          key: ValueKey(pedal.press),
                          style: TextStyle(
                            fontSize: 32,
                            fontWeight: FontWeight.w800,
                            color: outlined
                                ? context.stagePalette.soft
                                : ringed
                                ? context.stagePalette.ink
                                : context.stagePalette.onCard,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (hold != null || holdSpace)
          SizedBox(
            height: holdHeight,
            child: hold == null
                ? null
                : _Available(
                    available: pedal.holdAvailable,
                    child: FootHoldCard(
                      button: pedal.button,
                      text: hold,
                      colour: colour,
                      size: FootHoldSize.track,
                      pause: pedal.holdPause,
                    ),
                  ),
          ),
      ],
    );
  }
}

/// A pedal's press or hold: faint while it would change nothing.
class _Available extends StatelessWidget {
  const new({required this.available, required this.child});

  final bool available;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: available ? 1 : 0.35,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : footSwapDuration,
    curve: Curves.easeOut,
    child: child,
  );
}

/// A card's action, whole: one line, set smaller down to 24 when it is wider
/// than the card, and on two lines when it still is.
class _CardWords extends StatelessWidget {
  const new(
    this.text, {
    required this.style,
    this.align = TextAlign.center,
    this.oneLine = false,
    super.key,
  });

  final String text;
  final TextStyle style;
  final TextAlign align;

  /// Whether they stay on one line, smaller than 24 if they must.
  final bool oneLine;

  static const double _smallest = 24;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      final fits = width <= constraints.maxWidth;
      if (oneLine && !fits) {
        // Scaled whole: a smaller font would be enlarged again by Large text.
        return FittedBox(
          fit: BoxFit.scaleDown,
          alignment: switch (align) {
            TextAlign.start => AlignmentDirectional.centerStart,
            TextAlign.end => AlignmentDirectional.centerEnd,
            _ => Alignment.center,
          },
          child: AppText(text, maxLines: 1, style: style),
        );
      }
      final size = fits
          ? style.fontSize!
          : (style.fontSize! * constraints.maxWidth / width).floorToDouble();
      return AppText(
        text,
        maxLines: size < _smallest ? 2 : 1,
        textAlign: align,
        overflow: TextOverflow.ellipsis,
        style: size < _smallest
            ? style.copyWith(fontSize: _smallest, height: 1.15)
            : style.copyWith(fontSize: size),
      );
    },
  );
}

/// A pedal's card when it turns something on and off (`FootFxStates`): the
/// name at the start, On or Off at the end, or the name alone when it has no
/// state in words. Filled in the pedal's colour when
/// it is on and outlined in it when it is not. On Loop colours the cards stay
/// dark, an off one outlined in a darker shade, except the choice in force
/// (the name alone, not held): it still fills, as nothing else says it is on.
class FootSwitchedCard extends StatelessWidget {
  /// Creates a [FootSwitchedCard].
  const new(
    this.switched, {
    required this.colour,
    required this.height,
    this.size = 32,
    this.radius = 14,
    this.label,
    this.centred = false,
    super.key,
  });

  /// What it says.
  final FootSwitched switched;

  /// The pedal's colour.
  final Color colour;

  /// The card's height.
  final double height;

  /// The words' size.
  final double size;

  /// The corners.
  final double radius;

  /// The pedal's own name over the rest, as the strip's other pedals say it;
  /// null in a column, whose head names it.
  final String? label;

  /// Whether the name is in the middle instead of at the start.
  final bool centred;

  /// The widest the state is drawn, so a long one leaves the name its room.
  static const double _stateWidth = 150;

  @override
  Widget build(BuildContext context) {
    final on = switched.on;
    final loopColours = footLoopColours(context);
    // The choice in force has no On in words, so it fills on Loop colours too.
    // A held card with no state is an action, not a choice.
    final choice = switched.state.isEmpty && !switched.held;
    final filled = on && (!loopColours || choice);
    final (Color fill, Color edge, Color ink) = switch ((loopColours, on)) {
      _ when filled => (colour, colour, context.stagePalette.onCard),
      (false, _) => (context.stagePalette.column, colour, colour),
      (true, true) => (
        context.stagePalette.cellDark,
        colour,
        context.stagePalette.ink,
      ),
      (true, false) => (
        context.stagePalette.cellDark,
        footShade(colour, 0.55),
        context.stagePalette.soft,
      ),
    };
    final label = this.label;
    final style = TextStyle(
      fontSize: size,
      // In the strip, the line and the gap of [FootStripCell]'s own card, so
      // the two cards' words are level.
      height: label == null ? 1.2 : 1.1,
      fontWeight: FontWeight.w800,
      color: ink,
    );
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : footSwapDuration,
      curve: Curves.easeOut,
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(width: 3, color: edge),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: label == null ? 0 : 1,
        children: [
          if (label != null)
            AppText(
              label.toUpperCase(),
              maxLines: 1,
              style: style.copyWith(
                fontSize: 13,
                height: 1.2,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
              ),
            ),
          FootSwap(
            // One nudge for both words, or capitals sit lower than the rest.
            child: AppTextOptics(
              key: ValueKey(switched),
              opticalOffset: label == null
                  ? appTextOpticalOffsetFor(switched.name)
                  : Offset.zero,
              child: Row(
                spacing: 12,
                children: [
                  if (switched.held)
                    AppText(
                      context.l10n.footHoldTag,
                      maxLines: 1,
                      style: style.copyWith(fontSize: 18, letterSpacing: 1),
                    ),
                  Expanded(
                    child: _CardWords(
                      switched.name,
                      align: centred ? TextAlign.center : TextAlign.start,
                      oneLine: label != null,
                      style: style,
                    ),
                  ),
                  if (switched.state.isNotEmpty)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: _stateWidth),
                      child: _CardWords(
                        switched.state,
                        align: TextAlign.end,
                        oneLine: label != null,
                        style: style,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The other six pedals under the columns, in console order: Rec/Play,
/// Stop, Undo and Mode from the front row, then Clear and Bank after a
/// divider. A pedal that works as in Tracks or does nothing leaves its slot
/// empty, except in Custom ([full]), which shows every pedal.
class FootStrip extends StatelessWidget {
  /// Creates a [FootStrip].
  const new({
    required this.pedals,
    required this.mode,
    required this.contacts,
    this.full = false,
    super.key,
  });

  /// The strip's height.
  /// 144: a 64 press card, 6, a 46 hold card, inside 6 above and 16
  /// below.
  static const double height = 144;

  /// What each of the six pedals does.
  final Map<PedalButton, FootPedal> pedals;

  /// The foot mode, MODE's colour.
  final InteractionMode mode;

  /// Where a touch goes.
  final FootContacts contacts;

  /// Show pedals that work as in Tracks too (Custom).
  final bool full;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 24,
        children: [
          Expanded(
            child: _StripSlot(
              pedal: pedals[PedalButton.recPlay],
              mode: mode,
              contacts: contacts,
              full: full,
            ),
          ),
          Expanded(
            child: _StripSlot(
              pedal: pedals[PedalButton.stop],
              mode: mode,
              contacts: contacts,
              full: full,
            ),
          ),
          Expanded(
            child: _StripSlot(
              pedal: pedals[PedalButton.undo],
              mode: mode,
              contacts: contacts,
              full: full,
            ),
          ),
          Expanded(
            child: _StripSlot(
              pedal: pedals[PedalButton.mode],
              mode: mode,
              contacts: contacts,
              full: full,
            ),
          ),
          SizedBox(
            width: 1,
            height: height - 22,
            child: ColoredBox(color: context.stagePalette.segment),
          ),
          Expanded(
            child: _StripSlot(
              pedal: pedals[PedalButton.clear],
              mode: mode,
              contacts: contacts,
              full: full,
            ),
          ),
          Expanded(
            child: _StripSlot(
              pedal: pedals[PedalButton.bank],
              mode: mode,
              contacts: contacts,
              full: full,
            ),
          ),
        ],
      ),
    );
  }
}

/// One place in the strip: the pedal's cell, or empty when the pedal works
/// as in Tracks or does nothing (outside Custom).
class _StripSlot extends StatelessWidget {
  const new({
    required this.pedal,
    required this.mode,
    required this.contacts,
    required this.full,
  });

  final FootPedal? pedal;
  final InteractionMode mode;
  final FootContacts contacts;
  final bool full;

  @override
  Widget build(BuildContext context) {
    final pedal = this.pedal;
    if (pedal == null || (!full && pedal.kind != FootPedalKind.lit)) {
      return const SizedBox.shrink();
    }
    return FootPedalTarget(
      pedal: pedal,
      contacts: contacts,
      child: FootStripCell(pedal: pedal, mode: mode),
    );
  }
}

/// One pedal in the strip, two cards like a track pedal's: the press
/// (its name small over the action) and under it the Hold, or the Hold's
/// empty place.
class FootStripCell extends StatelessWidget {
  /// Creates a [FootStripCell].
  const new({required this.pedal, required this.mode, super.key});

  /// The press card's height.
  static const double pressHeight = 64;

  /// The pedal.
  final FootPedal pedal;

  /// The foot mode.
  final InteractionMode mode;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colour = footPedalColour(context, pedal.button, mode);
    final lit =
        pedal.kind == FootPedalKind.lit || pedal.button == PedalButton.mode;
    final same = !lit && pedal.kind == FootPedalKind.same;
    // With only a hold to do, the press card is an outline with the pedal's
    // name.
    final ringed = lit && (footLoopColours(context) || pedal.press.isEmpty);
    final (Color fg, Color sub, Color edge) = ringed
        ? (context.stagePalette.ink, context.stagePalette.muted, colour)
        : lit
        ? (context.stagePalette.onCard, context.stagePalette.onCard, colour)
        : same
        ? (
            context.stagePalette.soft,
            context.stagePalette.muted,
            footShade(colour, 0.55),
          )
        : (
            context.stagePalette.faint,
            context.stagePalette.faint,
            context.stagePalette.cellInert,
          );
    final name = footPedalName(l10n, pedal.button);
    final hold = pedal.hold;
    final words = TextStyle(
      fontSize: 26,
      height: 1.1,
      fontWeight: FontWeight.w700,
      color: fg,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        if (pedal.switched case final switched?)
          FootSwitchedCard(
            switched,
            key: Key('foot_cell_${pedal.button.name}'),
            colour: colour,
            height: pressHeight,
            size: 26,
            radius: 12,
            label: name,
            centred: pedal.centred,
          )
        else
          _Available(
            available: pedal.pressAvailable,
            child: AnimatedContainer(
              key: Key('foot_cell_${pedal.button.name}'),
              height: pressHeight,
              duration: footSwapDuration,
              curve: Curves.easeOut,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: lit && !ringed ? colour : context.stagePalette.cellDark,
                borderRadius: BorderRadius.circular(12),
                border: lit && !ringed
                    ? null
                    : Border.all(width: 2, color: edge),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 1,
                children: [
                  if (pedal.captioned ||
                      name.toLowerCase() != pedal.press.toLowerCase())
                    AppText(
                      name.toUpperCase(),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                        color: sub,
                      ),
                    ),
                  if (pedal.press.isNotEmpty)
                    FootSwap(
                      // No nudge for capitals: every button's words are level.
                      child: AppTextOptics(
                        key: ValueKey(pedal.press),
                        opticalOffset: Offset.zero,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: AppText(
                                  pedal.press,
                                  maxLines: 1,
                                  style: words,
                                ),
                              ),
                            ),
                            // Words set smaller to fit keep the whole line, so
                            // the caption over them stays level too.
                            AppText('', style: words),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        SizedBox(
          height: FootHoldSize.row.height,
          child: hold == null
              ? null
              : _Available(
                  available: pedal.holdAvailable,
                  child: FootHoldCard(
                    button: pedal.button,
                    text: hold,
                    colour: edge,
                    size: FootHoldSize.row,
                    pause: pedal.holdPause,
                    textColour: lit
                        ? context.stagePalette.ink
                        : context.stagePalette.soft,
                  ),
                ),
        ),
      ],
    );
  }
}

/// A pedal's name as the strip writes it over its action.
String footPedalName(AppLocalizations l10n, PedalButton button) =>
    switch (button) {
      PedalButton.recPlay => l10n.footPedalRecPlay,
      PedalButton.stop => l10n.footPedalStop,
      PedalButton.undo => l10n.footPedalUndo,
      PedalButton.mode => l10n.footPedalMode,
      PedalButton.clear => l10n.footPedalClear,
      PedalButton.bank => l10n.footPedalBank,
      PedalButton.track1 ||
      PedalButton.track2 ||
      PedalButton.track3 ||
      PedalButton.track4 => l10n.footPedalTrack(
        button.index - PedalButton.track1.index + 1,
      ),
    };

/// Takes a touch on a pedal drawn on screen as a contact of that pedal:
/// a press, a release or a cancel, each with its own token, so a hold
/// times as it does on the console. Enter and Space press it from the
/// keyboard; a screen reader's tap and long press run it at once.
class FootPedalTarget extends StatefulWidget {
  /// Creates a [FootPedalTarget].
  const new({
    required this.pedal,
    required this.contacts,
    required this.child,
    super.key,
  });

  /// The pedal.
  final FootPedal pedal;

  /// Where the contact goes.
  final FootContacts contacts;

  /// What is drawn.
  final Widget child;

  @override
  State<FootPedalTarget> createState() => _FootPedalTargetState();
}

class _FootPedalTargetState extends State<FootPedalTarget> {
  ({Object source, Object token})? _contact;
  bool _focused = false;

  /// Down at once on a contact, back over 150 ms when it ends (rule 10:
  /// touch feedback as on iOS, no ink).
  static const Duration _release150 = Duration(milliseconds: 150);

  void _press(Object source) {
    if (_contact != null || !widget.pedal.enabled) return;
    final token = Object();
    setState(() => _contact = (source: source, token: token));
    widget.contacts.pressed(widget.pedal.button, token);
  }

  void _release(Object source) {
    final contact = _contact;
    if (contact == null || contact.source != source) return;
    setState(() => _contact = null);
    widget.contacts.released(widget.pedal.button, contact.token);
  }

  void _cancel([Object? source, bool disposing = false]) {
    final contact = _contact;
    if (contact == null || (source != null && contact.source != source)) return;
    if (disposing) {
      _contact = null;
    } else {
      setState(() => _contact = null);
    }
    widget.contacts.cancelled(widget.pedal.button, contact.token);
  }

  @override
  void didUpdateWidget(FootPedalTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.pedal.enabled) _cancel();
  }

  @override
  void dispose() {
    _cancel(null, true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pedal = widget.pedal;
    final button = pedal.button;
    return Semantics(
      button: true,
      enabled: pedal.enabled,
      label: pedal.press.isEmpty ? pedal.hold : pedal.press,
      hint: pedal.press.isEmpty ? null : pedal.hold,
      onTap: pedal.enabled && pedal.press.isNotEmpty
          ? () => widget.contacts.activate(button)
          : null,
      onLongPress: pedal.enabled && pedal.hold != null
          ? () => widget.contacts.activate(button, hold: true)
          : null,
      child: Focus(
        canRequestFocus: pedal.enabled,
        onFocusChange: (focused) {
          setState(() => _focused = focused);
          if (!focused) _cancel();
        },
        onKeyEvent: (_, event) {
          if (!pedal.enabled ||
              (event.logicalKey != LogicalKeyboardKey.enter &&
                  event.logicalKey != LogicalKeyboardKey.space)) {
            return KeyEventResult.ignored;
          }
          if (event is KeyDownEvent) _press(event.logicalKey);
          if (event is KeyUpEvent) _release(event.logicalKey);
          return KeyEventResult.handled;
        },
        child: Listener(
          key: Key('foot_pedal_${button.name}'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            if (event.buttons == kPrimaryButton) _press(event.pointer);
          },
          onPointerUp: (event) => _release(event.pointer),
          onPointerCancel: (event) => _cancel(event.pointer),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                width: 3,
                color: _focused
                    ? context.stagePalette.focus
                    : Colors.transparent,
              ),
            ),
            // The board draws no pressed fill: the content dims to 40 %.
            child: AnimatedOpacity(
              opacity: _contact == null ? 1 : 0.4,
              duration: _contact == null ? _release150 : Duration.zero,
              curve: Curves.easeOut,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// A mode's big figure with a soft line under it (`big` on the boards):
/// the Mixer's gain, Fade's time, Multiply's length.
class FootFigure extends StatelessWidget {
  /// Creates a [FootFigure].
  const new({
    required this.text,
    this.sub,
    this.size = 56,
    this.colour,
    super.key,
  });

  /// The figure.
  final String text;

  /// The line under it, or null.
  final String? sub;

  /// The figure's size.
  final double size;

  /// The figure's colour, or null for the usual one.
  final Color? colour;

  @override
  Widget build(BuildContext context) {
    final sub = this.sub;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        AppText(
          text,
          maxLines: 1,
          style: TextStyle(
            fontSize: size,
            height: 1,
            fontWeight: FontWeight.w600,
            letterSpacing: -1,
            color: colour ?? context.stagePalette.ink,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        if (sub != null && sub.isNotEmpty) FootSoft(sub),
      ],
    );
  }
}

/// Quiet words in a column (`soft` on the boards): 22, grey.
class FootSoft extends StatelessWidget {
  /// Creates a [FootSoft].
  const new(this.text, {this.size = 22, this.colour, this.maxLines, super.key});

  /// The words.
  final String text;

  /// Their size.
  final double size;

  /// Their colour, or null for the usual one.
  final Color? colour;

  /// At most this many lines, or null for any.
  final int? maxLines;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    maxLines: maxLines,
    overflow: maxLines == null ? null : TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: size,
      height: 1.35,
      color: colour ?? context.stagePalette.dim,
    ),
  );
}
