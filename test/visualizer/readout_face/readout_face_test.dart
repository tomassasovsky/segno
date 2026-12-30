import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face.dart';
import 'package:segno/visualizer/readout_face/readout_pedals_view.dart';
import 'package:segno/visualizer/readout_face/readout_time_view.dart';

import '../../helpers/helpers.dart';

const _all = ReadoutViews(
  shown: [
    ReadoutView.selectedTrack,
    ReadoutView.tracks,
    ReadoutView.time,
    ReadoutView.song,
  ],
);

const _tracks = [
  ReadoutTrack(
    channel: 0,
    name: 'Intro',
    state: 'playing',
    bars: 2,
    primary: true,
    progress: 0.5,
  ),
  ReadoutTrack(channel: 1, name: 'Verse', state: 'stopped', bars: 4),
  ReadoutTrack(channel: 2, name: 'Chorus', state: 'stopped', bars: 4),
  ReadoutTrack(channel: 3, name: 'Track 4', state: 'empty'),
  ReadoutTrack(channel: 4, name: 'Track 5', state: 'empty'),
];

void main() {
  late ValueNotifier<WaveformFrame> frame;

  setUp(() {
    frame = ValueNotifier<WaveformFrame>((
      samples: Float32List.fromList([0, 0.5, 1, 0.5]),
      progress: 0.25,
      selectedTrack: 'Intro',
    ));
  });
  tearDown(() => frame.dispose());

  Future<void> pump(
    WidgetTester tester,
    PerformanceReadout readout, {
    ReadoutView view = ReadoutView.selectedTrack,
  }) async {
    tester.view
      ..physicalSize = const Size(1024, 600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      ReadoutFace(readout: readout, frame: frame, view: view),
    );
    await tester.pumpAndSettle();
  }

  /// The Time view's drawn beat boxes.
  int boxes(WidgetTester tester) => tester
      .widgetList<Container>(
        find.descendant(
          of: find.byType(ReadoutTimeView),
          matching: find.byType(Container),
        ),
      )
      .where((box) => (box.decoration! as BoxDecoration).color != null)
      .length;

  group(ReadoutFace, () {
    testWidgets('the selected track shows its name, state and bars', (
      tester,
    ) async {
      await pump(
        tester,
        PerformanceReadout(selected: _tracks.first, tracks: _tracks),
      );
      expect(find.text('Intro'), findsOneWidget);
      expect(find.text('Playing'), findsOneWidget);
      expect(find.byKey(const Key('console_readout_crown')), findsOneWidget);
      expect(find.byKey(const Key('console_readout_waveform')), findsOneWidget);
      expect(find.byKey(const Key('readout_view_dots')), findsNothing);
    });

    testWidgets('dots show when more than one view is on', (tester) async {
      await pump(
        tester,
        PerformanceReadout(selected: _tracks.first, views: _all),
      );
      expect(find.byKey(const Key('readout_view_dots')), findsOneWidget);
    });

    testWidgets('Tracks shows the four tracks of the bank on', (tester) async {
      await pump(
        tester,
        const PerformanceReadout(tracks: _tracks, views: _all),
        view: ReadoutView.tracks,
      );
      for (final channel in [0, 1, 2, 3]) {
        expect(find.byKey(Key('readout_track_tile_$channel')), findsOneWidget);
      }
      expect(find.byKey(const Key('readout_track_tile_4')), findsNothing);
    });

    testWidgets('Time shows bar and beat, or a dash with no grid', (
      tester,
    ) async {
      await pump(
        tester,
        const PerformanceReadout(
          beat: 2,
          loopBar: 3,
          loopBars: 4,
          loopBeats: 16,
          views: _all,
        ),
        view: ReadoutView.time,
      );
      // The beat crosses 0-based; the figure counts from 1.
      expect(find.text('3.3'), findsOneWidget);
      expect(boxes(tester), 4);

      await pump(
        tester,
        const PerformanceReadout(views: _all),
        view: ReadoutView.time,
      );
      expect(find.text('—'), findsOneWidget);
    });

    testWidgets('Time gives the short last bar of a 7-beat loop its beats', (
      tester,
    ) async {
      for (final (bar, count) in [(1, 4), (2, 3)]) {
        await pump(
          tester,
          PerformanceReadout(beat: 2, loopBar: bar, loopBeats: 7, views: _all),
          view: ReadoutView.time,
        );
        expect(find.text('$bar.3'), findsOneWidget);
        expect(find.textContaining('7 beats'), findsOneWidget);
        expect(boxes(tester), count);
      }
    });

    testWidgets('every view gives a 7-beat track its beats', (tester) async {
      const track = ReadoutTrack(
        channel: 0,
        name: 'Intro',
        state: 'playing',
        beats: 7,
      );
      for (final view in [
        ReadoutView.selectedTrack,
        ReadoutView.tracks,
        ReadoutView.song,
      ]) {
        await pump(
          tester,
          const PerformanceReadout(
            selected: track,
            tracks: [track],
            song: true,
            views: ReadoutViews(
              shown: [
                ReadoutView.selectedTrack,
                ReadoutView.tracks,
                ReadoutView.song,
              ],
            ),
          ),
          view: view,
        );
        expect(find.text('7 beats'), findsOneWidget, reason: view.name);
      }
    });

    testWidgets('Song marks the section that sounds and the one queued', (
      tester,
    ) async {
      await pump(
        tester,
        const PerformanceReadout(
          tracks: _tracks,
          views: _all,
          song: true,
          songNow: 0,
          songNext: 1,
          songBarsLeft: 2,
        ),
        view: ReadoutView.song,
      );
      expect(find.byKey(const Key('readout_song_section_0')), findsOneWidget);
      expect(find.byKey(const Key('readout_song_section_1')), findsOneWidget);
      expect(find.text('2 bars left'), findsOneWidget);
      expect(find.text('NEXT'), findsOneWidget);
    });

    testWidgets('a count-in takes over whichever view is on', (tester) async {
      await pump(
        tester,
        const PerformanceReadout(countInBeatsLeft: 3, views: _all),
        view: ReadoutView.time,
      );
      expect(find.byKey(const Key('readout_countdown')), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
    });

    testWidgets('a section countdown names the switch of the queued channel, '
        'in either bank', (tester) async {
      await pump(
        tester,
        const PerformanceReadout(
          views: _all,
          song: true,
          songNext: 4,
          songBeatsLeft: 3,
        ),
        view: ReadoutView.song,
      );
      expect(find.byKey(const Key('readout_countdown')), findsOneWidget);
      expect(find.textContaining('press Track 5 again'), findsOneWidget);
    });

    for (final (wait, words) in const [
      ('start', 'Verse in'),
      ('end', 'Verse stops in'),
    ]) {
      testWidgets('the selected track counts to its $wait (SEG-201)', (
        tester,
      ) async {
        await pump(
          tester,
          PerformanceReadout(
            views: _all,
            selected: ReadoutTrack(
              channel: 1,
              name: 'Verse',
              state: 'stopped',
              wait: wait,
            ),
            waitBeatsLeft: 3,
          ),
          view: ReadoutView.time,
        );
        expect(find.text(words, findRichText: true), findsOneWidget);
        expect(find.text('3'), findsOneWidget);
        expect(find.text('beats'), findsOneWidget);
      });
    }

    testWidgets('the selected track that is due counts, not a section that '
        'waits many beats away (SEG-201)', (tester) async {
      await pump(
        tester,
        const PerformanceReadout(
          views: _all,
          song: true,
          songNext: 2,
          songBeatsLeft: 40,
          selected: ReadoutTrack(
            channel: 1,
            name: 'Verse',
            state: 'playing',
            wait: 'end',
          ),
          waitBeatsLeft: 3,
        ),
        view: ReadoutView.time,
      );
      expect(find.text('Verse stops in', findRichText: true), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
    });

    testWidgets('Tuner mode shows the note it hears', (tester) async {
      await pump(
        tester,
        const PerformanceReadout(
          mode: 'tuner',
          views: ReadoutViews(follow: true),
          tuner: ReadoutTuner(note: 'A', octave: 4, cents: 0),
        ),
      );
      expect(find.byKey(const Key('readout_tuner')), findsOneWidget);
      expect(find.textContaining('A'), findsWidgets);
    });

    group('swipes', () {
      late List<ReadoutView> settled;
      late ValueNotifier<ReadoutView> view;

      /// A host that turns the face to the view a finger settles on, as
      /// the readout screen does.
      Future<void> host(WidgetTester tester, PerformanceReadout readout) async {
        settled = [];
        view = ValueNotifier(ReadoutView.selectedTrack);
        addTearDown(view.dispose);
        tester.view
          ..physicalSize = const Size(1024, 600)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpApp(
          ValueListenableBuilder<ReadoutView>(
            valueListenable: view,
            builder: (context, on, _) => ReadoutFace(
              readout: readout,
              frame: frame,
              view: on,
              onView: (next) {
                settled.add(next);
                view.value = next;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      bool showing(String text) =>
          find.text(text).hitTestable().evaluate().isNotEmpty;

      testWidgets('the views follow the finger, and a short drag springs '
          'back', (tester) async {
        await host(
          tester,
          PerformanceReadout(
            selected: _tracks.first,
            tracks: _tracks,
            views: _all,
          ),
        );
        final gesture = await tester.startGesture(const Offset(800, 300));
        await gesture.moveBy(const Offset(-100, 0));
        await gesture.moveBy(const Offset(-100, 0));
        await tester.pump();
        // A fifth of the way: the next view shows at the right edge.
        expect(
          tester.getTopLeft(find.byKey(const Key('readout_track_tile_0'))).dx,
          lessThan(1024),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(settled, isEmpty);
        expect(find.byKey(const Key('readout_track_tile_0')), findsNothing);
      });

      testWidgets('a drag past half the width, or a fling, goes on to the '
          'next view', (tester) async {
        await host(
          tester,
          PerformanceReadout(
            selected: _tracks.first,
            tracks: _tracks,
            views: _all,
          ),
        );
        await tester.dragFrom(const Offset(900, 300), const Offset(-600, 0));
        await tester.pumpAndSettle();
        expect(settled, [ReadoutView.tracks]);

        await tester.flingFrom(
          const Offset(600, 300),
          const Offset(-150, 0),
          1500,
        );
        await tester.pumpAndSettle();
        expect(settled, [ReadoutView.tracks, ReadoutView.time]);
      });

      testWidgets('readouts that arrive during a drag do not turn the views '
          'back', (tester) async {
        final arriving = ValueNotifier(0.1);
        addTearDown(arriving.dispose);
        view = ValueNotifier(ReadoutView.selectedTrack);
        addTearDown(view.dispose);
        settled = [];
        tester.view
          ..physicalSize = const Size(1024, 600)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpApp(
          ListenableBuilder(
            listenable: Listenable.merge([view, arriving]),
            builder: (context, _) => ReadoutFace(
              readout: PerformanceReadout(
                selected: ReadoutTrack(
                  channel: 0,
                  name: 'Intro',
                  state: 'playing',
                  progress: arriving.value,
                ),
                tracks: _tracks,
                views: _all,
              ),
              frame: frame,
              view: view.value,
              onView: (next) {
                settled.add(next);
                view.value = next;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        final gesture = await tester.startGesture(const Offset(900, 300));
        for (var i = 0; i < 7; i++) {
          await gesture.moveBy(const Offset(-100, 0));
          arriving.value += 0.01;
          await tester.pump(const Duration(milliseconds: 33));
        }
        await gesture.up();
        arriving.value += 0.01;
        await tester.pump(const Duration(milliseconds: 33));
        arriving.value += 0.01;
        await tester.pumpAndSettle();
        expect(settled, [ReadoutView.tracks]);
        expect(showing('Intro'), isTrue);
        expect(find.byKey(const Key('readout_track_tile_0')), findsOneWidget);
      });

      testWidgets('the views wrap round the ends, and Song is skipped '
          'outside Song mode', (tester) async {
        await host(
          tester,
          PerformanceReadout(
            selected: _tracks.first,
            tracks: _tracks,
            views: _all,
          ),
        );
        await tester.flingFrom(
          const Offset(300, 300),
          const Offset(300, 0),
          1500,
        );
        await tester.pumpAndSettle();
        expect(settled, [ReadoutView.time]);
        expect(showing('bar . beat'), isTrue);

        await tester.flingFrom(
          const Offset(600, 300),
          const Offset(-300, 0),
          1500,
        );
        await tester.pumpAndSettle();
        expect(settled, [ReadoutView.time, ReadoutView.selectedTrack]);
      });

      testWidgets('a change no finger made slides to the view', (tester) async {
        await host(
          tester,
          PerformanceReadout(
            selected: _tracks.first,
            tracks: _tracks,
            views: _all,
          ),
        );
        view.value = ReadoutView.time;
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        // Partway: both the selected track and Time are on the board.
        expect(find.byKey(const Key('console_readout_name')), findsOneWidget);
        expect(find.byKey(const Key('readout_time_figure')), findsOneWidget);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('console_readout_name')), findsNothing);
        expect(settled, isEmpty);
      });

      testWidgets('a take-over takes no swipe', (tester) async {
        await host(
          tester,
          const PerformanceReadout(countInBeatsLeft: 2, views: _all),
        );
        await tester.flingFrom(
          const Offset(600, 300),
          const Offset(-300, 0),
          1500,
        );
        await tester.pumpAndSettle();
        expect(settled, isEmpty);
      });
    });

    group('foot modes and levels', () {
      const fade = ReadoutPedals(
        title: 'FADE MODE',
        help: 'Press a track pedal to fade that track in or out.',
        tone: ReadoutModeTone.tool,
        pedals: [
          ReadoutPedal(button: 'clear', name: 'Clear', job: 'Time +'),
          ReadoutPedal(button: 'bank', name: 'Bank', job: 'Next bank'),
          ReadoutPedal(
            button: 'undo',
            name: 'Undo',
            job: 'Time −',
            differs: true,
          ),
          ReadoutPedal(
            button: 'mode',
            name: 'Mode',
            job: 'Exit',
            differs: true,
            exit: true,
          ),
          ReadoutPedal(
            button: 'track1',
            name: 'Track 1',
            job: 'Fade Intro',
            differs: true,
          ),
          ReadoutPedal(button: 'track2', name: 'Track 2', job: ''),
        ],
      );

      testWidgets('Pedals shows the mode, its line and every pedal', (
        tester,
      ) async {
        await pump(
          tester,
          const PerformanceReadout(
            mode: 'fade',
            pedals: fade,
            views: ReadoutViews(
              shown: [ReadoutView.selectedTrack, ReadoutView.pedals],
            ),
          ),
          view: ReadoutView.pedals,
        );
        expect(find.text('FADE MODE'), findsOneWidget);
        expect(find.text(fade.help), findsOneWidget);
        expect(find.text('Time +'), findsOneWidget);
        expect(find.text('Fade Intro'), findsOneWidget);
        // A pedal with nothing to do is faded, with a dash.
        expect(
          find.descendant(
            of: find.byKey(const Key('readout_pedal_track2')),
            matching: find.text('—'),
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(const Key('readout_pedal_mode')),
                  matching: find.text('Exit'),
                ),
              )
              .style
              ?.color,
          ReadoutPalette.standard.modeTool,
        );
        expect(
          tester.widget<Text>(find.text('FADE MODE')).style?.color,
          ReadoutPalette.standard.modeTool,
        );
      });

      test('each mode tone has its chip colour, Tracks ink', () {
        expect(
          readoutModeColour(
            StagePalette.standard,
            ReadoutPalette.standard,
            ReadoutModeTone.tracks,
          ),
          StagePalette.standard.ink,
        );
        expect(
          readoutModeColour(
            StagePalette.standard,
            ReadoutPalette.standard,
            ReadoutModeTone.fx,
          ),
          ReadoutPalette.standard.modeFx,
        );
        expect(
          readoutModeColour(
            StagePalette.standard,
            ReadoutPalette.standard,
            ReadoutModeTone.custom,
          ),
          ReadoutPalette.standard.modeCustom,
        );
        expect(
          readoutModeColour(
            StagePalette.standard,
            ReadoutPalette.standard,
            ReadoutModeTone.mixer,
          ),
          ReadoutPalette.standard.modeMixer,
        );
        expect(
          readoutModeColour(
            StagePalette.standard,
            ReadoutPalette.standard,
            ReadoutModeTone.tool,
          ),
          ReadoutPalette.standard.modeTool,
        );
      });

      testWidgets('a foot mode change shows only the pedals that differ, '
          'over whichever view is on', (tester) async {
        tester.view
          ..physicalSize = const Size(1024, 600)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpApp(
          ReadoutFace(
            readout: PerformanceReadout(
              mode: 'fade',
              pedals: fade,
              selected: _tracks.first,
              tracks: _tracks,
            ),
            frame: frame,
            view: ReadoutView.selectedTrack,
            footModeChanged: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('readout_foot_mode')), findsOneWidget);
        expect(find.byKey(const Key('readout_changed_undo')), findsOneWidget);
        expect(find.byKey(const Key('readout_changed_mode')), findsOneWidget);
        expect(find.byKey(const Key('readout_changed_track1')), findsOneWidget);
        expect(find.byKey(const Key('readout_changed_clear')), findsNothing);
        expect(find.byKey(const Key('readout_changed_track2')), findsNothing);
      });

      testWidgets('Levels shows each meter, CLIP and what clipped', (
        tester,
      ) async {
        await pump(
          tester,
          const PerformanceReadout(
            views: ReadoutViews(
              shown: [ReadoutView.selectedTrack, ReadoutView.levels],
            ),
            levels: ReadoutLevels(
              inputs: [
                ReadoutMeter(name: 'Guitar', fill: 72, peak: 80),
                ReadoutMeter(name: '', fill: 96, peak: 99, clip: true),
              ],
              outputs: [ReadoutMeter(name: 'Main', fill: 70, peak: 78)],
              clipped: 'in:1',
              clippedAgo: 2,
            ),
          ),
          view: ReadoutView.levels,
        );
        expect(find.text('INPUTS'), findsOneWidget);
        expect(find.text('OUTPUTS'), findsOneWidget);
        expect(find.text('Guitar'), findsOneWidget);
        expect(find.text('Main'), findsOneWidget);
        expect(find.text('CLIP'), findsOneWidget);
        expect(find.byKey(const Key('readout_levels_clipped')), findsOneWidget);
        expect(find.textContaining('clipped 2 s ago'), findsOneWidget);
      });

      testWidgets('an unnamed odd last jack is one output', (tester) async {
        await pump(
          tester,
          const PerformanceReadout(
            views: ReadoutViews(
              shown: [ReadoutView.selectedTrack, ReadoutView.levels],
            ),
            levels: ReadoutLevels(
              outputs: [
                ReadoutMeter(name: ''),
                ReadoutMeter(name: ''),
              ],
              outputChannels: 3,
            ),
          ),
          view: ReadoutView.levels,
        );
        expect(find.text('Outputs 1–2'), findsOneWidget);
        expect(find.text('Output 3'), findsOneWidget);
      });
    });

    testWidgets('draws on the readout ground', (tester) async {
      await pump(tester, const PerformanceReadout());
      expect(
        tester
            .widgetList<ColoredBox>(find.byType(ColoredBox))
            .map((box) => box.color),
        contains(ReadoutPalette.standard.ground),
      );
    });
  });
}
