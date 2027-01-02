@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:companion/app/app.dart';
import 'package:companion/app/app_version.dart';
import 'package:companion/common/device_time.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';
import 'package:songs_repository/songs_repository.dart';
import 'package:token_store_client/testing.dart';

import '../connect/test_console.dart';
import '../helpers/helpers.dart';
import '../mix/mix_console.dart';
import '../outputs/routing.dart';
import '../playing/playing_songs.dart';

const List<Size> _sizes = [
  Size(1194, 834),
  Size(1500, 960),
  Size(1280, 800),
  Size(1024, 768),
  Size(768, 1024),
  Size(440, 956),
  Size(390, 844),
];

String _name(Size size) => '${size.width.toInt()}x${size.height.toInt()}';

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
    WidgetsApp.debugAllowBannerOverride = false;
  });

  Future<void> loadPedals(WidgetTester tester) => tester.runAsync(
    () => FxStompTextures.instance.load(
      onError: (asset, error) => throw StateError('$asset: $error'),
    ),
  );

  /// The whole app with the songs, the loops and the levels of the drawing.
  for (final size in _sizes) {
    testWidgets('the mix at ${_name(size)}', (tester) async {
      tester.useScreen(size);
      await loadPedals(tester);
      var now = 0;
      final console = ConsoleRepository(
        link: PretendConsoleLinkClient(now: () => now),
        discovery: FakeDiscoveryClient(),
        tokens: FakeTokenStore()..tokens[TestConsole.id] = 'token',
        documents: FakeDocumentStore()
          ..documents['consoles'] = jsonEncode({
            'consoles': [
              {
                'id': TestConsole.id,
                'name': 'Segno',
                'host': '192.168.1.20',
                'port': kCompanionPort,
              },
            ],
          }),
        version: kAppVersion,
        language: () => 'en',
        now: () => now,
      );
      final songs = await songsWith(
        // The song goes with the session that the pretend console has open.
        book: drawnBook.copyWith(
          songs: [
            song('Paper Lanterns', session: 's-20261120-200000'),
            ...drawnBook.songs.skip(1),
          ],
        ),
        place: const PlayingPlace(songId: 'Paper Lanterns', page: 'mix'),
      );
      // Not `pumpWholeApp`, which waits until nothing moves.
      final others = TestRepositories(console: console, songs: songs);
      await tester.pumpWidget(
        DeviceTime(
          now: () => now,
          child: App(
            console: console,
            songs: songs,
            takes: others.takes,
            edits: others.edits,
            screen: others.screen,
          ),
        ),
      );
      // The time of the drawing: into the first of its four bars.
      for (var frame = 0; frame < 58; frame++) {
        now += 16000;
        await tester.pump(const Duration(milliseconds: 16));
      }
      await expectLater(
        find.byType(App),
        matchesGoldenFile('goldens/mix-${_name(size)}.png'),
      );
      await tester.tap(find.text('Inputs and outputs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await expectLater(
        find.byType(App),
        matchesGoldenFile('goldens/mix-channels-${_name(size)}.png'),
      );
      await tester.tap(find.textContaining('1–2'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await expectLater(
        find.byType(App),
        matchesGoldenFile('goldens/mix-plays-${_name(size)}.png'),
      );
      unawaited(console.close());
      await tester.pump(const Duration(seconds: 7));
      await tester.pump(const Duration(seconds: 1));
    }, skip: !rendersScreenshots);
  }

  /// What the drawing has not, without the tabs.
  Future<void> render(
    WidgetTester tester,
    String name, {
    required Size size,
    required MixConsole console,
    Locale? locale,
    bool channels = false,
  }) async {
    tester.useScreen(size);
    await loadPedals(tester);
    final songs = await songsWith();
    await tester.pumpApp(
      BlocProvider(
        create: (_) => PlayingCubit(console: console, songs: songs),
        child: const CompanionGround(child: MixPage()),
      ),
      locale: locale,
      repositories: TestRepositories(console: console, songs: songs),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    if (channels) {
      final l10n = lookupAppLocalizations(locale ?? const Locale('en'));
      await tester.tap(find.text(l10n.mixChannels));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/mix-$name-${_name(size)}.png'),
    );
  }

  MixConsole console() => MixConsole()
    ..rig()
    ..transport()
    ..sessions(drawnSessions, current: 's1')
    ..nameInputs({0: 'Vocal mic', 1: 'Guitar', 2: 'Keys'});

  for (final size in _sizes) {
    testWidgets('no loops at ${_name(size)}', (tester) async {
      final none = console()
        ..transport(playing: false, canPlay: false, loopBars: 0);
      for (var channel = 0; channel < 8; channel++) {
        none.mixTrack(
          channel,
          state: TrackState.empty,
          inputs: channel == 1 ? [0, 1] : [if (channel < 6) channel % 3],
        );
      }
      await render(tester, 'none', size: size, console: none);
    }, skip: !rendersScreenshots);
  }

  for (final size in const [Size(1194, 834), Size(390, 844)]) {
    MixConsole busy() {
      final busy = console()..transport(canStop: false, tempoLocked: true);
      for (var channel = 0; channel < 8; channel++) {
        busy.mixTrack(channel);
      }
      return busy
        ..mixTrack(
          0,
          name: 'Drums',
          state: TrackState.recording,
          looks: const [LookInfo(look: 'Plugin', on: true)],
        )
        ..mixTrack(1, name: 'Acoustic guitar', state: TrackState.overdubbing)
        ..mixTrack(2, name: 'Bass', gain: 2, pan: -1)
        ..mixTrack(3, name: 'Keys', gain: 0, pan: 1)
        ..mixTrack(4, name: 'Voice', state: TrackState.empty, inputs: [0, 1])
        ..mixTrack(
          5,
          name: 'Pads',
          muted: true,
          looks: const [
            LookInfo(look: 'Delay', on: false),
            LookInfo(look: 'Reverb', on: true),
          ],
        );
    }

    testWidgets('recording at ${_name(size)}', (tester) async {
      await render(tester, 'recording', size: size, console: busy());
    }, skip: !rendersScreenshots);

    testWidgets('in Spanish at ${_name(size)}', (tester) async {
      await render(
        tester,
        'es',
        size: size,
        console: busy(),
        locale: const Locale('es'),
      );
    }, skip: !rendersScreenshots);

    testWidgets('large text at ${_name(size)}', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await render(tester, 'large-text', size: size, console: busy());
    }, skip: !rendersScreenshots);

    MixConsole rig({int outputs = 2}) {
      final rig = busy()
        ..mixInput(0, name: 'Vocal mic', gain: .5, pan: -.4)
        ..mixInput(1, name: 'Guitar', muted: true)
        ..route(
          outputs: outputs == 2 ? twoOutputs : manyOutputs(outputs),
          plays: const {
            'input:0': [0, 1],
            'input:1': [],
          },
        )
        ..mixBacking(gain: .7)
        ..mixClick(gain: 2);
      for (var id = 0; id < outputs; id++) {
        rig.mixOutput(id, gain: id == 0 ? 1 : 0, muted: id == 1);
      }
      return rig;
    }

    for (final (name, outputs, scale, locale) in const [
      ('channels-muted', 2, 1.0, Locale('en')),
      ('channels-large-text', 2, 1.3, Locale('en')),
      ('channels-es', 2, 1.0, Locale('es')),
      ('channels-many', 8, 1.0, Locale('en')),
    ]) {
      testWidgets('$name at ${_name(size)}', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await render(
          tester,
          name,
          size: size,
          console: rig(outputs: outputs),
          locale: locale,
          channels: true,
        );
      }, skip: !rendersScreenshots);
    }
  }
}
