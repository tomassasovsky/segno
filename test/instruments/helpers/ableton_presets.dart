// Live preset listings for the app's tests: presets made here with invented
// values, never read from a Live preset file (SEG-109's boundary).

import 'dart:async';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layouts.dart';
import 'package:segno/instruments/view/meld_editor_layout.dart';
import 'package:segno/instruments/view/operator_editor_layout.dart';
import 'package:segno/instruments/view/wavetable_editor_layout.dart';
import 'package:segno_engine/segno_engine.dart'
    show MockAudioEngine, OpenMidiCaptures;

/// Internal's presets folder in these tests.
const String internalPresetsRoot = '/presets';

/// The USB drive the tests plug in.
const DrivePresets stageKit = DrivePresets(
  generation: 3,
  label: 'STAGE KIT',
  path: '/media/stage-kit',
);

/// One preset a test lists: [device]'s preset [name] in Live folder
/// [folder] ('' at the top), found at [root] (Internal's, or a drive's
/// path).
class FixturePreset {
  /// Creates a [FixturePreset].
  const new(
    this.name, {
    this.device = 'Drift',
    this.folder = 'Bass',
    this.root = internalPresetsRoot,
    this.rack = false,
    this.unreadable = false,
    this.shift = 0,
  });

  /// The preset's name.
  final String name;

  /// The device it is for.
  final String device;

  /// Its Live folder.
  final String folder;

  /// Where it was found.
  final String root;

  /// Whether it is a rack. An instrument rack (`InstrumentGroupDevice`) holds
  /// a Drift, and a drum rack (`DrumGroupDevice`) two pads with one; both
  /// play, unless [unreadable]. Any other holds nothing.
  final bool rack;

  /// Whether one of its values cannot be read.
  final bool unreadable;

  /// Moves every invented value up from a quarter of its range.
  final double shift;

  /// The path it is listed under.
  String get path => [
    root,
    if (folder.isNotEmpty) folder,
    '$name.${rack ? 'adg' : 'adv'}',
  ].join('/');
}

/// Every Drift value [parameters] lists a quarter up its range ([shift]
/// moves it), as a preset stores it, with the serial number Drift keeps.
Map<String, StoredValue> driftStored(
  List<AbletonParameter> parameters, {
  double shift = 0,
}) => {
  for (final p in parameters)
    p.name: StoredValue(switch (p.kind) {
      AbletonParameterKind.toggle => shift == 0 ? 'true' : 'false',
      _ => '${p.settle(p.min + (p.max - p.min) * (0.25 + shift))}',
    }),
  'Global_SerialNumber': const StoredValue('1234'),
};

/// Every value of a device with no editor, a quarter up its range ([shift]
/// moves it), as a preset stores it; nothing for a device Segno lacks.
Map<String, StoredValue> deviceStored(String device, {double shift = 0}) {
  final repository = InstrumentRepository(
    engine: MockAudioEngine(),
    snapshots: const Stream.empty(),
    midiCaptures: OpenMidiCaptures(),
  );
  final parameters = repository.parametersOfDevice(device);
  unawaited(repository.dispose());
  return {
    for (final p in parameters)
      p.name: StoredValue(switch (p.kind) {
        AbletonParameterKind.toggle => 'true',
        _ => '${p.settle(p.min + (p.max - p.min) * (0.25 + shift))}',
      }),
  };
}

/// The sound a Drift [FixturePreset] plays.
AbletonSound driftSoundOf(
  List<AbletonParameter> parameters,
  FixturePreset preset,
) => AbletonSound(
  device: 'Drift',
  presetName: preset.name,
  values: {
    for (final MapEntry(:key, :value) in driftStored(
      parameters,
      shift: preset.shift,
    ).entries)
      key: switch (value.raw) {
        'true' => 1.0,
        'false' => 0.0,
        final raw => double.parse(raw),
      },
  },
);

/// A scan that lists [presets] under each root it is given; a root in
/// [held] is listed once its completer completes.
PresetScan fixtureScan(
  List<AbletonParameter> parameters,
  List<FixturePreset> presets, {
  Map<String, Completer<void>> held = const {},
}) =>
    (
      root, {
      required stopped,
      stopRequested,
      filesRead,
      wavetablesInto,
      samplesInto,
      keepsRack,
    }) async {
      await held[root.path]?.future;
      filesRead?.call();
      return PresetLibrary([
        for (final p in presets)
          if (p.root == root.path)
            LibraryEntry(
              path: p.path,
              name: p.name,
              folderPath: [if (p.folder.isNotEmpty) p.folder],
              preset: AbletonPreset(
                device: p.device,
                kind: p.rack ? PresetKind.rack : PresetKind.device,
                name: p.name,
                folderPath: [if (p.folder.isNotEmpty) p.folder],
                values: {
                  ...p.device == 'Drift'
                      ? driftStored(parameters, shift: p.shift)
                      : deviceStored(p.device, shift: p.shift),
                  if (p.unreadable)
                    'Filter_Frequency': const StoredValue('loud'),
                },
                unread: const [],
                rack: !p.rack
                    ? null
                    : switch (p.device) {
                        'InstrumentGroupDevice' => _driftRack(parameters, p),
                        'DrumGroupDevice' => _driftRack(
                          parameters,
                          p,
                          pads: const [36, 38],
                        ),
                        _ => null,
                      },
              ),
            ),
      ]);
    };

/// What the rack [preset] holds: a chain with a Drift at half its volume, or
/// one for each of a drum rack's [pads].
RackContents _driftRack(
  List<AbletonParameter> parameters,
  FixturePreset preset, {
  List<int?> pads = const [null],
}) => RackContents(
  values: const {'On': StoredValue('true')},
  chains: [
    for (final note in pads)
      RackChain(
        name: '',
        soloed: false,
        zone: {if (note != null) 'ReceivingNote': StoredValue('${128 - note}')},
        mixer: const {
          'On': StoredValue('true'),
          'Volume': StoredValue('0.5'),
          'Panorama': StoredValue('0'),
        },
        devices: [
          AbletonPreset(
            device: preset.unreadable ? 'A device Segno lacks' : 'Drift',
            kind: PresetKind.device,
            name: '',
            folderPath: const [],
            values: driftStored(parameters, shift: preset.shift),
            unread: const [],
          ),
        ],
      ),
  ],
);

/// An Ableton library listing [presets] on Internal and, while [drives]
/// lists it, on [stageKit].
AbletonLibraryRepository fixtureLibrary(
  List<AbletonParameter> parameters,
  List<FixturePreset> presets, {
  Stream<List<DrivePresets>> drives = const Stream.empty(),
  Map<String, Completer<void>> held = const {},
}) => AbletonLibraryRepository(
  scan: fixtureScan(parameters, presets, held: held),
  internalRoot: () async => internalPresetsRoot,
  drives: drives,
  beginDriveRead: (_) =>
      (stopRequested: Completer<void>().future, release: () {}),
);

/// The Bass folder of pen 54's `Ableton presets` card: two of one name in
/// two places, one rack, one that cannot be read.
const List<FixturePreset> bassPresets = [
  FixturePreset('Deep Round'),
  FixturePreset('Deep Round', root: '/media/stage-kit', shift: 0.1),
  FixturePreset('Glass Sub', shift: 0.2),
  FixturePreset('Low Stack', rack: true),
  FixturePreset('Rubber Low', root: '/media/stage-kit', unreadable: true),
  FixturePreset('Wide Mono', root: '/media/stage-kit', shift: 0.3),
];

/// Pen 54's library: Drift's 54 presets in five folders (Bass's from
/// [bassPresets]), one preset of each other device Segno plays, and one of
/// a device it does not;
/// [morePlucks] adds Internal presets, so a listing still reading the
/// drive counts 54 too.
List<FixturePreset> penLibrary({int morePlucks = 0}) => [
  ...bassPresets,
  for (final (folder, count) in [
    ('Keys', 12),
    ('Leads', 14),
    ('Pads', 12),
    ('Plucks', 10 + morePlucks),
  ])
    for (var i = 1; i <= count; i++)
      FixturePreset('$folder $i', folder: folder, shift: i / 100),
  for (final device in const [
    'UltraAnalog',
    'Collision',
    'LoungeLizard',
    'InstrumentMeld',
    'Operator',
    'StringStudio',
    'InstrumentVector',
  ])
    FixturePreset(
      '${abletonDeviceName(device)} One',
      device: device,
      folder: '',
    ),
  // A rack that does not play.
  const FixturePreset(
    'Kit One',
    device: 'InstrumentGroupDevice',
    folder: '',
    rack: true,
    unreadable: true,
  ),
];

/// Instrument racks, one of them with a device Segno lacks.
final List<FixturePreset> rackPresets = [
  for (final (name, plays) in [
    ('Amber Pad', true),
    ('Glass Room', true),
    ('Night Bells', false),
    ('Slow Tide', true),
    ('Warm Echo', true),
  ])
    FixturePreset(
      name,
      device: 'InstrumentGroupDevice',
      folder: 'Pads',
      rack: true,
      unreadable: !plays,
    ),
];

/// Drum racks, one of them with a device Segno lacks.
final List<FixturePreset> drumRackPresets = [
  for (final (name, plays) in [
    ('Brick Kit', true),
    ('Dust Kit', true),
    ('Paper Kit', false),
    ('Tin Kit', true),
  ])
    FixturePreset(
      name,
      device: 'DrumGroupDevice',
      folder: 'Kits',
      rack: true,
      unreadable: !plays,
    ),
];

/// A sound of [device] for its editor's screens: every switch on, every
/// slider part of the way along, every choice a different one. Operator's
/// oscillator A plays its drawn wave, and Meld's modulation has a few amounts.
AbletonSound editorSound(String device, List<AbletonParameter> parameters) {
  final layout = deviceEditorLayoutOf(device)!;
  final values = {for (final p in parameters) p.name: p.min};
  for (final (i, control) in layout.controls.values.indexed) {
    final p = parameters.firstWhere((p) => p.name == control.parameter);
    final choices = (p.max - p.min).round() + 1;
    values[p.name] = p.settle(switch (control.kind) {
      EditorControlKind.slider => editorValueAt(
        control,
        0.3 + i % 5 / 10,
        min: p.min,
        max: p.max,
      ),
      EditorControlKind.check => 1,
      EditorControlKind.stepper =>
        control.unit == EditorUnit.harmonic
            ? 1 + i % 3
            : 0.0.clamp(p.min, p.max),
      EditorControlKind.picker ||
      EditorControlKind.selector => p.min + i % choices,
    });
  }
  if (device == 'Operator') {
    values[operatorWaveForm(0)] = operatorDrawnWave * 1;
    for (var i = 0; i < 4; i++) {
      values[operatorHarmonicCount(i)] = 1;
      for (var k = 0; k < 64; k++) {
        values[operatorHarmonic(i, k)] = k.isEven ? 1 / (k / 4 + 1) : 0.2;
      }
    }
  }
  values.addAll({
    for (final name in values.keys)
      if (name.startsWith('ModulationConnections/')) name: 0,
  });
  // A stored setting the editor does not show, at the value presets keep.
  if (device == 'OriginalSimpler' || device == 'MultiSampler') {
    values['Player/LoopModulators/IsModulated'] = 0;
  }
  if (device == 'InstrumentMeld') {
    for (final (source, target, amount) in const [
      ('modEnvA', 'filterFrequency', 0.62),
      ('modEnvA', 'oscMacro1', 0.18),
      ('lfo1A', 'detune', 0.04),
      ('lfo1A', 'pan', -0.35),
      ('lfo1A', 'filterMacro1', 0.2),
      ('lfo1A', 'oscMacro2', -0.5),
      ('lfo1A', 'tone', 0.12),
      ('lfo1A', 'lfo2Rate', 0.3),
      ('velocity', 'volume', 0.5),
      ('key', 'filterFrequency', 0.33),
      ('modWheel', 'oscMacro1', 0.75),
    ]) {
      values[meldAmount(source, target)] = amount;
    }
  }
  if (device == 'InstrumentVector') {
    for (final (source, target, amount) in const [
      ('env2', 'filter1Frequency', 0.55),
      ('env2', 'osc1Position', 0.3),
      ('lfo1', 'osc1Pitch', 0.05),
      ('lfo1', 'osc1Pan', -0.4),
      ('velocity', 'volume', 0.5),
      ('modWheel', 'osc2Position', 0.7),
    ]) {
      values[wavetableAmount(source, target)] = amount;
    }
  }
  if (device == 'MultiSampler') {
    values.addAll({
      for (final name in values.keys)
        if (name.contains('/ModConnections.')) name: 0,
    });
    // source, connection, target (its stored index), amount
    for (final (source, i, target, amount) in const [
      ('AuxLfos.0/Slot/Value/SimplerAuxLfo/ModDst', 0, 12, 40.0),
      ('AuxLfos.0/Slot/Value/SimplerAuxLfo/ModDst', 1, 19, -25.0),
      ('AuxEnv/Slot/Value/SimplerAuxEnvelope/ModDst', 0, 10, 65.0),
      ('VelDst', 0, 18, 50.0),
      ('KeyDst', 1, 19, -30.0),
      ('MidiCtrl.2', 0, 27, 80.0),
    ]) {
      values['$source/ModConnections.$i/Connection'] = target.toDouble();
      values['$source/ModConnections.$i/Amount'] = amount;
    }
  }
  return AbletonSound(
    device: device,
    presetName: 'Night Garden',
    values: values,
  );
}

/// The setting of how much [source] changes [target] in Wavetable's
/// matrix, by the names its editor gives them.
String wavetableAmount(String source, String target) => [
  for (final row in wavetableModulationRows(source))
    for (final control in row.controls)
      if (control.label == target) control.parameter,
].single;

/// The setting of how much [source] changes [target] in Meld's engine
/// [engine], by the names its editor gives them.
String meldAmount(String source, String target, {String engine = 'A'}) => [
  for (final row in meldModulationRows(engine, source))
    for (final control in row.controls)
      if (control.label == target) control.parameter,
].single;
