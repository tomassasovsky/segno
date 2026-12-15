// Preset fixtures written by the tests: small XML documents in the shape of
// a Live preset, with invented values, gzipped here. No Ableton preset or
// data is copied into them (SEG-109's boundary).

import 'dart:convert';
import 'dart:io';

import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:segno_engine/segno_engine.dart'
    show MockAudioEngine, OpenMidiCaptures;

/// Drift's parameters in the engine's order, as the repository lists them.
final List<AbletonParameter> driftParameters = InstrumentRepository(
  engine: MockAudioEngine(),
  snapshots: const Stream.empty(),
  midiCaptures: OpenMidiCaptures(),
).parametersOfDevice('Drift');

/// Every Drift parameter's name in the engine's order, the fixed serial
/// number included.
final List<String> driftEngineNames = [
  for (final range in abletonDevices['Drift']!.parameters) range.name,
];

/// An invented value for [p], a quarter of the way up its range ([shift]
/// moves it), as the preset stores it.
String storedValue(AbletonParameter p, {double shift = 0}) => switch (p.kind) {
  AbletonParameterKind.toggle => shift == 0 ? 'true' : 'false',
  _ => p.settle(p.min + (p.max - p.min) * (0.25 + shift)).toString(),
};

/// Every Drift parameter's stored text, invented: the editable ones by
/// [storedValue], the fixed one (the serial number) a quarter up its range.
Map<String, String> driftStored({double shift = 0}) {
  final editable = {for (final p in driftParameters) p.name: p};
  return {
    for (final range in abletonDevices['Drift']!.parameters)
      range.name: switch (editable[range.name]) {
        final p? => storedValue(p, shift: shift),
        null => settleIn(
          range,
          range.min + (range.max - range.min) * (0.25 + shift),
        ).toString(),
      },
  };
}

/// The sound [driftStored] reads as.
AbletonSound driftSound({String preset = 'Bass One', double shift = 0}) =>
    AbletonSound(
      device: 'Drift',
      presetName: preset,
      values: {
        for (final MapEntry(:key, :value) in driftStored(shift: shift).entries)
          key: switch (value) {
            'true' => 1.0,
            'false' => 0.0,
            _ => double.parse(value),
          },
      },
    );

/// A device preset file's bytes: [device] storing [stored] as `<Manual>`
/// values.
List<int> devicePreset(String device, Map<String, String> stored) {
  final parameters = [
    for (final MapEntry(:key, :value) in stored.entries)
      '<$key><Manual Value="$value" /></$key>',
  ];
  return _gzipped('<$device><LomId Value="0" />${parameters.join()}</$device>');
}

/// A rack preset file's bytes.
List<int> rackPreset() => _gzipped(
  '<GroupDevicePreset><Device><InstrumentGroupDevice>'
  '<LomId Value="0" /></InstrumentGroupDevice></Device></GroupDevicePreset>',
);

/// Writes [bytes] to [path] under [root], making its folders.
void writePreset(Directory root, String path, List<int> bytes) =>
    File('${root.path}/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes);

List<int> _gzipped(String body) => gzip.encode(
  utf8.encode(
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<Ableton MajorVersion="5" MinorVersion="12.0_00000" '
    'Creator="Segno test">$body</Ableton>',
  ),
);
