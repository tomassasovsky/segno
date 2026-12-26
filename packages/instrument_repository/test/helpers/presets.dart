// Preset fixtures written by the tests: small XML documents in the shape of
// a Live preset, with invented values, gzipped here. No Ableton preset or
// data is copied into them (SEG-109's boundary).

// The fixtures' markup is split across adjacent strings at tag boundaries.
// ignore_for_file: missing_whitespace_between_adjacent_strings

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:instrument_repository/src/ableton_effects.dart';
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

/// Every parameter of [device] as a preset stores it, invented by
/// [storedValue].
Map<String, String> deviceStored(String device, {double shift = 0}) => {
  for (final p in InstrumentRepository(
    engine: MockAudioEngine(),
    snapshots: const Stream.empty(),
    midiCaptures: OpenMidiCaptures(),
  ).parametersOfDevice(device))
    p.name: storedValue(p, shift: shift),
};

/// A device preset file's bytes: [device] storing [stored] as `<Manual>`
/// values, each inside the elements its name's path gives.
List<int> devicePreset(String device, Map<String, String> stored) =>
    _gzipped('<$device><LomId Value="0" />${_markup(_tree(stored))}</$device>');

/// A sample player preset file's bytes: [device] storing [stored] as
/// [devicePreset] does, and one sample zone for each of [zones], storing its
/// settings the same way.
List<int> samplerPreset(
  String device,
  Map<String, String> stored,
  List<Map<String, String>> zones,
) {
  final parts = [
    for (final zone in zones)
      '<MultiSamplePart Id="0">${_markup(_tree(zone))}</MultiSamplePart>',
  ].join();
  final body = _markup(_tree(stored)).replaceFirst(
    '<Player>',
    '<Player><MultiSampleMap><SampleParts>$parts</SampleParts>'
        '</MultiSampleMap>',
  );
  return _gzipped('<$device><LomId Value="0" />$body</$device>');
}

/// [values] as elements, one inside another at each `/` of a name.
Map<String, Object> _tree(Map<String, String> values) {
  final root = <String, Object>{};
  for (final MapEntry(:key, :value) in values.entries) {
    final path = key.split('/');
    var group = root;
    for (final name in path.take(path.length - 1)) {
      group = (group[name] ??= <String, Object>{}) as Map<String, Object>;
    }
    group[path.last] = value;
  }
  return root;
}

/// [group]'s elements; a connection is one element name with its target in
/// an attribute.
String _markup(Map<String, Object> group, {bool connections = false}) {
  final out = StringBuffer();
  for (final MapEntry(:key, :value) in group.entries) {
    if (value is! Map<String, Object>) {
      out.write('<$key><Manual Value="$value" /></$key>');
    } else if (connections) {
      out.write('<Connection TargetId="$key">${_markup(value)}</Connection>');
    } else {
      final inner = _markup(value, connections: key == 'ModulationConnections');
      out.write('<$key>$inner</$key>');
    }
  }
  return out.toString();
}

/// A rack preset file's bytes: a rack around [chains] ([rackChain]).
List<int> rackPreset([
  List<String> chains = const [],
  String device = 'InstrumentGroupDevice',
  Map<String, String> stored = const {'On': 'true'},
  List<String> returns = const [],
]) => _gzipped(
  chainRack(chains, device: device, stored: stored, returns: returns),
);

/// A rack as a chain's device: [device] storing [stored], around [chains] and
/// [returns].
String chainRack(
  List<String> chains, {
  String device = 'InstrumentGroupDevice',
  Map<String, String> stored = const {'On': 'true'},
  List<String> returns = const [],
}) =>
    '<GroupDevicePreset><Device><$device><LomId Value="0" />'
    '${_markup(stored)}</$device></Device>'
    '<BranchPresets>${chains.join()}</BranchPresets>'
    '<ReturnBranchPresets>${returns.join()}</ReturnBranchPresets>'
    '</GroupDevicePreset>';

/// A rack's chain of [devices] ([chainDevice], [chainRack]). [mixer] is what
/// its mixer stores over its start, null for a chain without one; [keys] is
/// its key zone, [zone] what else its zone stores, [selector] its chain
/// selector zone and [selectorFades] where that is at full level. [output] is
/// where its sound goes, and [sends] the gain it sends each return, null for
/// one that is not connected.
String rackChain(
  List<String> devices, {
  Map<String, String>? mixer = const {},
  bool soloed = false,
  (int, int) keys = (0, 127),
  (int, int) selector = (0, 0),
  (int, int)? selectorFades,
  Map<String, String> zone = const {},
  String? output,
  List<double?> sends = const [],
}) {
  final settings = _markup({
    'On': 'true',
    'Speaker': 'true',
    'Volume': '1',
    'Panorama': '0',
    ...?mixer,
  });
  String send(double? gain) =>
      '<AudioBranchSendInfo><Send><Manual Value="${gain ?? 1}" /></Send>'
      '<EnabledByUser Value="${gain != null}" /></AudioBranchSendInfo>';
  final routing =
      '<SendInfos>${sends.map(send).join()}</SendInfos>'
      '<RoutingHelper><Routable>'
      '${output == null ? '' : '<Target Value="$output" />'}'
      '</Routable></RoutingHelper>';
  final (fadeFrom, fadeTo) = selectorFades ?? selector;
  final (low, high) = keys;
  final (from, to) = selector;
  final zones = _markup(
    _tree({'KeyRange/Min': '$low', 'KeyRange/Max': '$high', ...zone}),
  );
  return '<InstrumentBranchPreset Id="0"><Name Value="" />'
      '<IsSoloed Value="$soloed" />'
      '<DevicePresets>${devices.join()}</DevicePresets>'
      '<MixerPreset><AbletonDevicePreset Id="0"><Device>'
      '<AudioBranchMixerDevice Id="0">${mixer == null ? '' : settings}'
      '$routing'
      '</AudioBranchMixerDevice></Device></AbletonDevicePreset></MixerPreset>'
      '<BranchSelectorRange><Min Value="$from" /><Max Value="$to" />'
      '<CrossfadeMin Value="$fadeFrom" /><CrossfadeMax Value="$fadeTo" />'
      '</BranchSelectorRange>'
      '<ZoneSettings>$zones</ZoneSettings></InstrumentBranchPreset>';
}

/// A chain's device [device] storing [stored].
String chainDevice(String device, Map<String, String> stored) =>
    '<AbletonDevicePreset Id="0"><Device><$device Id="0">'
    '<LomId Value="0" />${_markup(_tree(stored))}</$device></Device>'
    '</AbletonDevicePreset>';

/// A chain's Max for Live device: a MIDI effect of the patch [patch] storing
/// [parameters] by their names, and [settings] beside them.
String maxDevice(
  String patch, {
  Map<String, num> parameters = const {},
  Map<String, num> settings = const {},
}) {
  final hex = [
    for (final byte in utf8.encode(
      jsonEncode({
        for (final MapEntry(:key, :value) in settings.entries) key: [value],
      }),
    ))
      byte.toRadixString(16).padLeft(2, '0'),
  ].join();
  final stored = [
    for (final MapEntry(:key, :value) in parameters.entries)
      // One element, split where no whitespace belongs.
      // ignore: no_adjacent_strings_in_list
      '<MxDFloatParameter Id="0"><Name Value="$key" />'
          '<Timeable><Manual Value="$value" /></Timeable></MxDFloatParameter>',
  ];
  return '<AbletonDevicePreset Id="0"><Device><MxDeviceMidiEffect Id="0">'
      '<On><Manual Value="true" /></On>'
      '<PatchSlot><Value><FileRef>'
      '<RelativePath Value="Max Devices/$patch.amxd" />'
      '</FileRef></Value></PatchSlot>'
      '<ParameterList><ParameterList>'
      '${stored.join()}'
      '</ParameterList></ParameterList>'
      '<BlobSlot><Value><MxDBlob><Blob>$hex</Blob></MxDBlob></Value></BlobSlot>'
      '</MxDeviceMidiEffect></Device></AbletonDevicePreset>';
}

/// Every parameter of the effect [device] as a preset stores it, invented:
/// on, and the others at 0.5.
Map<String, String> effectStored(String device) => {
  for (final name in abletonEffects[device]!.parameters)
    name: name == 'On' ? 'true' : '0.5',
};

/// The effect [effectStored] reads as.
AbletonEffect effectOf(String device) => AbletonEffect(
  device: device,
  values: {
    for (final name in abletonEffects[device]!.parameters)
      name: name == 'On' ? 1 : 0.5,
  },
);

/// A Simpler preset file's bytes: one zone, playing the sample at [place].
List<int> simplerPreset(String place) => _gzipped(
  '<OriginalSimpler><Player><MultiSampleMap><SampleParts>'
  '<MultiSamplePart Id="0"><SampleRef><FileRef>'
  '<RelativePath Value="$place" /></FileRef></SampleRef></MultiSamplePart>'
  '</SampleParts></MultiSampleMap></Player></OriginalSimpler>',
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

/// A wavetable file's bytes: [samples] as 16-bit mono PCM.
List<int> wavetableFile(Float32List samples) {
  final data = ByteData(44 + samples.length * 2)
    ..setUint32(4, 36 + samples.length * 2, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 44100, Endian.little)
    ..setUint32(28, 88200, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(40, samples.length * 2, Endian.little);
  final bytes = data.buffer.asUint8List()
    ..setAll(0, 'RIFF'.codeUnits)
    ..setAll(8, 'WAVEfmt '.codeUnits)
    ..setAll(36, 'data'.codeUnits);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(44 + i * 2, (samples[i] * 32768).round(), Endian.little);
  }
  return bytes;
}
