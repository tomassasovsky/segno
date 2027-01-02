import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/backing/model/backing_mix.dart';
import 'package:segno/looper/application/backing_settings.dart';
import 'package:session_repository/session_repository.dart';

/// The backing's share of a Session (#1200 Part 5, plan D9), as the Session
/// coordinator sees it: what Save captures, what Open installs, and the
/// stop Open and New session make.
class SessionBackingPort {
  /// Joins the [_player] (prepared order and loaded item) and the [_settings]
  /// owners (mix, End and click pan).
  const new({required this._player, required this._settings});

  final BackingPlayer _player;
  final BackingSettings _settings;

  /// The durable setup a Save writes.
  SessionBacking get backing => _player.capture(_settings.mix);

  /// The durable click pan a Save writes.
  double get clickPan => _settings.clickPan;

  /// Stops the backing (Open and New session: plan D9, "prepared backing
  /// remains stopped").
  void stop() => _player.stop();

  /// The bytes the loaded files take.
  int get bytes => _player.heldBytes;

  /// Lets the loaded files go, for the loops of a Session that opens
  /// (SEG-288). [recall] brings them back.
  void letGo() => _player.clear();

  /// Loads what [backing] had loaded again, stopped at 0.
  Future<void> recall(SessionBacking backing) => _player.recall(backing);

  /// Installs a recalled Session's setup inside the registry's Session
  /// exclusion: the mix and click pan through their owners, then the
  /// prepared order and the loaded item, loaded again stopped at 0.
  Future<void> install(SessionBacking backing, double clickPan) async {
    await _settings.installSession(
      BackingMix(
        level: backing.level,
        pan: backing.pan,
        outputMask: backing.outputMask,
        end: backing.endMode,
      ),
      clickPan,
    );
    await _player.recall(backing);
  }
}
