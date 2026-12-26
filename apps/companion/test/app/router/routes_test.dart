import 'package:companion/app/app.dart';
import 'package:companion/app/router/routes.dart';
import 'package:companion/app/view/app_tabs.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/edit/edit.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/takes/takes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group(EditRoute, () {
    testWidgets('covers the tabs with the take, and back leads to the takes', (
      tester,
    ) async {
      await tester.pumpWidget(const App());
      await tester.pumpAndSettle();

      const EditRoute(takeId: 'Take 3/4')
          .go(tester.element(find.byType(MixPage)));
      await tester.pumpAndSettle();

      expect(tester.widget<EditPage>(find.byType(EditPage)).takeId, 'Take 3/4');
      expect(find.byType(BottomTabs), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(TakesPage), findsOneWidget);
      expect(find.byType(EditPage), findsNothing);
    });
  });

  group(ConnectRoute, () {
    testWidgets('shows the page to connect, without the tabs', (tester) async {
      await tester.pumpWidget(const App());
      await tester.pumpAndSettle();

      const ConnectRoute().go(tester.element(find.byType(MixPage)));
      await tester.pumpAndSettle();

      expect(find.byType(ConnectPage), findsOneWidget);
      expect(find.byType(BottomTabs), findsNothing);
    });
  });
}
