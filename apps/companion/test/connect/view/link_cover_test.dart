import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/app/app_tab.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/connect/view/link_off_page.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/words/words.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/helpers.dart';
import '../test_console.dart';

class _MockLink extends MockCubit<LinkState> implements LinkCubit;

void main() {
  group(LinkCover, () {
    late TestConsole console;

    setUp(() => console = TestConsole(isKnown: true));

    Future<void> openOn(WidgetTester tester, AppTab tab) async {
      tester.useScreen(const Size(1194, 834));
      console = TestConsole(isKnown: true, tab: tab);
      await tester.pumpWholeApp(repositories: console.repositories);
    }

    testWidgets('dims the page while the console is quiet, and a tap on it '
        'says why', (tester) async {
      await openOn(tester, AppTab.mix);
      console.link.silent = true;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      expect(find.byType(MixPage), findsOneWidget);
      expect(find.text('Segno isn’t answering'), findsOneWidget);
      await tester.tapAt(tester.getCenter(find.byType(MixPage)));
      await tester.settle();
      // In the tabs, and in the message.
      expect(find.text('Segno isn’t answering'), findsNWidgets(2));
      await console.close(tester);
    });

    testWidgets('gives way to the page that says it is off 5 seconds after '
        'the link ended, and comes back by itself', (tester) async {
      await openOn(tester, AppTab.mix);
      console.link
        ..endLink()
        ..silent = true;
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(find.byType(MixPage), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(MixPage), findsNothing);
      expect(find.byType(LinkOffPage), findsOneWidget);

      console.link.silent = false;
      await tester.pump(const Duration(seconds: 2));
      await tester.settle();
      expect(find.byType(MixPage), findsOneWidget);
      await console.close(tester);
    });

    testWidgets('never takes the words away', (tester) async {
      await openOn(tester, AppTab.words);
      console.link
        ..endLink()
        ..silent = true;
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      // Beside the words too.
      expect(
        find.descendant(
          of: find.byType(WordsPage),
          matching: find.text('Segno is off'),
        ),
        findsOneWidget,
      );
      expect(find.byType(LinkOffPage), findsNothing);
      await console.close(tester);
    });

    for (final (refusal, step) in const [
      (ConsoleRefusal.forgotten, 'Pair again'),
      (ConsoleRefusal.consoleTooOld, 'Try again'),
      (ConsoleRefusal.appTooOld, 'Try again'),
      (ConsoleRefusal.replaced, 'Connect here'),
      (ConsoleRefusal.tooManyDevices, 'Try again'),
      (ConsoleRefusal.turnedOff, 'Try again'),
      (ConsoleRefusal.misunderstood, 'Try again'),
      (ConsoleRefusal.unreadable, 'Pair again'),
    ]) {
      testWidgets('leads on from $refusal', (tester) async {
        await openOn(tester, AppTab.mix);
        await console.refuse(tester, refusal);
        await tester.settle();
        expect(find.byType(LinkOffPage), findsOneWidget);

        console.link
          ..silent = false
          ..openRefusal = null;
        await tester.tap(find.text(step));
        await tester.settle();
        if (step == 'Pair again') {
          console.tokens.isBroken = false;
          await tester.enterText(find.byType(EditableText), '123456');
          await tester.settle();
        }
        expect(find.byType(MixPage), findsOneWidget);
        await console.close(tester);
      });
    }

    for (final (isPlaying, shows) in const [
      (true, findsOneWidget),
      (false, findsNothing),
    ]) {
      testWidgets('says that the sound does not run, played with: $isPlaying', (
        tester,
      ) async {
        final link = _MockLink();
        when(() => link.state).thenReturn(
          const LinkState(
            isReady: true,
            console: ConsoleState(link: ConsoleLinkStatus.online),
            hasValues: true,
            isSilent: true,
          ),
        );
        await tester.pumpApp(
          BlocProvider<LinkCubit>.value(
            value: link,
            child: LinkCover(
              needsConsole: true,
              isPlaying: isPlaying,
              child: const Text('the page'),
            ),
          ),
        );
        expect(find.text('the page'), findsOneWidget);
        expect(find.text('Segno has no sound right now'), shows);
      });
    }
  });

  group(PretendFrame, () {
    for (final size in const [Size(1194, 834), Size(390, 844)]) {
      testWidgets(
        'says once on each page at $size that it is no real console',
        (tester) async {
          tester.useScreen(size);
          final console = TestConsole();
          await tester.pumpWholeApp(repositories: console.repositories);
          await tester.tap(find.text('Try it without a console'));
          await tester.settle();

          for (final tab in [
            'Sounds',
            'Beat',
            'Words',
            'Songs',
            'Takes',
            'Mix',
          ]) {
            await tester.tap(
              find.descendant(
                of: find.byWidgetPredicate(
                  (widget) =>
                      widget is CompanionTopTabs ||
                      widget is CompanionBottomTabs,
                ),
                matching: find.text(tab),
              ),
            );
            await tester.settle();
            expect(find.text('Not a real Segno'), findsOneWidget, reason: tab);
          }
          await console.close(tester);
        },
      );
    }
  });

  group(LinkListener, () {
    testWidgets('shows one message for ten refusals', (tester) async {
      await openWith(tester, (console) async {
        console.link.answer = const CommandAnswer.refused(CommandReason.locked);
        for (var i = 0; i < 10; i++) {
          unawaited(
            console.repository.edit(
              const SetTrackMute(channel: 1, muted: true),
              back: const SetTrackMute(channel: 1, muted: false),
            ),
          );
        }
        await tester.settle();
        expect(find.text('That is locked on Segno right now'), findsOneWidget);
        await tester.settle(after: const Duration(seconds: 3));
        expect(find.text('That is locked on Segno right now'), findsNothing);
      });
    });

    testWidgets('says that nobody answers when nothing could be sent', (
      tester,
    ) async {
      await openWith(tester, (console) async {
        console.link
          ..endLink()
          ..silent = true;
        await tester.pump();
        unawaited(
          console.repository.send(const SetTrackMute(channel: 1, muted: true)),
        );
        await tester.pump();
        expect(find.text('Segno isn’t answering'), findsOneWidget);
      });
    });
  });
}

Future<void> openWith(
  WidgetTester tester,
  Future<void> Function(TestConsole console) act,
) async {
  final console = TestConsole(isKnown: true);
  await tester.pumpWholeApp(repositories: console.repositories);
  await act(console);
  await console.close(tester);
}
