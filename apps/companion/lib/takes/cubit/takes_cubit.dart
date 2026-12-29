import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

part 'takes_state.dart';

/// Joins the takes of the console with those of this device, and keeps which
/// one is open.
class TakesCubit extends Cubit<TakesState> {
  new({required this._console, required this._takes, required this._edits})
    : super(TakesState(link: _console.state.link)) {
    _hearing = [
      _takes.local.listen((local) {
        final before = _whole;
        _local = local;
        _show();
        // Not at each step of a finger on a fader: it reads every edit.
        final now = _whole;
        if (now.length != before.length || !now.containsAll(before)) {
          unawaited(refresh());
        }
      }),
      _console.watchValue<TakesInfo>(StateKeys.takes).listen((info) {
        _told = info?.items;
        _show();
      }),
      _console.states.listen((_) => _show()),
    ];
  }

  final ConsoleRepository _console;
  final TakesRepository _takes;
  final EditRepository _edits;
  late final List<StreamSubscription<void>> _hearing;

  List<LocalTake> _local = const [];
  List<TakeItem>? _told;
  final Set<String> _edited = {};

  /// The takes that can have an edit.
  Set<String> get _whole => {
    for (final take in _local)
      if (take.folder?.files == TakeFiles.everyTrack) take.id,
  };

  /// Reads again which takes have an edit: Edit covers this page and says
  /// nothing.
  Future<void> refresh() async {
    for (final id in _whole) {
      final isEdited = await _edits.hasEdit(id);
      if (isClosed) return;
      isEdited ? _edited.add(id) : _edited.remove(id);
    }
    _show();
  }

  /// Shows only the takes with a star, or all of them.
  void toggleOnlyKept() => _show(onlyKept: !state.onlyKept);

  /// Opens a take.
  void open(Take take) => _show(open: () => take);

  /// Goes back to the list.
  void back() => _show(open: () => null);

  /// Gives a take the player's star, or takes it away.
  void toggleKept(Take take) =>
      unawaited(_takes.setKept(take.id, kept: !take.isKept));

  void _show({bool? onlyKept, Take? Function()? open}) {
    if (isClosed) return;
    final takes = _join();
    final opened = open == null ? state.open : open();
    emit(
      TakesState(
        takes: takes,
        isTold: _told != null,
        link: _console.state.link,
        onlyKept: onlyKept ?? state.onlyKept,
        open:
            takes.where((take) => take.id == opened?.id).firstOrNull ?? opened,
      ),
    );
  }

  List<Take> _join() {
    final local = {for (final take in _local) take.id: take};
    final told = _told ?? const <TakeItem>[];
    final takes = [
      for (final item in told)
        _takeOf(item.id, item: item, here: local[item.id]),
    ];
    final onConsole = {for (final item in told) item.id};
    for (final take in _local) {
      // One with a star that is nowhere has not even a name.
      if (take.folder == null || onConsole.contains(take.id)) continue;
      final only = _takeOf(take.id, here: take);
      // The console's order stays as it is.
      final older = takes.indexWhere((other) => _isOlder(other, only));
      takes.insert(older < 0 ? takes.length : older, only);
    }
    return takes;
  }

  static bool _isOlder(Take take, Take than) => switch ((take.at, than.at)) {
    (final at?, final other?) => at.isBefore(other),
    (null, _?) => true,
    _ => false,
  };

  Take _takeOf(String id, {TakeItem? item, LocalTake? here}) {
    final folder = here?.folder;
    final trim = here?.trim;
    Duration? timeOf(int? frame) => frame == null || folder == null
        ? null
        : Duration(
            microseconds:
                frame * Duration.microsecondsPerSecond ~/ folder.sampleRate,
          );
    return Take(
      id: id,
      name: item?.name ?? folder!.name,
      at: item?.at ?? folder?.at,
      length:
          timeOf(folder?.frames) ??
          Duration(
            microseconds: (item!.seconds * Duration.microsecondsPerSecond)
                .round(),
          ),
      trimStart: timeOf(trim?.from) ?? Duration.zero,
      trimEnd: timeOf(trim?.to),
      stems: item?.stems,
      isOnlyHere: _told != null && item == null,
      here: folder?.files,
      isKept: here?.kept ?? false,
      isBalanced: !(here?.balance.isAsPlayed ?? true),
      isEdited: _edited.contains(id),
    );
  }

  @override
  Future<void> close() async {
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
