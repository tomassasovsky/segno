import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/cubit/songs_cubit.dart';
import 'package:companion/songs/view/new_song.dart';
import 'package:companion/songs/view/song_editor.dart';
import 'package:companion/songs/view/song_list.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

/// The set and the songs. They are on this device: it works without a console.
class const SongsPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => SongsCubit(
      songs: context.read<SongsRepository>(),
      console: context.read<ConsoleRepository>(),
    ),
    child: SongsView(
      showsSong: GoRouterState.of(context).uri.queryParameters
          .containsKey(SongsView._song),
    ),
  );
}

/// The list and the open song side by side, or on a phone one of them.
class const SongsView({
  /// Whether a phone shows the open song, and not the list. It is in the
  /// location, so a tap on the tab leads back to the list.
  required final bool showsSong,
  super.key,
}) extends StatefulWidget {
  static const String _song = 'song';

  /// Shows the open song on a phone too.
  static void showSong(BuildContext context) => context.go(
    Uri(
      path: const SongsRoute().location,
      queryParameters: {_song: ''},
    ).toString(),
  );

  /// Shows the list on a phone.
  static void showList(BuildContext context) => const SongsRoute().go(context);

  @override
  State<SongsView> createState() => _SongsViewState();
}

class _SongsViewState extends State<SongsView> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // The system may end the app while it is away, without another word.
    _lifecycle = AppLifecycleListener(
      onInactive: context.read<SongsCubit>().commit,
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (isReady, isEmpty) = context.select<SongsCubit, (bool, bool)>(
      (cubit) => (cubit.state.isReady, cubit.state.song == null),
    );
    if (!isReady) return const SizedBox.expand();
    if (isEmpty) return const _FirstSong();
    if (context.isWide) {
      return Row(
        children: [
          SizedBox(
            width: context.scale(
              MediaQuery.widthOf(context) <= 1100 ? 300 : 330,
            ),
            child: SongList(onOpened: () => SongsView.showSong(context)),
          ),
          const Expanded(child: SongEditor()),
        ],
      );
    }
    return PopScope(
      canPop: !widget.showsSong,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) SongsView.showList(context);
      },
      child: widget.showsSong
          ? const SongEditor()
          : SongList(onOpened: () => SongsView.showSong(context)),
    );
  }
}

/// Before there is a song: what one is, and how to begin.
class const _FirstSong() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    return Stack(
      children: [
        Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: scale(26),
              vertical: scale(56),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: scale(508)),
              child: Column(
                spacing: scale(14),
                children: [
                  CompanionIcon(
                    CompanionIcons.songs,
                    size: scale(54),
                    color: colors.dim,
                    stroke: 1.5,
                  ),
                  Semantics(
                    header: true,
                    child: Text(
                      l10n.songsFirstTitle,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                  ),
                  Text(
                    l10n.songsFirstText,
                    textAlign: TextAlign.center,
                    style: context.type.name.copyWith(
                      color: colors.sub,
                      fontWeight: FontWeight.w500,
                      height: 1.5,
                    ),
                  ),
                  CompanionButton(
                    label: l10n.songsNew,
                    icon: CompanionIcons.add,
                    ground: CompanionButtonGround.ink,
                    large: true,
                    onPressed: () => unawaited(makeNewSong(context)),
                  ),
                  Text(
                    l10n.songsWhere,
                    textAlign: TextAlign.center,
                    style: context.type.small.copyWith(color: colors.dim),
                  ),
                ],
              ),
            ),
          ),
        ),
        // A phone has no other place for it here.
        if (!context.isWide)
          Positioned(
            left: scale(3),
            top: scale(12),
            child: const WayToConsole(),
          ),
      ],
    );
  }
}
