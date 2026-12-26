import 'package:companion/app/router/routes.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/connect/view/link_off_page.dart';
import 'package:companion/edit/edit.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../connect/test_console.dart';
import '../../helpers/helpers.dart';

void main() {
  group(EditRoute, () {
    testWidgets('covers the tabs with the take, and back leads to the takes', (
      tester,
    ) async {
      final console = TestConsole();
      await tester.pumpWholeApp(repositories: console.repositories);
      await tester.tap(find.text('Try it without a console'));
      await tester.pumpAndSettle();

      const EditRoute(takeId: 'Take 3/4')
          .go(tester.element(find.byType(MixPage)));
      await tester.pumpAndSettle();

      expect(tester.widget<EditPage>(find.byType(EditPage)).takeId, 'Take 3/4');
      expect(find.byType(CompanionBottomTabs), findsNothing);
      // The tabs, which say it otherwise, are gone.
      expect(find.text('Not a real Segno'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(TakesPage), findsOneWidget);
      expect(find.byType(EditPage), findsNothing);
      await console.close(tester);
    });
  });

  group(ConnectRoute, () {
    testWidgets('lies over the page, and back leads to it', (tester) async {
      await tester.pumpWholeApp();

      await tester.tap(find.text('Find my Segno'));
      await tester.pumpAndSettle();
      expect(find.byType(ConnectPage), findsOneWidget);
      expect(find.byType(CompanionTopTabs).hitTestable(), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ConnectPage), findsNothing);
      expect(find.byType(LinkOffPage), findsOneWidget);
    });
  });
}
