import 'dart:async';

import 'package:companion/app/app_tab.dart';
import 'package:companion/app/router/routes.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion/connect/view/code_camera.dart';
import 'package:companion/connect/view/link_off_page.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/songs/songs.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart'
    show TooManyDevices;
import 'package:console_repository/console_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
import '../test_camera.dart';
import '../test_console.dart';

const _found = FoundConsole(name: 'segno', host: '192.168.1.20', port: 7346);

void main() {
  group(ConnectPage, () {
    late TestConsole console;

    setUp(() => console = TestConsole());

    /// Opens the app, and the page from the one that needs a console.
    Future<void> open(WidgetTester tester) async {
      await tester.pumpWholeApp(repositories: console.repositories);
      await tester.tap(find.text('Find my Segno'));
      await tester.settle();
    }

    final field = find.byType(EditableText);

    testWidgets('pairs with a console on the network by the typed code, and '
        'shows the page it was opened from, live', (tester) async {
      console.discovery.there = [_found];
      await open(tester);
      await tester.tap(find.text('segno'));
      await tester.settle();
      expect(find.text('Type the code'), findsOneWidget);

      await typeCode(tester, '123456');

      expect(console.link.code, '123456');
      expect(console.link.deviceName, 'Android tablet');
      expect(find.byType(ConnectPage), findsNothing);
      expect(find.byType(MixPage), findsOneWidget);
      expect(find.text('Connected to Segno'), findsOneWidget);
      await console.close(tester);
    });

    testWidgets('stays at the code when it is wrong, and takes the next', (
      tester,
    ) async {
      console.discovery.there = [_found];
      console.link.pairRefusal = const WrongCode();
      await open(tester);
      await tester.tap(find.text('segno'));
      await tester.settle();
      await typeCode(tester, '111111');

      expect(find.textContaining('That isn’t the code'), findsOneWidget);

      console.link.pairRefusal = null;
      await typeCode(tester, '222222');
      expect(console.link.code, '222222');
      expect(find.byType(ConnectPage), findsNothing);
      await console.close(tester);
    });

    testWidgets('connects to a typed address, and says when none answers', (
      tester,
    ) async {
      console.link.silent = true;
      await open(tester);
      await tester.enterText(field, 'segno.local');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.settle();
      expect(find.textContaining('Nothing answers there'), findsOneWidget);

      console.link.silent = false;
      await tester.enterText(field, '192.168.1.20');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.settle();
      expect(find.text('Type the code'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.settle();
      expect(find.text('Or pick it here'), findsOneWidget);
      await console.close(tester);
    });

    testWidgets('leads to the licences, and back', (tester) async {
      LicenseRegistry.reset();
      addTearDown(LicenseRegistry.reset);
      LicenseRegistry.addLicense(
        () => Stream.value(
          const LicenseEntryWithLineBreaks(['A font'], 'Its licence.'),
        ),
      );
      await open(tester);
      await tester.ensureVisible(find.text('Licences'));
      await tester.tap(find.text('Licences'));
      await tester.settle();
      expect(find.byType(LicensePage), findsOneWidget);
      expect(find.text('A font'), findsOneWidget);

      await tester.pageBack();
      await tester.settle();
      expect(find.byType(LicensePage), findsNothing);
      expect(find.text('Or pick it here'), findsOneWidget);
      await console.close(tester);
    });

    for (final (platform, shows) in const [
      (TargetPlatform.iOS, findsOneWidget),
      (TargetPlatform.android, findsNothing),
    ]) {
      testWidgets('after ten seconds without a console says what to look at '
          'on $platform', (tester) async {
        await open(tester);
        expect(find.textContaining('Looking for Segno'), findsOneWidget);
        await tester.pump(const Duration(seconds: 10));

        expect(find.textContaining('No Segno found'), findsOneWidget);
        expect(find.textContaining('Local Network'), shows);
        await console.close(tester);
      }, variant: TargetPlatformVariant.only(platform));
    }

    group('that none was found', () {
      final looking = find.textContaining('Looking for Segno');
      final none = find.textContaining('No Segno found');

      testWidgets('is not said while one is on, and is once it is off', (
        tester,
      ) async {
        tester.useScreen(const Size(1194, 834));
        console = TestConsole(isKnown: true);
        await tester.pumpWholeApp(repositories: console.repositories);
        await tester.tap(find.text('Segno is on'));
        await tester.settle();
        expect(looking, findsNothing);
        await tester.pump(const Duration(seconds: 10));
        expect(find.text('This device is connected to Segno.'), findsOneWidget);
        expect(none, findsNothing);

        console.link.silent = true;
        await tester.pump(const Duration(seconds: 3));
        expect(console.repository.state.link, ConsoleLinkStatus.quiet);
        expect(none, findsNothing);

        console.link.endLink();
        await tester.pump(const Duration(seconds: 6));
        await tester.settle();
        expect(none, findsOneWidget);
        await console.close(tester);
      });

      testWidgets('is said beside the console the app plays itself', (
        tester,
      ) async {
        final repositories = console.repositories;
        await repositories.console.connect(ConsoleAddress.pretend);
        await tester.pumpApp(const ConnectPage(), repositories: repositories);
        await tester.pump(const Duration(seconds: 10));
        expect(none, findsOneWidget);
        await console.close(tester);
      });
    });

    testWidgets('tries the app without a console, and ends that', (
      tester,
    ) async {
      tester.useScreen(const Size(1194, 834));
      await open(tester);
      await tester.tap(find.text('Try it without a console').last);
      await tester.settle();
      expect(find.byType(ConnectPage), findsNothing);
      expect(find.byType(MixPage), findsOneWidget);

      await tester.tap(find.text('Not a real Segno'));
      await tester.settle();
      await tester.tap(find.text('Leave the try-out'));
      await tester.settle();
      expect(console.repository.state.link, ConsoleLinkStatus.none);
      await console.close(tester);
    });

    testWidgets('forgets a console only after asking', (tester) async {
      tester.useScreen(const Size(1194, 834));
      console = TestConsole(isKnown: true, tab: AppTab.songs);
      await tester.pumpWholeApp(repositories: console.repositories);
      await tester.tap(find.text('Segno is on'));
      await tester.settle();
      expect(find.text('This device is connected to Segno.'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Forget Segno'));
      await tester.settle();
      await tester.tap(find.text('Cancel'));
      await tester.settle();
      expect(console.repository.state.known, hasLength(1));

      await tester.tap(find.bySemanticsLabel('Forget Segno'));
      await tester.settle();
      await tester.tap(find.text('Forget'));
      await tester.settle();
      expect(console.repository.state.known, isEmpty);
      expect(console.tokens.tokens, isEmpty);
      await console.close(tester);
    });

    for (final (over, opens, leaves) in <(String, Finder Function(), Finder)>[
      (
        'the licences',
        () => find.text('Licences'),
        find.byType(BackButtonIcon),
      ),
      (
        'the question to forget',
        () => find.bySemanticsLabel('Forget Segno'),
        find.text('Cancel'),
      ),
    ]) {
      testWidgets('leaves $over open when the link comes, and closes after', (
        tester,
      ) async {
        tester.useScreen(const Size(1194, 834));
        console = TestConsole(isKnown: true, tab: AppTab.songs);
        console.link.openRefusal = const TooManyDevices();
        await tester.pumpWholeApp(repositories: console.repositories);
        await tester.tap(find.byType(LinkStatus));
        await tester.settle();
        await tester.tap(find.text('Segno').last);
        await tester.settle();
        await tester.ensureVisible(opens());
        await tester.tap(opens());
        await tester.settle();

        console.link.openRefusal = null;
        await tester.pump(const Duration(seconds: 10));
        await tester.settle();
        expect(console.repository.state.link, ConsoleLinkStatus.online);
        expect(leaves, findsOneWidget);

        await tester.tap(leaves);
        await tester.settle();
        expect(leaves, findsNothing);
        expect(find.byType(ConnectPage), findsNothing);
        expect(find.byType(SongsPage), findsOneWidget);
        await console.close(tester);
      });
    }

    testWidgets('closes when the player wants none now', (tester) async {
      await open(tester);
      await tester.ensureVisible(find.text('Not now'));
      await tester.tap(find.text('Not now'));
      await tester.settle();
      expect(find.byType(ConnectPage), findsNothing);
      await console.close(tester);
    });

    testWidgets('takes the digits of a keyboard, and takes them back', (
      tester,
    ) async {
      console.discovery.there = [_found];
      await open(tester);
      await tester.tap(find.text('segno'));
      await tester.settle();
      await tester.sendKeyEvent(LogicalKeyboardKey.digit7);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit9);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Delete'));
      await tester.pump();
      for (final key in [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
        LogicalKeyboardKey.digit6,
      ]) {
        await tester.sendKeyEvent(key);
      }
      await tester.settle();
      expect(console.link.code, '123456');
      await console.close(tester);
    });

    group('scanning', () {
      final link = PairingLink(
        consoleId: 'a1' * 32,
        code: '482913',
        addresses: const [(host: '192.168.1.20', port: 7346)],
      );

      late TestCamera camera;

      setUp(() {
        camera = TestCamera()..install();
        console.link.consoleId = link.consoleId;
      });

      tearDown(() => camera.uninstall());

      Future<void> scan(WidgetTester tester) async {
        await open(tester);
        await camera.open(tester);
      }

      /// The camera read [text].
      Future<void> see(WidgetTester tester, String text) async {
        tester.widget<CodeCamera>(find.byType(CodeCamera)).onCode(text);
        await tester.settle();
      }

      testWidgets('pairs with the console without typing anything, and shows '
          'the page it was opened from', (tester) async {
        await scan(tester);
        expect(find.text('Point it at the code on Segno'), findsOneWidget);

        await see(tester, link.text);
        expect(console.link.code, '482913');
        expect(console.link.deviceName, 'Android tablet');
        expect(find.byType(ConnectPage), findsNothing);
        expect(find.byType(MixPage), findsOneWidget);
        expect(find.text('Connected to Segno'), findsOneWidget);
        await console.close(tester);
      });

      testWidgets('tells a screen reader that it connects', (tester) async {
        final late = console.link.stall = Completer();
        await scan(tester);
        await see(tester, link.text);
        expect(
          tester.getSemantics(find.text('Connecting…')),
          isSemantics(isLiveRegion: true),
        );
        late.complete();
        await tester.settle();
        await console.close(tester);
      });

      testWidgets('takes no notice of any other code', (tester) async {
        await scan(tester);
        await see(tester, 'https://example.com');
        expect(find.textContaining('On Segno, open Setup'), findsOneWidget);
        expect(console.link.code, isNull);
        await console.close(tester);
      });

      testWidgets('says that the code is over, and takes the next one', (
        tester,
      ) async {
        console.link.pairRefusal = const WrongCode();
        await scan(tester);
        await see(tester, link.text);
        expect(find.textContaining('That code is over'), findsOneWidget);

        console.link.pairRefusal = null;
        await see(tester, link.text);
        expect(find.byType(ConnectPage), findsNothing);
        await console.close(tester);
      });

      testWidgets('says when another console answers', (tester) async {
        console.link.consoleId = 'b2' * 32;
        await scan(tester);
        await see(tester, link.text);
        expect(
          find.textContaining('Another Segno answers there'),
          findsOneWidget,
        );
        expect(console.link.code, isNull);
        await console.close(tester);
      });

      testWidgets('says when nobody answers', (tester) async {
        console.link.silent = true;
        await scan(tester);
        await see(tester, link.text);
        expect(find.textContaining('Nothing answers there'), findsOneWidget);
        await console.close(tester);
      });

      testWidgets('keeps clear of the notch of a phone on its side', (
        tester,
      ) async {
        const notch = 47.0;
        tester.useScreen(const Size(844, 390));
        tester.view.padding = const FakeViewPadding(left: notch, right: notch);
        await scan(tester);
        expect(
          tester.getRect(find.byType(CodeCamera)).left,
          greaterThan(notch),
        );
        await console.close(tester);
      });

      testWidgets('leads to the digits of the console that is there', (
        tester,
      ) async {
        console.discovery.there = [_found];
        await scan(tester);
        await tester.tap(find.text('Type the code instead'));
        await tester.settle();
        expect(find.text('Type the code'), findsOneWidget);
        await console.close(tester);
      });

      testWidgets('goes back to the consoles as the system goes back', (
        tester,
      ) async {
        await scan(tester);
        await tester.binding.handlePopRoute();
        await tester.settle();
        expect(find.byType(CodeCamera), findsNothing);
        expect(find.text('Or pick it here'), findsOneWidget);
        await camera.untilOff(tester);
        await console.close(tester);
      });

      for (final (name, breaks, words)
          in <(String, void Function(TestCamera), String)>[
            (
              'the camera is not allowed',
              (camera) => camera.forbid(),
              'Segno may not use the camera',
            ),
            (
              'there is no camera',
              (camera) => camera.takeAway(),
              'This device has no camera',
            ),
            (
              'the camera does not work',
              (camera) => camera.breakDown(),
              'The camera doesn’t work right now',
            ),
          ]) {
        testWidgets('says what to do when $name', (tester) async {
          breaks(camera);
          await scan(tester);
          expect(find.textContaining(words), findsOneWidget);
          expect(find.text('Type the code instead'), findsOneWidget);
          await console.close(tester);
        });
      }
    });

    group('the delay', () {
      final line = find.textContaining('Delay there and back');

      Future<void> openSheet(WidgetTester tester) async {
        tester.useScreen(const Size(1194, 834));
        console = TestConsole(isKnown: true);
        await tester.pumpWholeApp(repositories: console.repositories);
        await tester.tap(find.text('Segno is on'));
        await tester.settle();
      }

      testWidgets('shows in whole milliseconds while the console is on', (
        tester,
      ) async {
        await openSheet(tester);
        final context = tester.element(find.byType(ConnectView));
        final delay = context.read<ConnectCubit>().state.delay!;
        expect(
          tester.widget<Text>(line).data,
          context.l10n.connectDelay(
            (delay.usual / 1000).round(),
            (delay.slowest / 1000).round(),
          ),
        );
        await console.close(tester);
      });

      testWidgets('is not there once the console is off', (tester) async {
        await openSheet(tester);
        expect(line, findsOneWidget);
        console.link
          ..endLink()
          ..silent = true;
        await tester.pump(const Duration(seconds: 6));
        await tester.settle();
        expect(find.byType(ConnectView), findsOneWidget);
        expect(line, findsNothing);
        await console.close(tester);
      });

      testWidgets('is not that of the console the app plays itself', (
        tester,
      ) async {
        final repositories = console.repositories;
        await repositories.console.connect(ConsoleAddress.pretend);
        await tester.pumpApp(const ConnectPage(), repositories: repositories);
        await tester.pump(const Duration(seconds: 2));
        expect(line, findsNothing);
        await console.close(tester);
      });
    });

    group('in the real fonts', () {
      setUpAll(loadScreenshotFonts);

      testWidgets(
        'shows every word at 1.3 times the text size, in Spanish on a '
        'small phone',
        (tester) async {
          tester.useScreen(const Size(360, 780));
          tester.platformDispatcher
            ..textScaleFactorTestValue = 1.3
            ..localesTestValue = const [Locale('es')];
          addTearDown(tester.platformDispatcher.clearAllTestValues);
          console.discovery.there = [_found];
          await tester.pumpWholeApp(repositories: console.repositories);
          expect(
            clippedTexts(tester, within: find.byType(LinkOffPage)),
            isEmpty,
          );

          await tester.tap(find.text('Buscar mi Segno'));
          await tester.settle();
          expect(await clippedTextsAtScrollEnds(tester), isEmpty);
          await tester.ensureVisible(find.text('segno'));
          await tester.tap(find.text('segno'));
          await tester.settle();
          expect(await clippedTextsAtScrollEnds(tester), isEmpty);
          await typeCode(tester, '123456');
          await tester.settle(after: const Duration(seconds: 1));

          const ConnectRoute()
              .push<void>(tester.element(find.byType(MixPage)))
              .ignore();
          await tester.settle();
          expect(
            find.textContaining('Retardo de ida y vuelta'),
            findsOneWidget,
          );
          expect(await clippedTextsAtScrollEnds(tester), isEmpty);
          await console.close(tester);
        },
      );
    });
  });
}
