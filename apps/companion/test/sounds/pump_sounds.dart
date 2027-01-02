import 'package:companion/app/app.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/sounds/cubit/levels_cubit.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/view/sounds_page.dart';
import 'package:companion/sounds/view/sounds_strip.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/helpers.dart';
import 'sounds_console.dart';

extension PumpSounds on WidgetTester {
  /// Shows the whole app. Its loop runs, so nothing here ever settles.
  Future<void> pumpAppThatPlays(TestRepositories repositories) async {
    await pumpWidget(
      App(
        console: repositories.console,
        songs: repositories.songs,
        takes: repositories.takes,
        edits: repositories.edits,
        screen: repositories.screen,
      ),
    );
    await pumpASecond();
  }

  /// A second, frame by frame.
  Future<void> pumpASecond() async {
    for (var i = 0; i < 10; i++) {
      await pump(const Duration(milliseconds: 100));
    }
  }

  /// Shows [view] with the cubits of the page, over [console].
  Future<void> pumpSounds(
    SoundsConsole console, {
    required Size size,
    Locale? locale,
    Widget view = const SoundsView(),
  }) async {
    useScreen(size);
    await pumpApp(
      MultiBlocProvider(
        providers: [
          BlocProvider(
            create: (context) =>
                SoundsCubit(console: context.read<ConsoleRepository>()),
          ),
          BlocProvider(
            create: (context) =>
                LevelsCubit(console: context.read<ConsoleRepository>()),
          ),
          BlocProvider(
            create: (context) =>
                OutputsCubit(console: context.read<ConsoleRepository>()),
          ),
        ],
        child: view,
      ),
      locale: locale,
      repositories: TestRepositories(console: console),
    );
    await pump();
    await pump();
  }

  /// Opens the board of the track or input called [name].
  Future<void> tapTile(String name) async {
    final tile = find.descendant(
      of: find.byType(SoundsStrip),
      matching: find.text(name),
    );
    await ensureVisible(tile);
    await pump();
    await tap(tile);
    await pump();
    await pump();
  }
}
