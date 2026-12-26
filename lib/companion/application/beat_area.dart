import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';

/// The click, the time signature and the instruments, for the companion app.
/// It has nothing to show and runs no command yet.
class BeatArea extends BridgeArea {
  /// Creates a [BeatArea].
  const new({
    required this.looper,
    required this.fxPersistence,
    required this.tempo,
    required this.timing,
    required this.instruments,
    required this.takeLocked,
    required this.log,
  });

  /// The rig whose locks it asks.
  final LooperRepository looper;

  /// Whether a session is loading.
  final FxChainPersistence fxPersistence;

  /// The click and the time signature.
  final TempoSettings tempo;

  /// When a recording starts.
  final RecordTimingSettings timing;

  /// The instruments, or null on a console with none.
  final InstrumentSettings? instruments;

  /// Whether the console takes no new instrument now.
  final bool Function() takeLocked;

  /// Where what went wrong goes.
  final LogSink log;

  /// Sets the time signature.
  Future<CommandAnswer> setSignature(SetSignature command) async =>
      _unsupported;

  /// Sets when the click is heard.
  Future<CommandAnswer> setClickMode(SetClickMode command) async =>
      _unsupported;

  /// Sets how loud the click is.
  Future<CommandAnswer> setClickLevel(SetClickLevel command) async =>
      _unsupported;

  /// Sets when a recording starts.
  Future<CommandAnswer> setRecordTiming(SetRecordTiming command) async =>
      _unsupported;

  /// Plays one note of a kit.
  Future<CommandAnswer> hitPad(HitPad command) async => _unsupported;

  /// Adds a kit.
  Future<CommandAnswer> addKit(AddKit command) async => _unsupported;

  /// Gives a kit another sound.
  Future<CommandAnswer> setKitSound(SetKitSound command) async => _unsupported;

  static const _unsupported = CommandAnswer.refused(CommandReason.unsupported);
}
