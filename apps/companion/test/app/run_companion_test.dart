import 'package:bloc/bloc.dart';
import 'package:companion/app/app.dart';
import 'package:companion/connect/view/link_off_page.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/main_development.dart' as development;
import 'package:companion/main_production.dart' as production;
import 'package:companion/mix/mix.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/helpers.dart';

void main() {
  group('runCompanion', () {
    for (final (flavor, start) in [
      ('development', development.main),
      ('production', production.main),
    ]) {
      testWidgets(
        'starts the $flavor app, asks for a console and plays without one',
        (tester) async {
          // The app takes both over for good.
          final onError = FlutterError.onError;
          final observer = Bloc.observer;
          try {
            await start();
          } finally {
            FlutterError.onError = onError;
            Bloc.observer = observer;
          }
          await tester.settle();
          // It reads the consoles from the disk, which the fake time never
          // waits for.
          for (var i = 0; i < 20 && _isStarting(); i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
          }

          expect(find.byType(LinkOffPage), findsOneWidget);

          // The first thing to try on a new device.
          final l10n = tester.element(find.byType(LinkOffPage)).l10n;
          await tester.tap(find.text(l10n.connectTry));
          for (var i = 0; i < 40; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          expect(find.byType(LinkOffPage), findsNothing);
          expect(find.byType(MixPage), findsOneWidget);
          expect(find.text(l10n.connectNotReal), findsWidgets);

          await tester.widget<App>(find.byType(App)).console.close();
          // The tab is kept a moment later.
          await tester.pump(const Duration(seconds: 1));
        },
      );
    }
  });
}

bool _isStarting() => find.byType(LinkOffPage).evaluate().isEmpty;
