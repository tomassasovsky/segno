import 'package:companion/app/app_tab.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/sounds/sounds.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../connect/test_console.dart';
import '../../helpers/helpers.dart';
import '../pump_sounds.dart';

void main() {
  group(SoundsPage, () {
    Future<void> ask(WidgetTester tester, String location) async {
      final page = find.byWidgetPredicate(
        (widget) => widget is SoundsPage || widget is MixPage,
      );
      GoRouter.of(tester.element(page.first)).go(location);
      await tester.pumpASecond();
    }

    testWidgets('opens the board that another page asks for, each time', (
      tester,
    ) async {
      tester.useScreen(const Size(1194, 834));
      final console = TestConsole(isKnown: true, tab: AppTab.mix);
      await tester.pumpAppThatPlays(console.repositories);

      await ask(tester, '/sounds?board=track:2');
      expect(find.text('Its loop'), findsOneWidget);

      await tester.tapTile('Vocal mic');
      expect(find.text('Its loop'), findsNothing);

      await ask(tester, '/mix');
      await ask(tester, '/sounds');
      expect(find.text('Its loop'), findsNothing);

      await ask(tester, '/mix');
      await ask(tester, '/sounds?board=track:2');
      expect(find.text('Its loop'), findsOneWidget);

      await ask(tester, '/sounds?board=nothing');
      expect(find.text('Its loop'), findsOneWidget);
      await console.close(tester);
    });
  });
}
