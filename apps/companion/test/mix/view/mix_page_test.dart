import 'dart:async';
import 'dart:typed_data';

import 'package:companion/common/small_pedals.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/mix/view/channel_strip.dart';
import 'package:companion/mix/view/track_strip.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_art/pedal_art.dart';

import '../../connect/test_console.dart';
import '../../helpers/helpers.dart';
import '../../outputs/routing.dart';
import '../../playing/playing_songs.dart';
import '../mix_console.dart';

class _MockGoRouter extends Mock implements GoRouter;

const Size _tablet = Size(1194, 834);
const Size _phone = Size(390, 844);

/// The pretend console, beside which somebody else turns something.
class _SharedConsole extends TestConsole {
  new() : super(isKnown: true);

  final _SharedLinkClient _shared = _SharedLinkClient();

  @override
  _SharedLinkClient get link => _shared;
}

class _SharedLinkClient extends TestLinkClient {
  final StreamController<ServerMessage> _messages = StreamController();
  int _revision = 0;

  /// The console says that the track at [channel] has [track] now.
  void say(int channel, TrackInfo track) => _messages.add(
    Patch(revision: _revision, state: {StateKeys.track(channel): track}),
  );

  @override
  Future<ConsoleLink> open(
    ConsoleAccess access, {
    required ClientHello hello,
  }) async {
    final link = await super.open(access, hello: hello);
    link.messages.listen((message) {
      if (message case Snapshot(:final revision)) _revision = revision;
      _messages.add(message);
    }, onDone: _messages.close);
    return _SharedLink(link, _messages.stream);
  }
}

class _SharedLink implements ConsoleLink {
  new(this._link, this.messages);

  final ConsoleLink _link;

  @override
  final Stream<ServerMessage> messages;

  @override
  void send(ClientMessage message) => _link.send(message);

  @override
  Future<LinkEnd> get done => _link.done;

  @override
  Future<void> close() => _link.close();
}

void main() {
  group(MixPage, () {
    // The harness's own face is twice as wide, and nothing would fit.
    setUpAll(loadScreenshotFonts);

    late MixConsole console;
    late _MockGoRouter router;

    setUp(() {
      router = _MockGoRouter();
      console = MixConsole()
        ..rig()
        ..transport()
        ..sessions(drawnSessions, current: 's1')
        ..nameInputs({0: 'Vocal mic', 1: 'Guitar'})
        ..route();
      for (var channel = 0; channel < 8; channel++) {
        console.mixTrack(channel);
      }
    });

    Future<void> pumpPage(
      WidgetTester tester, {
      Size size = _tablet,
      Locale? locale,
      ConsoleRepository? linked,
    }) async {
      tester.useScreen(size);
      final songs = await songsWith();
      addTearDown(() => tester.pump(const Duration(seconds: 1)));
      await tester.pumpApp(
        InheritedGoRouter(
          goRouter: router,
          child: BlocProvider(
            create: (_) =>
                PlayingCubit(console: linked ?? console, songs: songs),
            child: const MixPage(),
          ),
        ),
        locale: locale,
        repositories: TestRepositories(
          console: linked ?? console,
          songs: songs,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    Finder strip(int channel) => find.byWidgetPredicate(
      (widget) => widget is TrackStrip && widget.channel == channel,
    );
    Finder inStrip(int channel, Finder finder) =>
        find.descendant(of: strip(channel), matching: finder);
    LevelFader fader(WidgetTester tester, int channel) =>
        tester.widget(inStrip(channel, find.byType(LevelFader)));

    testWidgets('has a column with a pan for each track on a tablet', (
      tester,
    ) async {
      console
        ..mixTrack(1, name: 'Bass', pan: -.32)
        ..mixTrack(2, name: 'Keys', gain: 0);
      await pumpPage(tester);

      expect(find.byType(TrackStrip), findsNWidgets(8));
      expect(inStrip(1, find.text('Bass')), findsOneWidget);
      expect(inStrip(1, find.text('0.0')), findsOneWidget);
      expect(inStrip(1, find.text('L32')), findsOneWidget);
      expect(inStrip(2, find.text('Off')), findsOneWidget);
      expect(tester.getTopLeft(strip(1)).dy, tester.getTopLeft(strip(0)).dy);
    });

    testWidgets('has a row without a pan for each track on a phone', (
      tester,
    ) async {
      await pumpPage(tester, size: _phone);

      expect(find.byType(TrackStrip), findsNWidgets(8));
      expect(find.byType(PanSlider), findsNothing);
      expect(tester.getTopLeft(strip(1)).dx, tester.getTopLeft(strip(0)).dx);
    });

    for (final (name, size) in const [('tablet', _tablet), ('phone', _phone)]) {
      testWidgets('leads to the table of the outputs on a $name', (
        tester,
      ) async {
        await pumpPage(tester, size: size);
        await tester.tap(find.byType(OutputsButton));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(OutputsTableDialog), findsOneWidget);

        // Its interface is gone, and the outputs with it.
        console.route(outputs: const []);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(OutputsTableDialog), findsNothing);
        expect(find.text('Outputs'), findsNothing);
      });
    }

    testWidgets('lets the rows scroll where they would get too low', (
      tester,
    ) async {
      await pumpPage(tester, size: const Size(800, 380));
      expect(tester.takeException(), isNull);

      await tester.drag(find.byType(ListView), const Offset(0, -1000));
      await tester.pump();

      expect(strip(7).hitTestable(), findsOneWidget);
    });

    for (final (name, size) in const [
      ('tablet', _tablet),
      ('small tablet', Size(1024, 768)),
      ('phone', _phone),
    ]) {
      testWidgets('cuts no text at a scale of 1.3 on a $name', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        console
          ..mixTrack(0, state: TrackState.recording)
          ..mixTrack(1, muted: true)
          ..mixTrack(2, state: TrackState.empty, inputs: [0])
          ..mixTrack(3, state: TrackState.empty, inputs: [0, 1]);

        await pumpPage(tester, size: size, locale: const Locale('es'));

        expect(clippedTexts(tester), isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('builds only the column of a drag again', (tester) async {
      await pumpPage(tester);
      final rebuilt = <Widget>{};
      debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element.widget);
      addTearDown(() => debugOnRebuildDirtyWidget = null);

      final finger = await tester.startGesture(
        tester.getCenter(inStrip(1, find.byType(LevelFader))),
      );
      await finger.moveBy(const Offset(0, 40));
      await tester.pump();
      rebuilt.clear();
      await finger.moveBy(const Offset(0, 40));
      await tester.pump();

      expect(rebuilt.whereType<TrackStrip>().map((strip) => strip.channel), [
        1,
      ]);
      expect(rebuilt.whereType<MixView>(), isEmpty);
      expect(rebuilt.whereType<PlayingScaffold>(), isEmpty);
      debugOnRebuildDirtyWidget = null;
      await finger.up();
      await tester.pump();
    });

    testWidgets('eight fingers move eight faders', (tester) async {
      await pumpPage(tester);
      final before = [
        for (var channel = 0; channel < 8; channel++)
          fader(tester, channel).value,
      ];

      final fingers = [
        for (var channel = 0; channel < 8; channel++)
          await tester.startGesture(
            tester.getCenter(inStrip(channel, find.byType(LevelFader))),
            pointer: channel + 1,
          ),
      ];
      for (final finger in fingers) {
        await finger.moveBy(const Offset(0, 10));
      }
      for (final (channel, finger) in fingers.indexed) {
        await finger.moveBy(Offset(0, 10.0 * (channel + 1)));
      }
      await tester.pump();

      final moved = [
        for (var channel = 0; channel < 8; channel++)
          before[channel] - fader(tester, channel).value,
      ];
      expect(moved, everyElement(greaterThan(0)));
      expect(moved, [...moved]..sort());
      expect(moved.toSet(), hasLength(8));
      for (final finger in fingers) {
        await finger.up();
      }
      expect(console.holds, hasLength(8));
      expect(console.holds.every((hold) => hold.released), isTrue);
    });

    testWidgets('keeps the value of the finger while the console says others', (
      tester,
    ) async {
      final shared = _SharedConsole();
      final repository = shared.repository;
      unawaited(repository.load());
      await tester.pump(const Duration(seconds: 1));
      await pumpPage(tester, linked: repository);
      TrackInfo bass() => repository.value(StateKeys.track(1))!;
      void saysSomeoneElse(double gain) => shared.link.say(
        1,
        TrackInfo(
          name: 'Theirs',
          state: TrackState.playing,
          gain: gain,
          pan: 0,
          muted: false,
          parked: false,
          inputs: const [],
          locked: false,
          looks: const [],
        ),
      );
      expect(bass().name, 'Bass');

      final finger = await tester.startGesture(
        tester.getCenter(inStrip(1, find.byType(LevelFader))),
      );
      await finger.moveBy(const Offset(0, 10));
      await finger.moveBy(const Offset(0, 60));
      await tester.pump();
      final held = fader(tester, 1).value;
      saysSomeoneElse(.01);
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump();

      expect(find.text('Theirs'), findsOneWidget);
      expect(fader(tester, 1).value, held);

      await finger.up();
      await tester.pump(const Duration(seconds: 1));
      saysSomeoneElse(.01);
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump();
      expect(fader(tester, 1).text, '−40.0 dB');
      await shared.close(tester);
    });

    testWidgets('takes the colour of a muted track away', (tester) async {
      console.mixTrack(1, muted: true);
      await pumpPage(tester);

      Color colorOf(int channel) => tester
          .widget<PanSlider>(inStrip(channel, find.byType(PanSlider)))
          .color;
      final colors = tester.element(inStrip(1, find.byType(PanSlider))).colors;
      expect(colorOf(0), colors.track(0));
      expect(colorOf(1), colors.muted);
    });

    testWidgets('sets a pan, and the middle on a double tap', (tester) async {
      console.mixTrack(0, pan: .5);
      await pumpPage(tester);

      final pan = inStrip(0, find.byType(PanSlider));
      await tester.tap(pan);
      await tester.tap(pan);
      await tester.pump();

      expect(console.holds.single.turned, const [
        SetTrackPan(channel: 0, pan: 0),
      ]);
      expect(console.holds.single.released, isTrue);
    });

    testWidgets('sets a level to 0 dB on a double tap', (tester) async {
      console.mixTrack(0, gain: .2);
      await pumpPage(tester);

      final level = inStrip(0, find.byType(LevelFader));
      await tester.tap(level);
      await tester.tap(level);
      await tester.pump();

      expect(inStrip(0, find.text('0.0')), findsOneWidget);
    });

    testWidgets('mutes a track by its name', (tester) async {
      await pumpPage(tester);

      await tester.tap(find.text('Track 1'));

      expect(console.muteSwitches, [0]);
    });

    testWidgets(
      'draws a track that Stop silenced as one that is on, and still',
      (tester) async {
        console.clock.loops[0] = const LoopAnchor(
          at: 0,
          position: .4,
          lapMicros: 1000000,
        );
        console.clock.pictures[0] = Uint8List(8);
        console
          ..mixTrack(0, muted: true, parked: true)
          ..mixTrack(1, muted: true);
        await pumpPage(tester);

        expect(fader(tester, 0).muted, isFalse);
        expect(fader(tester, 0).loop!.isPlaying, isFalse);
        expect(inStrip(0, find.text('On')), findsOneWidget);
        expect(fader(tester, 1).muted, isTrue);
        expect(inStrip(1, find.text('Muted')), findsOneWidget);
      },
    );

    testWidgets('cannot mute a track that records', (tester) async {
      console.mixTrack(0, state: TrackState.recording);
      await pumpPage(tester);

      expect(find.text('Recording'), findsOneWidget);
      await tester.tap(find.text('Track 1'));
      expect(console.sent, isEmpty);
    });

    testWidgets('runs the loop where the music is, from its own anchor', (
      tester,
    ) async {
      console.clock.pictures[0] = Uint8List(8);
      console.clock.loops[0] = const LoopAnchor(
        at: 0,
        position: .25,
        lapMicros: 1000000,
      );
      await pumpPage(tester);
      expect(fader(tester, 0).loop!.position(), .25);
      expect(tester.hasRunningAnimations, isTrue);

      console.clock.now = 500000;
      await tester.pump(const Duration(milliseconds: 16));
      expect(fader(tester, 0).loop!.position(), .75);

      console.clock
        ..loops.clear()
        ..tell();
      await tester.pumpAndSettle();
      expect(fader(tester, 0).loop, isNull);
    });

    testWidgets('moves nothing through the loops with reduced motion', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      console.clock.loops[0] = const LoopAnchor(
        at: 0,
        position: .25,
        lapMicros: 1000000,
      );
      console.clock.pictures[0] = Uint8List(8);
      await pumpPage(tester);

      expect(fader(tester, 0).loop!.isPlaying, isTrue);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('says what an empty track records', (tester) async {
      console
        ..mixTrack(0, state: TrackState.empty, inputs: [0])
        ..mixTrack(1, state: TrackState.empty, inputs: [0, 1])
        ..mixTrack(2, state: TrackState.empty);
      await pumpPage(tester, size: _phone);

      String words(int channel) => tester
          .widget<RichText>(
            inStrip(
              channel,
              find.descendant(
                of: find.byType(DashedBox),
                matching: find.byType(RichText),
              ),
            ),
          )
          .text
          .toPlainText();
      expect(words(0), 'Vocal mic records here');
      expect(words(1), 'Vocal mic + Guitar record here');
      expect(words(2), 'Empty');
    });

    testWidgets('says where loops come from while there are none', (
      tester,
    ) async {
      const words = 'Record a loop on Segno and it shows up here.';
      await pumpPage(tester);
      expect(find.text(words), findsNothing);

      for (var channel = 0; channel < 8; channel++) {
        console.mixTrack(channel, state: TrackState.empty);
      }
      await tester.pump();
      await tester.pump();

      expect(find.text(words), findsOneWidget);
    });

    testWidgets('leads from the pedals to the board of the track', (
      tester,
    ) async {
      await pumpPage(tester);

      await tester.tap(find.bySemanticsLabel('Sound of Track 3'));

      final to = Uri.parse(
        verify(() => router.go(captureAny())).captured.single as String,
      );
      expect(to.path, '/sounds');
      expect(
        BoardPlace.tryParse(to.queryParameters['board']!),
        const BoardPlace.track(2),
      );
    });

    testWidgets('shows three pedals on a tablet and two on a phone, and those '
        'that are off with a dark light', (tester) async {
      console.mixTrack(
        0,
        looks: const [
          LookInfo(look: 'Delay', on: true),
          LookInfo(look: 'Reverb', on: false),
          LookInfo(look: 'Wah', on: true),
          LookInfo(look: 'Chorus', on: true),
        ],
      );
      await pumpPage(tester);
      expect(
        tester
            .widgetList<FxStompPedal>(find.byType(FxStompPedal))
            .map((pedal) => (pedal.face.spec, pedal.face.led)),
        [
          (kFxStompSpecs['Delay'], FxStompLed.on),
          (kFxStompSpecs['Reverb'], FxStompLed.off),
          (kFxStompSpecs['Wah'], FxStompLed.on),
        ],
      );

      tester.view.physicalSize = _phone;
      await tester.pump();
      expect(find.byType(FxStompPedal), findsNWidgets(2));
    });

    testWidgets('draws a pedal without a picture as a plain box', (
      tester,
    ) async {
      console.mixTrack(0, looks: const [LookInfo(look: 'Plugin', on: true)]);
      await pumpPage(tester);

      expect(find.byType(SmallPedal), findsOneWidget);
      expect(find.byType(FxStompPedal), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tells a screen reader what each control is and does', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      console
        ..mixTrack(0, name: 'Bass')
        ..mixTrack(1, name: 'Keys', muted: true)
        ..mixTrack(2, name: 'Voice', state: TrackState.empty)
        ..mixTrack(3, name: 'Lead')
        ..listen(solo: {0});
      await pumpPage(tester);

      expect(
        tester.getSemantics(find.bySemanticsLabel('Bass level')),
        isSemantics(
          isSlider: true,
          value: '0.0 dB',
          hasIncreaseAction: true,
          hasDecreaseAction: true,
        ),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Bass pan')),
        isSemantics(isSlider: true, value: 'Centre'),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Bass: mute')),
        isSemantics(isButton: true, isToggled: true, hasTapAction: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Keys: bring it in')),
        isSemantics(isButton: true, isToggled: false, hasTapAction: true),
      );
      // The solo of another silences it, and not its own mute.
      expect(
        tester.getSemantics(find.bySemanticsLabel('Lead: mute')),
        isSemantics(isButton: true, isToggled: true, hasTapAction: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Voice\nEmpty')),
        isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
      );
      semantics.dispose();
    });

    group('with the inputs and outputs', () {
      final l10n = lookupAppLocalizations(const Locale('en'));

      setUp(
        () => console
          ..mixBacking()
          ..mixClick()
          ..mixOutput(0)
          ..mixOutput(1),
      );

      Finder channel(MixChannelKind kind, [int index = 0]) =>
          find.byWidgetPredicate(
            (widget) =>
                widget is ChannelStrip &&
                widget.id == (kind: kind, index: index),
          );
      Finder inChannel(Finder finder, MixChannelKind kind, [int index = 0]) =>
          find.descendant(of: channel(kind, index), matching: finder);

      Future<void> pumpChannels(
        WidgetTester tester, {
        Size size = _tablet,
        Locale locale = const Locale('en'),
      }) async {
        await pumpPage(tester, size: size, locale: locale);
        await tester.tap(find.text(lookupAppLocalizations(locale).mixChannels));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      Future<void> open(WidgetTester tester, Finder button) async {
        await tester.tap(button);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      testWidgets('shows them instead of the tracks, and the tracks again', (
        tester,
      ) async {
        await pumpChannels(tester);
        expect(find.byType(ChannelStrip), findsNWidgets(6));
        expect(find.byType(TrackStrip), findsNothing);

        await open(tester, find.text(l10n.mixTracks));
        expect(find.byType(ChannelStrip), findsNothing);
        expect(find.byType(TrackStrip), findsNWidgets(8));
      });

      testWidgets('has a pan for each input and output, and no mute for the '
          'backing track and the click', (tester) async {
        await pumpChannels(tester);

        expect(find.byType(PanSlider), findsNWidgets(4));
        for (final kind in [MixChannelKind.backing, MixChannelKind.click]) {
          expect(inChannel(find.text(l10n.trackOn), kind), findsNothing);
        }
        await tester.tap(find.text(l10n.outputsBacking));
        expect(console.sent, isEmpty);
      });

      testWidgets('turns, pans and mutes an output', (tester) async {
        await pumpChannels(tester);
        const main = MixChannelKind.output;

        await tester.drag(
          inChannel(find.byType(LevelFader), main),
          const Offset(0, 120),
        );
        await tester.pump();
        expect(
          console.holds.single.turned.last,
          isA<SetOutputLevel>().having((level) => level.gain, 'gain', isNot(1)),
        );
        expect(console.holds.single.released, isTrue);

        await tester.drag(
          inChannel(find.byType(PanSlider), main),
          const Offset(-30, 0),
        );
        expect(
          console.holds.last.turned.last,
          isA<SetOutputPan>().having((pan) => pan.pan, 'pan', lessThan(0)),
        );

        await tester.tap(inChannel(find.text('Main'), main));
        expect(console.sent, const [SetOutputMute(output: 0, muted: true)]);
        console.mixOutput(0, muted: true);
        await tester.pump();
        await tester.pump();
        expect(inChannel(find.text(l10n.trackMuted), main), findsOneWidget);
      });

      testWidgets('stays with the finger when another one comes before it', (
        tester,
      ) async {
        console.nameInputs({1: 'Guitar'});
        await pumpChannels(tester);
        final finger = await tester.startGesture(
          tester.getCenter(
            inChannel(find.byType(LevelFader), MixChannelKind.input, 1),
          ),
        );
        await finger.moveBy(const Offset(0, 40));
        await finger.moveBy(const Offset(0, 40));

        console.nameInputs({0: 'Vocal mic', 1: 'Guitar'});
        await tester.pump();
        await tester.pump();
        expect(channel(MixChannelKind.input), findsOneWidget);
        final turned = console.holds.single.turned.length;
        await finger.moveBy(const Offset(0, 40));

        expect(console.holds.single.turned, hasLength(turned + 1));
        expect(console.holds.single.released, isFalse);
        await finger.up();
        expect(console.holds.single.released, isTrue);
      });

      testWidgets('tells a screen reader the jacks, and no button where there '
          'is none', (tester) async {
        final handle = tester.ensureSemantics();
        await pumpChannels(tester);

        expect(
          find.bySemanticsLabel(l10n.mixPlays('Outputs 3–4', 'Monitor')),
          findsOneWidget,
        );
        expect(
          tester.getSemantics(find.text(l10n.outputsBacking)),
          isNot(isSemantics(isButton: true)),
        );
        handle.dispose();
      });

      testWidgets('shows the number of a single jack on a phone', (
        tester,
      ) async {
        console.route(
          outputs: const [OutputInfo(id: 0, name: 'Main', jacks: 'Output 5')],
        );
        await pumpChannels(tester, size: _phone);

        expect(find.text('Out 5'), findsOneWidget);
      });

      testWidgets('lets go of a channel that is pulled out under a finger', (
        tester,
      ) async {
        await pumpChannels(tester);
        final finger = await tester.startGesture(
          tester.getCenter(
            inChannel(find.byType(LevelFader), MixChannelKind.input, 1),
          ),
        );
        await finger.moveBy(const Offset(0, 40));
        await finger.moveBy(const Offset(0, 40));
        expect(console.holds.single.released, isFalse);

        console.nameInputs({0: 'Vocal mic'});
        await tester.pump();
        await tester.pump();

        expect(console.holds.single.released, isTrue);
        await finger.up();
      });

      for (final (name, size) in const [
        ('tablet', _tablet),
        ('phone', _phone),
      ]) {
        testWidgets('leads from an input to where it plays on a $name', (
          tester,
        ) async {
          await pumpChannels(tester, size: size);
          await open(
            tester,
            inChannel(find.text('Main'), MixChannelKind.input),
          );
          expect(find.byType(WhereItPlaysDialog), findsOneWidget);
        });

        testWidgets('leads from the click to the table on a $name', (
          tester,
        ) async {
          await pumpChannels(tester, size: size);
          await open(
            tester,
            inChannel(find.text('Main'), MixChannelKind.click),
          );
          expect(find.byType(OutputsTableDialog), findsOneWidget);
        });

        testWidgets('leads from an output to what plays in it on a $name', (
          tester,
        ) async {
          await pumpChannels(tester, size: size);
          await open(
            tester,
            inChannel(
              find.text(size == _phone ? 'Out 3–4' : 'Outputs 3–4'),
              MixChannelKind.output,
              1,
            ),
          );
          expect(find.byType(WhatPlaysDialog), findsOneWidget);
          expect(find.text(l10n.outputsPlays('Monitor')), findsOneWidget);
        });
      }

      testWidgets('scrolls to the last of many, as large as the others', (
        tester,
      ) async {
        console
          ..nameInputs({for (var id = 0; id < 8; id++) id: 'Input ${id + 1}'})
          ..route(outputs: manyOutputs(8));
        for (var id = 0; id < 8; id++) {
          console.mixOutput(id);
        }
        await pumpChannels(tester);
        final first = tester.getSize(channel(MixChannelKind.input));
        expect(channel(MixChannelKind.output, 7), findsNothing);

        await tester.drag(
          find.byType(ListView),
          const Offset(-5000, 0),
          warnIfMissed: false,
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(channel(MixChannelKind.output, 7).hitTestable(), findsOneWidget);
        expect(tester.getSize(channel(MixChannelKind.output, 7)), first);
      });

      for (final (name, size) in const [
        ('tablet', _tablet),
        ('small tablet', Size(1024, 768)),
        ('phone', _phone),
      ]) {
        testWidgets('cuts no text at a scale of 1.3 on a $name, in Spanish', (
          tester,
        ) async {
          tester.platformDispatcher.textScaleFactorTestValue = 1.3;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          console.mixInput(1, name: 'Guitar', muted: true);

          await pumpChannels(tester, size: size, locale: const Locale('es'));

          expect([
            for (final why in clippedTexts(tester))
              // A row may cut a name that the player gave.
              if (!why.contains('Vocal mic')) why,
          ], isEmpty);
          expect(tester.takeException(), isNull);
        });
      }
    });
  });
}
