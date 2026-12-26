import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion/app/app_tab.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:songs_repository/songs_repository.dart';

part 'tabs_state.dart';

/// Which tab is open: it is the same one when the app opens again, the console
/// sends what it shows, and the screen stays on while it is played with.
class TabsCubit extends Cubit<TabsState> {
  new({required this._console, required this._songs, required this._screen})
    : super(const TabsState()) {
    _states = _console.states.listen((_) => _light());
    _failures = _songs.failures.listen(_failed);
  }

  final ConsoleRepository _console;
  final SongsRepository _songs;
  final ScreenRepository _screen;
  late final StreamSubscription<void> _states;
  late final StreamSubscription<void> _failures;
  StreamSubscription<void>? _place;

  /// Reads the songs, and opens the tab of the last time.
  Future<void> start() async {
    SongsTrouble? trouble;
    try {
      await _songs.load();
    } on SongsException {
      trouble = const SongsUnread();
    }
    if (isClosed) return;
    _place = _songs.place
        .take(1)
        .listen((place) => _restore(place, trouble: trouble));
  }

  void _restore(PlayingPlace place, {required SongsTrouble? trouble}) {
    // The player may have been quicker.
    final tab = state.tab ?? _tabCalled(place.page);
    emit(TabsState(tab: tab, trouble: trouble));
    _show(tab);
  }

  /// The player is on [tab] now.
  Future<void> opened(AppTab tab) async {
    if (tab == state.tab) return;
    emit(TabsState(tab: tab, trouble: state.trouble));
    _show(tab);
    await _songs.setPlace((place) => place.onPage(tab.name));
  }

  static AppTab _tabCalled(String? name) => AppTab.values.firstWhere(
    (tab) => tab.name == name,
    orElse: () => AppTab.mix,
  );

  void _show(AppTab tab) {
    _console.show(tab.page);
    _light();
  }

  void _light() {
    final tab = state.tab;
    if (tab == null) return;
    final hasConsole = switch (_console.state.link) {
      ConsoleLinkStatus.online ||
      ConsoleLinkStatus.quiet ||
      ConsoleLinkStatus.connecting => true,
      _ => false,
    };
    // Not for a page that only says that there is no console.
    if (tab.isPlaying && (hasConsole || !tab.needsConsole)) {
      _screen.hold(this);
    } else {
      _screen.release(this);
    }
  }

  void _failed(SongsException _) {
    final number = switch (state.trouble) {
      SongsUnkept(:final number) => number + 1,
      _ => 1,
    };
    emit(
      TabsState(
        tab: state.tab,
        trouble: SongsUnkept(number: number),
      ),
    );
  }

  @override
  Future<void> close() async {
    _screen.release(this);
    unawaited(_states.cancel());
    unawaited(_failures.cancel());
    unawaited(_place?.cancel());
    await super.close();
  }
}
