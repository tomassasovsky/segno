import 'package:bloc/bloc.dart';
import 'package:companion/main_development.dart' as development;
import 'package:companion/main_production.dart' as production;
import 'package:companion/mix/mix.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('runCompanion', () {
    for (final (flavor, start) in [
      ('development', development.main),
      ('production', production.main),
    ]) {
      testWidgets('starts the $flavor app on Mix', (tester) async {
        // The app takes both over for good.
        final onError = FlutterError.onError;
        final observer = Bloc.observer;
        try {
          await start();
        } finally {
          FlutterError.onError = onError;
          Bloc.observer = observer;
        }
        await tester.pumpAndSettle();

        expect(find.byType(MixPage), findsOneWidget);
      });
    }
  });
}
