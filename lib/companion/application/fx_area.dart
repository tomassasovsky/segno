import 'package:companion_protocol/companion_protocol.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:settings_repository/settings_repository.dart';

/// The effect pedals, for the companion app: boards, knobs, the shelf and the
/// commands on them. It has nothing to show and runs no command yet.
class FxArea extends BridgeArea {
  /// Creates a [FxArea].
  const new({
    required this.looper,
    required this.settings,
    required this.fxPersistence,
    required this.fxEdits,
    required this.fxCatalogue,
    required this.log,
  });

  /// The rig whose chains it reads.
  final LooperRepository looper;

  /// The sounds the player saved.
  final SettingsRepository settings;

  /// Whether a session is loading.
  final FxChainPersistence fxPersistence;

  /// What changes the chains.
  final FxEdits fxEdits;

  /// The factory sounds.
  final FxCatalogueRepository fxCatalogue;

  /// Where what went wrong goes.
  final LogSink log;

  /// The small pictures of the pedals of [place].
  List<LookInfo> looksOf(BoardPlace place) => const [];

  /// Switches a pedal.
  Future<CommandAnswer> setPedalOn(
    SetPedalOn command, {
    required String deviceId,
  }) async => _unsupported;

  /// Turns a control of a pedal.
  Future<CommandAnswer> setKnob(SetKnob command) async => _unsupported;

  /// Puts a pedal on a board.
  Future<CommandAnswer> addPedal(
    AddPedal command, {
    required String deviceId,
  }) async => _unsupported;

  /// Takes a pedal off a board.
  Future<CommandAnswer> removePedal(
    RemovePedal command, {
    required String deviceId,
  }) async => _unsupported;

  /// Replaces what a board has with a sound.
  Future<CommandAnswer> loadSound(
    LoadSound command, {
    required String deviceId,
  }) async => _unsupported;

  /// Switches every pedal of a board.
  Future<CommandAnswer> setEffectsOn(
    SetEffectsOn command, {
    required String deviceId,
  }) async => _unsupported;

  /// Takes back one change of [deviceId].
  Future<CommandAnswer> undoEdit(
    UndoEdit command, {
    required String deviceId,
  }) async => _unsupported;

  static const _unsupported = CommandAnswer.refused(CommandReason.unsupported);
}
