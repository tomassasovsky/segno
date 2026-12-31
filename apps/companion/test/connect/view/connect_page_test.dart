import 'package:companion/app/app_tab.dart';
import 'package:companion/app/router/routes.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion/connect/view/link_off_page.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/songs/songs.dart';
import 'package:console_link_client/console_link_client.dart'
    show TooManyDevices;
import 'package:console_repository/console_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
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

    // Each step has one.
    final field = find.byType(EditableText);

    testWidgets('pairs with a console on the network by a pasted code, and '
        'shows the page it was opened from, live', (tester) async {
      console.discovery.there = [_found];
      await open(tester);
      await tester.tap(find.text('segno'));
      await tester.settle();
      expect(find.text('Type the code'), findsOneWidget);

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': ' 123 456\n'},
          _ => null,
        },
      );
      await tester
          .state<EditableTextState>(field)
          .pasteText(SelectionChangedCause.toolbar);
      await tester.settle();

      expect(console.link.code, '123456');
      expect(console.link.deviceName, 'Android tablet');
      expect(find.byType(ConnectPage), findsNothing);
      expect(find.byType(MixPage), findsOneWidget);
      expect(find.text('Connected to Segno'), findsOneWidget);
      await console.close(tester);
    });

    testWidgets('keeps clear of the notch of a phone on its side', (
      tester,
    ) async {
      const notch = 47.0;
      tester.useScreen(const Size(844, 390));
      tester.view.padding = const FakeViewPadding(left: notch, right: notch);
      await open(tester);

      final card = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(DecoratedBox),
      );
      expect(tester.getRect(card.first).left, greaterThan(notch));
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
      await tester.enterText(field, '111111');
      await tester.settle();

      expect(find.textContaining('That isn’t the code'), findsOneWidget);
      final typed = tester.state<EditableTextState>(field).textEditingValue;
      expect(typed.selection.textInside(typed.text), '111111');

      console.link.pairRefusal = null;
      await tester.enterText(field, '222222');
      await tester.settle();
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
      await tester.ensureVisible(find.text('Back to the list'));
      await tester.tap(find.text('Back to the list'));
      await tester.settle();
      expect(find.text('Your consoles'), findsOneWidget);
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
      expect(find.text('Your consoles'), findsOneWidget);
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

    testWidgets('closes by a tap beside it', (tester) async {
      tester.useScreen(const Size(1194, 834));
      await open(tester);
      await tester.tapAt(const Offset(20, 400));
      await tester.settle();
      expect(find.byType(ConnectPage), findsNothing);
      await console.close(tester);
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
          await tester.tap(find.text('segno'));
          await tester.settle();
          expect(await clippedTextsAtScrollEnds(tester), isEmpty);
          await tester.enterText(field, '123456');
          await tester.settle(after: const Duration(seconds: 1));

          const ConnectRoute()
              .push<void>(tester.element(find.byType(MixPage)))
              .ignore();
          await tester.settle();
          expect(
            find.textContaining('Retardo de ida y vuelta'),
            findsOneWidget,
          );
          expect(
            clippedTexts(tester, within: find.byType(ConnectView)),
            isEmpty,
          );
          await console.close(tester);
        },
      );
    });
  });
}
