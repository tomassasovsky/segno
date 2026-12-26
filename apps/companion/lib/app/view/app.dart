import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:songs_repository/songs_repository.dart';
import 'package:takes_repository/takes_repository.dart';

/// The app, above every page: the repositories, and the two cubits that live
/// as long as it does.
class const App({
  required final ConsoleRepository console,
  required final SongsRepository songs,
  required final TakesRepository takes,
  required final EditRepository edits,
  required final ScreenRepository screen,
  super.key,
}) extends StatefulWidget {
  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  final GoRouter _router = createRouter();
  late final PlayingCubit _playing;
  late final DownloadCubit _download;

  @override
  void initState() {
    super.initState();
    _playing = PlayingCubit(console: widget.console, songs: widget.songs);
    _download = DownloadCubit(console: widget.console, takes: widget.takes);
  }

  @override
  void dispose() {
    unawaited(_playing.close());
    unawaited(_download.close());
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MultiRepositoryProvider(
    providers: [
      RepositoryProvider.value(value: widget.console),
      RepositoryProvider.value(value: widget.songs),
      RepositoryProvider.value(value: widget.takes),
      RepositoryProvider.value(value: widget.edits),
      RepositoryProvider.value(value: widget.screen),
    ],
    child: MultiBlocProvider(
      providers: [
        BlocProvider.value(value: _playing),
        BlocProvider.value(value: _download),
      ],
      child: MaterialApp.router(
        onGenerateTitle: (context) => context.l10n.appTitle,
        debugShowCheckedModeBanner: false,
        theme: companionTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: _router,
        // Above the navigator: a dialog has the scale too, and a message
        // outlives its page.
        builder: (context, child) => CompanionScaled(
          child: CompanionGround(child: CompanionToasts(child: child!)),
        ),
      ),
    ),
  );
}
