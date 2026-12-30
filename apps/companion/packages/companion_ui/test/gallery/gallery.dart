import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'demo_peaks.dart';

/// The tabs of the app, as the drawing has them.
const List<CompanionTab> demoTabs = [
  (icon: CompanionIcons.mix, label: 'Mix'),
  (icon: CompanionIcons.sounds, label: 'Sounds'),
  (icon: CompanionIcons.beat, label: 'Beat'),
  (icon: CompanionIcons.words, label: 'Words'),
  (icon: CompanionIcons.songs, label: 'Songs'),
  (icon: CompanionIcons.takes, label: 'Takes'),
];

typedef DemoTrack = ({
  String name,
  double level,
  String text,
  double pan,
  String panText,
  bool muted,
  String? input,
});

/// The tracks of the drawing's first song.
const List<DemoTrack> demoTracks = [
  (
    name: 'Drums',
    level: .8,
    text: '0.0 dB',
    pan: 0,
    panText: 'Centre',
    muted: true,
    input: null,
  ),
  (
    name: 'Bass',
    level: .74,
    text: '−1.4 dB',
    pan: 0,
    panText: 'Centre',
    muted: false,
    input: null,
  ),
  (
    name: 'Guitar',
    level: .76,
    text: '−0.9 dB',
    pan: -.32,
    panText: 'L32',
    muted: false,
    input: null,
  ),
  (
    name: 'Keys',
    level: .7,
    text: '−2.3 dB',
    pan: .32,
    panText: 'R32',
    muted: false,
    input: null,
  ),
  (
    name: 'Voice',
    level: 0,
    text: '',
    pan: 0,
    panText: 'Centre',
    muted: false,
    input: 'Vocal mic',
  ),
  (
    name: 'Shaker',
    level: .58,
    text: '−5.6 dB',
    pan: .44,
    panText: 'R44',
    muted: false,
    input: null,
  ),
  (
    name: 'Lead',
    level: 0,
    text: '',
    pan: -.2,
    panText: 'L20',
    muted: false,
    input: 'Guitar',
  ),
  (
    name: 'Claps',
    level: .6,
    text: '−5.0 dB',
    pan: 0,
    panText: 'Centre',
    muted: true,
    input: null,
  ),
];

void _nothing() {}

void _ignored(Object? _) {}

/// A page of the app as the drawing has it, made of the package's widgets and
/// no more, so a picture of it can lie beside the drawing's.
class const DemoPage({
  required final int tab,
  required final Widget child,
  final bool header = true,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (context.isWide)
        CompanionTopTabs(
          label: 'Pages',
          tabs: demoTabs,
          current: tab,
          onOpen: _ignored,
          trailing: const ConsoleStatus(
            on: true,
            label: 'Segno is on',
            onTap: _nothing,
          ),
        ),
      if (header) const DemoHeader(),
      Expanded(child: child),
      if (!context.isWide)
        CompanionBottomTabs(
          label: 'Pages',
          tabs: demoTabs,
          current: tab,
          onOpen: _ignored,
        ),
    ],
  );
}

/// The song, the tempo and the button that starts the music.
class const DemoHeader({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    const tempo = CompanionStepper(
      value: '96',
      caption: 'Tap',
      lessLabel: 'Slower',
      moreLabel: 'Faster',
      onLess: _nothing,
      onMore: _nothing,
      onValue: _nothing,
      valueLabel: 'Tap the tempo',
    );
    const undo = CompanionButton.icon(
      onPressed: null,
      label: 'Undo',
      icon: CompanionIcons.undo,
    );
    const play = CompanionPlayButton(
      playing: true,
      label: 'Stop',
      onPressed: _nothing,
    );
    const before = CompanionButton.icon(
      onPressed: null,
      label: 'Song before',
      icon: CompanionIcons.back,
    );
    const after = CompanionButton.icon(
      onPressed: _nothing,
      label: 'Next song',
      icon: CompanionIcons.next,
    );
    final scale = context.scale;
    return wide
        ? Padding(
            padding: EdgeInsets.fromLTRB(scale(22), 6, scale(22), 22),
            child: const Row(
              spacing: 8,
              children: [before, _Song(), after, Spacer(), tempo, undo, play],
            ),
          )
        : const Padding(
            padding: EdgeInsets.fromLTRB(12, 0, 12, 14),
            child: Column(
              children: [
                Row(
                  children: [
                    before,
                    Expanded(child: _Song()),
                    after,
                  ],
                ),
                Row(
                  spacing: 8,
                  children: [
                    Flexible(flex: 0, child: tempo),
                    undo,
                    Expanded(child: play),
                  ],
                ),
              ],
            ),
          );
  }
}

class const _Song() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: context.isWide
        ? CrossAxisAlignment.start
        : CrossAxisAlignment.center,
    children: [
      FittedBox(
        child: Text(
          'Paper Lanterns',
          style: Theme.of(context).textTheme.headlineSmall
              ?.copyWith(fontSize: context.isWide ? null : 20),
        ),
      ),
      Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 7,
        children: [
          const StatusDot(on: true),
          Text(
            'Song 1 of 4',
            style: context.type.small.copyWith(color: context.colors.dim),
          ),
        ],
      ),
    ],
  );
}

/// The tracks: columns on a wide screen, rows on a phone.
class const DemoMix({
  required final ValueListenable<double?> playhead,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    final tracks = [
      for (final (index, track) in demoTracks.indexed)
        Expanded(
          child: _DemoTrackView(index: index, track: track, playhead: playhead),
        ),
    ];
    return Padding(
      padding: wide
          ? EdgeInsets.fromLTRB(context.scale(24), 0, context.scale(24), 18)
          : const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: wide
          ? Row(
              spacing: 7,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: tracks,
            )
          : Column(spacing: 6, children: tracks),
    );
  }
}

class const _DemoTrackView({
  required final int index,
  required final DemoTrack track,
  required final ValueListenable<double?> playhead,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    final colors = context.colors;
    final color = colors.track(index);
    final fader = track.input == null
        ? LevelFader(
            axis: wide ? Axis.vertical : Axis.horizontal,
            label: '${track.name} level',
            text: track.text,
            number: track.text.replaceFirst(' dB', ''),
            resetValue: .8,
            value: track.level,
            color: color,
            muted: track.muted,
            loop: LoopSound(
              peaks: demoPeaks[index],
              position: () => playhead.value ?? 0,
              isPlaying: playhead.value != null && !track.muted,
            ),
            onChanged: _ignored,
          )
        : DashedBox(
            radius: context.sliderLook.corner,
            child: Center(
              child: Text.rich(
                TextSpan(
                  text: track.input,
                  style: TextStyle(
                    color: colors.label,
                    fontWeight: FontWeight.w600,
                  ),
                  children: [
                    TextSpan(
                      text: ' records here',
                      style: TextStyle(
                        color: colors.dim,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                textAlign: TextAlign.center,
                style: context.type.small,
              ),
            ),
          );
    final off = track.muted || track.input != null;
    final name = CompanionTap(
      onTap: _nothing,
      toggled: !off,
      radius: 10,
      minSize: wide ? Size(44, context.scale(62)) : const Size(80, 44),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              track.name,
              style: context.type.name.copyWith(
                color: off ? colors.dim : colors.ink,
                fontSize: wide ? null : 16,
              ),
            ),
            Text(
              track.input != null
                  ? 'Empty'
                  : off
                  ? 'Muted'
                  : 'On',
              style: context.type.caption.copyWith(
                color: off ? colors.dim : color,
              ),
            ),
          ],
        ),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.column,
        borderRadius: BorderRadius.circular(context.spacing.tileCorner),
      ),
      child: wide
          ? Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Column(
                spacing: 8,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(height: context.scale(50)),
                  Expanded(child: fader),
                  PanSlider(
                    label: '${track.name} pan',
                    text: track.panText,
                    pan: track.pan,
                    color: color,
                    onChanged: _ignored,
                  ),
                  name,
                ],
              ),
            )
          : Padding(
              padding: const EdgeInsets.all(5),
              child: Row(
                spacing: 4,
                children: [
                  SizedBox(width: 80, child: name),
                  Expanded(child: SizedBox.expand(child: fader)),
                  const SizedBox(width: 52),
                ],
              ),
            ),
    );
  }
}

/// The knobs of a pedal, in their dialog.
class const DemoKnobs({super.key}) extends StatelessWidget {
  static const Color _blue = Color(0xFF2BADFF);

  @override
  Widget build(BuildContext context) => CompanionDialog(
    title: 'Four-band EQ',
    closeLabel: 'Close',
    actions: const [
      CompanionButton(
        label: 'Remove',
        icon: CompanionIcons.remove,
        ground: CompanionButtonGround.raised,
        onPressed: _nothing,
      ),
    ],
    child: Padding(
      padding: EdgeInsets.only(left: context.isWide ? context.scale(232) : 0),
      child: LayoutBuilder(
        builder: (context, box) {
          final columns = box.maxWidth ~/ context.scale(140);
          return Wrap(
            runSpacing: 18,
            children: [
              for (final (label, text, value) in const [
                ('Low', '52%', .52),
                ('Mid', '48%', .48),
                ('Mid freq', '218 Hz', .345),
                ('High', '52%', .52),
              ])
                SizedBox(
                  width: box.maxWidth / columns,
                  child: CompanionKnob(
                    label: label,
                    text: text,
                    value: value,
                    color: _blue,
                    onChanged: _ignored,
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}

/// The grid and the dock of the editor.
class const DemoDock({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final spacing = context.spacing;
    final scale = context.scale;
    final sliders = [
      Expanded(
        flex: context.isWide ? 1 : 0,
        child: LevelSlider(
          label: 'Volume',
          text: '−1.4 dB',
          value: .74,
          color: colors.track(1),
          onChanged: _ignored,
        ),
      ),
      Expanded(
        flex: context.isWide ? 1 : 0,
        child: LevelSlider(
          label: 'Pan',
          text: 'Centre',
          value: .5,
          fromMiddle: true,
          color: colors.track(1),
          onChanged: _ignored,
        ),
      ),
      Expanded(
        flex: context.isWide ? 1 : 0,
        child: LevelSlider(
          label: 'Timing',
          text: '72 ms late',
          value: .86,
          fromMiddle: true,
          color: colors.track(1),
          onChanged: _ignored,
        ),
      ),
    ];
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              const CompanionSegmented<int>(
                segments: {0: 'Loops', 1: 'Mix', 2: 'Sounds'},
                selected: 0,
                onSelected: _ignored,
              ),
              const CompanionPill(label: 'Your own sound', onPressed: _nothing),
              const CompanionButton(
                label: 'Effects off',
                icon: CompanionIcons.power,
                onPressed: _nothing,
              ),
              const CompanionButton(
                label: 'Muted',
                on: true,
                onPressed: _nothing,
              ),
              const CompanionStepper(
                value: '8 bars',
                lessLabel: 'Shorter',
                moreLabel: 'Longer',
                onLess: _nothing,
                onMore: null,
              ),
              for (final icon in const [
                CompanionIcons.redo,
                CompanionIcons.repeat,
                CompanionIcons.send,
                CompanionIcons.add,
              ])
                CompanionButton.icon(
                  label: icon.name,
                  icon: icon,
                  onPressed: _nothing,
                ),
            ],
          ),
          if (context.isWide)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final icon in CompanionIcons.values)
                  CompanionIcon(
                    icon,
                    size: icon.grid == 48 ? 48 : 26,
                    stroke: icon.grid == 48 ? 1.5 : 2,
                    color: colors.track(icon.index),
                  ),
              ],
            ),
          Expanded(
            child: Stack(
              children: [
                Column(
                  spacing: 5,
                  children: [
                    for (var track = 0; track < demoPeaks.length; track++)
                      Expanded(
                        child: Row(
                          spacing: 3,
                          children: [
                            for (var column = 0; column < 6; column++)
                              Expanded(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: (column + track) % 4 == 3
                                        ? colors.emptySquare
                                        : column == 2 && track == 1
                                        ? colors.linkedSquare(
                                            colors.track(track),
                                          )
                                        : colors.square(colors.track(track)),
                                    borderRadius: BorderRadius.circular(
                                      spacing.squareCorner,
                                    ),
                                  ),
                                  child: (column + track) % 4 == 3
                                      ? const SizedBox.expand()
                                      : WaveBars(
                                          peaks: demoPeaks[track],
                                          color: colors.track(track),
                                          loops: column == 5 ? 2 : 1,
                                        ),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
                Positioned.fill(child: Playhead(position: ValueNotifier(.3))),
              ],
            ),
          ),
          SizedBox(
            height: 120,
            child: StackedWave(
              version: 0,
              cuts: const [.25, .5],
              sharesAt: (at) => [
                for (final (track, peaks) in demoPeaks.indexed)
                  if (track < 2 || at > .25 && track < 5 || at > .5)
                    (
                      color: colors.track(track),
                      loudness: peakAt(peaks, at * 4 % 1) * .8,
                    ),
              ],
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.card,
              borderRadius: BorderRadius.circular(spacing.dockCorner),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: scale(20),
                vertical: scale(14),
              ),
              child: Flex(
                direction: context.isWide ? Axis.horizontal : Axis.vertical,
                mainAxisSize: MainAxisSize.min,
                spacing: context.isWide ? 26 : 6,
                children: sliders,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
