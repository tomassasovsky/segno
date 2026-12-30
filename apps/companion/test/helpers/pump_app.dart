import 'package:companion/app/app.dart';
import 'package:companion/common/device_time.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'test_repositories.dart';

extension PumpApp on WidgetTester {
  /// Shows [widget] alone, with the app's look, strings and [repositories]. A
  /// cubit it reads from above goes around it in a `BlocProvider`.
  Future<void> pumpApp(
    Widget widget, {
    Locale? locale,
    TestRepositories? repositories,
  }) {
    final given = repositories ?? TestRepositories();
    return pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider.value(value: given.console),
          RepositoryProvider.value(value: given.songs),
          RepositoryProvider.value(value: given.takes),
          RepositoryProvider.value(value: given.edits),
          RepositoryProvider.value(value: given.screen),
        ],
        child: DeviceTime(
          now: () => given.console.clock.now,
          child: MaterialApp(
            theme: companionTheme,
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => CompanionScaled(
              child: CompanionGround(child: CompanionToasts(child: child!)),
            ),
            home: Material(child: widget),
          ),
        ),
      ),
    );
  }

  /// Shows the whole [App], on the page it opens with.
  Future<void> pumpWholeApp({TestRepositories? repositories}) async {
    final given = repositories ?? TestRepositories();
    await pumpWidget(
      DeviceTime(
        now: () => given.console.clock.now,
        child: App(
          console: given.console,
          songs: given.songs,
          takes: given.takes,
          edits: given.edits,
          screen: given.screen,
        ),
      ),
    );
    await settle();
  }

  /// Waits [after] and then until what a tap or a link started is over. A loop
  /// that plays asks for every frame, so `pumpAndSettle` would never end.
  Future<void> settle({Duration after = Duration.zero}) async {
    await pump(after);
    for (var frame = 0; frame < 20; frame++) {
      await pump(const Duration(milliseconds: 50));
    }
  }

  /// Gives the app a screen of [size] logical pixels until the test ends.
  void useScreen(Size size) {
    view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(view.reset);
  }
}
