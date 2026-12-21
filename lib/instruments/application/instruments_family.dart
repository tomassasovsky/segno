import 'dart:convert';

import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart'
    show LiveSource, LooperRepository, areInstrumentSources;
import 'package:segno/instruments/model/instrument_param.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:settings_repository/settings_repository.dart';

/// The instruments working copy (#1197) as an owned settings family: one
/// stored record, applied to the engine through [InstrumentRepository]
/// before it is confirmed. A controller's write names the [InstrumentParam]
/// it moves as its address, and live differs from durable only in those: a
/// value held by a button. Every applied copy is also reported to the
/// looper as its instrument sources (#1197), so the source predicate, the
/// live source list and the bindings keyed by an instrument follow it.
final class InstrumentsFamily
    implements SettingsFamily<InstrumentsWorkingCopy, String?> {
  /// Binds the family to [_instruments] and [_settings]' record.
  new({
    required this._instruments,
    required this._settings,
    required this._looper,
  });

  /// The edit tag of a controller's write to one parameter.
  static const controllerEdit = #controller;

  final InstrumentRepository _instruments;
  final LooperRepository _looper;
  final SettingsRepository _settings;
  InstrumentsWorkingCopy _live = const InstrumentsWorkingCopy();
  InstrumentsWorkingCopy _durable = const InstrumentsWorkingCopy();

  @override
  OwnedSetting get key => OwnedSetting.instruments;

  @override
  List<Object?> get addresses => const [null];

  /// Every value [request] would take: a patch's parameters in range, and
  /// each instrument and label in its own instrument slot. A device's
  /// values are kept as written; one this build cannot play leaves its slot
  /// silent and is reported unavailable.
  @override
  bool validate(InstrumentsWorkingCopy value) =>
      value.instruments.every(
        (i) => switch (i.sound) {
          PatchSound(:final params) =>
            params.length == 3 && params.every((v) => v >= 0 && v <= 100),
          AbletonSound() => true,
        },
      ) &&
      areInstrumentSources(sourcesOf(value));

  /// The exact stored bytes, after checking they decode.
  @override
  Future<String?> readCheckpoint(Object? address) async {
    final record = await _settings.readInstrumentsCheckpoint();
    if (record != null) _decode(record);
    return record;
  }

  @override
  Future<void> writeCheckpoint(Object? address, String? checkpoint) =>
      _settings.restoreInstrumentsCheckpoint(checkpoint);

  /// The record for [durable]; [stored] when it already holds it, so an
  /// absent record is not written for an empty copy.
  @override
  String? checkpointOf(
    InstrumentsWorkingCopy durable,
    Object? address,
    String? stored,
  ) {
    final current = stored == null
        ? const InstrumentsWorkingCopy()
        : _decode(stored);
    return current == durable ? stored : jsonEncode(durable.toJson());
  }

  /// The parameters an edit changed or took away, with their instrument or
  /// its sound: a controller's older value is not written over them.
  @override
  List<Object?> supersededBy(
    Object? address,
    InstrumentsWorkingCopy before,
    InstrumentsWorkingCopy after,
  ) => [
    for (final i in before.instruments)
      if (i.sound case PatchSound(:final id, :final params))
        for (final (index, parameter) in _instruments.parametersOf(id).indexed)
          if (switch (after.byId(i.id)?.sound) {
            PatchSound(id: final now, params: final values) =>
              now != id || values[index] != params[index],
            _ => true,
          })
            (instrument: i.id, key: parameter.key),
  ];

  /// A controller's write saves the one parameter it names. An edit saves
  /// everything it wrote except the values held by a button, which keep
  /// what is saved.
  @override
  InstrumentsWorkingCopy durableAfter(
    InstrumentsWorkingCopy durable,
    InstrumentsWorkingCopy written,
    Object? address,
  ) {
    if (address is InstrumentParam) {
      final setting = instrumentParamIn(_instruments, written, address);
      return withInstrumentParam(_instruments, durable, address, setting!);
    }
    var saved = written;
    for (final i in written.instruments) {
      final sound = i.sound;
      final live = _live.byId(i.id)?.sound;
      final kept = durable.byId(i.id)?.sound;
      if (sound is! PatchSound ||
          live is! PatchSound ||
          kept is! PatchSound ||
          live == kept ||
          live.id != sound.id ||
          kept.id != sound.id) {
        continue;
      }
      saved = saved.replace(
        i.copyWith(
          sound: PatchSound(
            id: sound.id,
            params: List.unmodifiable([
              for (final (p, value) in sound.params.indexed)
                if (value == live.params[p]) kept.params[p] else value,
            ]),
          ),
        ),
      );
    }
    return saved;
  }

  /// An absent record is no instruments.
  @override
  InstrumentsWorkingCopy restoreValue(Map<Object?, String?> checkpoints) {
    final record = checkpoints[null];
    return record == null ? const InstrumentsWorkingCopy() : _decode(record);
  }

  /// An unreadable record cannot be trusted, so Retry stores no instruments
  /// (owner rule 5: uncertain state is dropped with the owner's notice).
  @override
  String? repair(Object? address) => null;

  @override
  InstrumentsWorkingCopy get live => _live;

  @override
  InstrumentsWorkingCopy get durable => _durable;

  @override
  bool get captureLocked => false;

  @override
  bool get recoveryRequired => false;

  @override
  Stream<EngineResult> get failures => const Stream.empty();

  /// Drives the engine from [live] and reports its sources to the looper; a
  /// copy either refuses changes nothing, and the owner rolls the stored
  /// record back. The sources are checked before the engine is driven, so
  /// an applied copy is always reported. A controller's write ([edit] is
  /// [controllerEdit]) leaves auditions and drafts as they are.
  @override
  EngineResult request(
    InstrumentsWorkingCopy live,
    InstrumentsWorkingCopy durable,
    Object? edit,
  ) {
    final sources = sourcesOf(live);
    if (!areInstrumentSources(sources)) return EngineResult.invalid;
    final result = edit == controllerEdit
        ? _instruments.applyParams(live)
        : _instruments.apply(live);
    if (!result.isOk) return result;
    _live = live;
    _durable = durable;
    _looper.setInstrumentSources(sources);
    return result;
  }

  /// [copy]'s instruments and kept labels as the looper's sources.
  static List<LiveSource> sourcesOf(InstrumentsWorkingCopy copy) => [
    for (final i in copy.instruments)
      LiveSource.instrument(slot: i.slot, instrument: i.id, name: i.name),
    for (final t in copy.tombstones)
      LiveSource.removedInstrument(slot: t.slot, name: t.name),
  ];

  /// The repository retries what the engine cannot take yet, so an applied
  /// copy is final here.
  @override
  Future<EngineResult> settle() => Future.syncValue(EngineResult.ok);

  @override
  EngineResult recover() => EngineResult.ok;

  /// A new session or device lifetime ends what buttons held: the saved
  /// values play again.
  @override
  void retireLive() {
    if (_live == _durable) return;
    request(_durable, _durable, controllerEdit);
  }

  static InstrumentsWorkingCopy _decode(String record) =>
      InstrumentsWorkingCopy.fromJson(
        jsonDecode(record) as Map<String, dynamic>,
      );
}
