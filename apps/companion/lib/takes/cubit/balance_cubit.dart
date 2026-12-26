import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

part 'balance_state.dart';

/// The tracks of a take, and how loud the player has each. There are none until
/// all of them are on this device.
class BalanceCubit extends Cubit<BalanceState> {
  new({required this._takes, required this._edits, required this._takeId})
    : super(const BalanceState()) {
    _local = _takes.local.listen(_found);
  }

  final TakesRepository _takes;
  final EditRepository _edits;
  final String _takeId;
  late final StreamSubscription<void> _local;
  bool _isRead = false;
  bool _isKeeping = false;

  void _found(List<LocalTake> local) {
    final take = local.where((take) => take.id == _takeId).firstOrNull;
    if (take == null) return;
    if (!_isKeeping) emit(state._with(balance: take.balance));
    final folder = take.folder;
    if (_isRead || folder?.files != TakeFiles.everyTrack) return;
    _isRead = true;
    unawaited(_read(folder!.path));
  }

  Future<void> _read(String folder) async {
    try {
      final files = await _edits.read(
        EditSource(takeId: _takeId, folder: folder),
      );
      if (isClosed) return;
      final take = asPlayed(files);
      emit(
        state._with(
          take: take,
          inputs: [
            for (final TakeInput(:input) in files.timeline.inputs)
              if (files.inputs.containsKey(input)) input,
          ],
        ),
      );
      final pictures = <Uint8List>[];
      for (var track = 0; track < take.tracks.length; track++) {
        pictures.add(_shorten(await _edits.picture(take, track: track)));
        if (isClosed) return;
      }
      emit(state._with(pictures: pictures));
    } on EditSourceException {
      if (!isClosed) emit(state._with(isUnreadable: true));
    }
  }

  /// [picture] in as many peaks as that of the console.
  static Uint8List _shorten(EditPicture picture) {
    final EditPicture(:peaks) = picture;
    final short = Uint8List(kPeakCount);
    if (peaks.isEmpty) return short;
    for (var at = 0; at < kPeakCount; at++) {
      final from = at * peaks.length ~/ kPeakCount;
      // A short take has fewer than this.
      final to = math.max(from + 1, (at + 1) * peaks.length ~/ kPeakCount);
      short[at] = peaks.getRange(from, to).reduce(math.max);
    }
    return short;
  }

  /// Makes the track at [track] as loud as [gain] says. It is heard at once.
  void turn(int track, double gain) {
    final TakeBalance(:tracks, :inputs) = state.balance;
    final (:channel, :input) = state._soundOf(track);
    put(
      TakeBalance(
        tracks: {...tracks, ?channel: gain},
        inputs: {...inputs, ?input: gain},
      ),
    );
  }

  /// Has [balance] in place of the one now.
  void put(TakeBalance balance) {
    // Undo can come after the page is gone.
    if (isClosed) return unawaited(_takes.setBalance(_takeId, balance));
    emit(state._with(balance: balance));
    if (!_isKeeping) unawaited(_keep());
  }

  /// A finger is faster than what is kept: of the balances that come
  /// meanwhile, only the last one is.
  Future<void> _keep() async {
    _isKeeping = true;
    TakeBalance balance;
    try {
      do {
        balance = state.balance;
        await _takes.setBalance(_takeId, balance);
      } while (balance != state.balance);
    } finally {
      _isKeeping = false;
    }
  }

  @override
  Future<void> close() async {
    await _local.cancel();
    await super.close();
  }
}
