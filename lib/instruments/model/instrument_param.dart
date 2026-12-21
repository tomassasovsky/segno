import 'package:instrument_repository/instrument_repository.dart';

/// One parameter of one instrument's patch (#1197): the instrument by its
/// id and the parameter by its key (`cutoff`). An instrument whose sound has
/// no such parameter has none.
typedef InstrumentParam = ({String instrument, String key});

/// The setting (0..100) [at] has in [copy], or null when its instrument is
/// gone or plays a sound without that parameter.
double? instrumentParamIn(
  InstrumentRepository instruments,
  InstrumentsWorkingCopy copy,
  InstrumentParam at,
) => switch (copy.byId(at.instrument)?.sound) {
  PatchSound(:final id, :final params) => switch (instruments
      .parametersOf(id)
      .indexWhere((p) => p.key == at.key)) {
    -1 => null,
    final index => params[index],
  },
  _ => null,
};

/// [copy] with [at] at [setting]; throws a [StateError] when [copy] has no
/// such parameter.
InstrumentsWorkingCopy withInstrumentParam(
  InstrumentRepository instruments,
  InstrumentsWorkingCopy copy,
  InstrumentParam at,
  double setting,
) {
  final instrument = copy.byId(at.instrument);
  if (instrument?.sound case PatchSound(:final id, :final params)) {
    final index = instruments
        .parametersOf(id)
        .indexWhere((p) => p.key == at.key);
    if (index >= 0) {
      return copy.replace(
        instrument!.copyWith(
          sound: PatchSound(
            id: id,
            params: List.unmodifiable([...params]..[index] = setting),
          ),
        ),
      );
    }
  }
  throw StateError('${at.instrument} has no ${at.key}');
}
