// Markup is split across adjacent strings where no comma belongs.
// ignore_for_file: no_adjacent_strings_in_list

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:test/test.dart';

import 'helpers/fixtures.dart';

Matcher _fails(PresetFailure failure) => throwsA(
  isA<AbletonPresetException>().having((e) => e.failure, 'failure', failure),
);

final Matcher _size = isA<AbletonPresetException>().having(
  (e) => e.failure,
  'failure',
  PresetFailure.size,
);

/// A gzip file of [length] zero bytes, compressed a chunk at a time so the
/// test never holds the inflated document.
List<int> _bomb(int length) {
  final out = BytesBuilder(copy: false);
  final sink = gzip.encoder.startChunkedConversion(
    ByteConversionSink.withCallback(out.add),
  );
  final chunk = List.filled(1024 * 1024, 0);
  for (var written = 0; written < length; written += chunk.length) {
    sink.add(chunk);
  }
  sink.close();
  return out.takeBytes();
}

AbletonPreset _decode(String xml) =>
    AbletonPresetReader.decode(gzipped(xml), name: 'Test');

void main() {
  group('AbletonPresetReader.decode', () {
    test('reads the device, its name and folder path', () {
      final preset = AbletonPresetReader.decode(
        gzipped(devicePreset('Drift', [manual('On', true)])),
        name: 'Deep Thing',
        folderPath: ['Instruments', 'Drift', 'Bass'],
      );
      expect(preset.device, 'Drift');
      expect(preset.kind, PresetKind.device);
      expect(preset.name, 'Deep Thing');
      expect(preset.folderPath, ['Instruments', 'Drift', 'Bass']);
    });

    test("reads a sample player's zones apart, each in its own map", () {
      final preset = _decode(
        samplerPreset('MultiSampler', [
          samplePart('Samples/A.wav'),
          samplePart('Samples/B.aif', root: 48),
        ]),
      );
      expect(preset.sampleParts, hasLength(2));
      expect(preset.sampleParts.first, {
        'Name': const StoredValue('Zone'),
        'KeyRange/Min': const StoredValue('0'),
        'KeyRange/Max': const StoredValue('127'),
        'RootKey': const StoredValue('60'),
        'SampleRef/FileRef/RelativePathType': const StoredValue('5'),
        'SampleRef/FileRef/RelativePath': const StoredValue('Samples/A.wav'),
      });
      expect(preset.sampleParts.last['RootKey'], const StoredValue('48'));
      expect(preset.values, {
        'On': const StoredValue('true'),
        'Player/MultiSampleMap/LayerCrossfade': const StoredValue('0'),
        'Player/Reverse': const StoredValue('false'),
      });
      expect(preset.unread, isEmpty);
      expect(
        _decode(devicePreset('Drift', [manual('On', true)])).sampleParts,
        isEmpty,
      );
    });

    test("reads a zone's warp markers and onsets, each by its place", () {
      final part = samplePart('Samples/A.wav').replaceFirst(
        '</MultiSamplePart>',
        [
          '<SampleWarpProperties><WarpMarkers>',
          '<WarpMarker Id="4" SecTime="0" BeatTime="-1" />',
          '<WarpMarker Id="9" SecTime="0.5" />',
          '</WarpMarkers><Onsets><UserOnsets>',
          '<OnsetEvent Time="0.25" Energy="Invalid" IsVolatile="false" />',
          '</UserOnsets>${leaf('HasUserOnsets', true)}</Onsets>',
          '<TimeSignature><TimeSignatures><RemoteableTimeSignature Id="0">',
          leaf('Numerator', 7),
          '</RemoteableTimeSignature></TimeSignatures></TimeSignature>',
          '</SampleWarpProperties></MultiSamplePart>',
        ].join(),
      );
      final preset = _decode(samplerPreset('OriginalSimpler', [part]));
      expect(
        {
          for (final MapEntry(:key, :value)
              in preset.sampleParts.single.entries)
            if (key.startsWith('SampleWarpProperties/'))
              key.substring('SampleWarpProperties/'.length): value.raw,
        },
        {
          'WarpMarkers/WarpMarker.0/SecTime': '0',
          'WarpMarkers/WarpMarker.0/BeatTime': '-1',
          'WarpMarkers/WarpMarker.1/SecTime': '0.5',
          'Onsets/UserOnsets/OnsetEvent.0/Time': '0.25',
          'Onsets/HasUserOnsets': 'true',
          'TimeSignature/TimeSignatures/RemoteableTimeSignature/Numerator': '7',
        },
      );
      expect(preset.unread, isEmpty);
    });

    test('reads a Manual value and not its MIDI mapping range', () {
      final preset = _decode(
        devicePreset('Drift', [
          manual('Filter_Frequency', 440, min: 20, max: 20000),
        ]),
      );
      expect(preset.values, {'Filter_Frequency': const StoredValue('440')});
    });

    test('reads a Manual value without a range', () {
      final preset = _decode(devicePreset('Drift', [manual('On', false)]));
      expect(preset.values, {'On': const StoredValue('false')});
    });

    test('reads a childless element with a Value as a parameter', () {
      final preset = _decode(
        devicePreset('Drift', [leaf('Filter_ModSource1', 3)]),
      );
      expect(preset.values, {'Filter_ModSource1': const StoredValue('3')});
    });

    test('keeps the parameters in file order', () {
      final preset = _decode(
        devicePreset('Drift', [leaf('B', 1), leaf('A', 2), leaf('C', 3)]),
      );
      expect(preset.values.keys, ['B', 'A', 'C']);
    });

    test("skips Live's bookkeeping and lists nothing unread", () {
      final preset = _decode(devicePreset('Drift', const []));
      expect(preset.values, isEmpty);
      expect(preset.unread, isEmpty);
    });

    test('lists elements it cannot read as a parameter as unread', () {
      final preset = _decode(
        devicePreset('Operator', [
          '<Odd><Manual /></Odd>',
          '<Empty />',
          '<WithChildren Value="1"><Child /></WithChildren>',
          leaf('Kept', 1),
        ]),
      );
      expect(preset.values.keys, ['Kept']);
      expect(preset.unread, ['Odd', 'Empty', 'WithChildren']);
    });

    test('names a nested parameter after the elements it sits in', () {
      final preset = _decode(
        devicePreset('Operator', [
          '<Operator.0><Tune>${manual('Coarse', 3)}</Tune>'
              '${leaf('Harmonics.0', 1)}<Odd /></Operator.0>',
          '<Operator.1><Tune>${manual('Coarse', 4)}</Tune></Operator.1>',
        ]),
      );
      expect(preset.values, {
        'Operator.0/Tune/Coarse': const StoredValue('3'),
        'Operator.0/Harmonics.0': const StoredValue('1'),
        'Operator.1/Tune/Coarse': const StoredValue('4'),
      });
      expect(preset.unread, ['Operator.0/Odd']);
    });

    test('names a connection after its target', () {
      String connection(String target, double amount) =>
          '<Connection Id="1" TargetId="$target">'
          '${leaf('ModulationAmounts.0', amount)}</Connection>';
      final preset = _decode(
        devicePreset('InstrumentMeld', [
          '<ModulationConnections>${connection('A_Pan', 0.25)}'
              '${connection('B_Pan', -0.5)}</ModulationConnections>',
        ]),
      );
      expect(preset.values, {
        'ModulationConnections/A_Pan/ModulationAmounts.0': const StoredValue(
          '0.25',
        ),
        'ModulationConnections/B_Pan/ModulationAmounts.0': const StoredValue(
          '-0.5',
        ),
      });
    });

    test('reads no deeper than a device nests, however deep the file', () {
      const depth = 2000;
      final preset = _decode(
        devicePreset('Operator', [
          '${'<In>' * depth}${leaf('Lost', 1)}${'</In>' * depth}',
          leaf('Kept', 1),
        ]),
      );
      expect(preset.values.keys, ['Kept']);
      expect(preset.unread, [List.filled(8, 'In').join('/')]);
    });

    test('lists a repeated parameter as unread and keeps the first', () {
      final preset = _decode(
        devicePreset('Drift', [leaf('Twice', 1), leaf('Twice', 2)]),
      );
      expect(preset.values, {'Twice': const StoredValue('1')});
      expect(preset.unread, ['Twice']);
    });

    test('reads any device, known to Segno or not', () {
      final preset = _decode(
        devicePreset('Operator', [manual('Volume', 0.5, min: 0, max: 1)]),
      );
      expect(preset.device, 'Operator');
      expect(preset.kind, PresetKind.device);
      expect(preset.values.keys, ['Volume']);
    });

    test('reads a Max for Live device: its patch, its parameters by their '
        'names, and the numbers it keeps beside them', () {
      String parameter(String body) =>
          '<MxDFloatParameter Id="0">$body</MxDFloatParameter>';
      AbletonPreset read(String settings) => AbletonPresetReader.decode(
        gzipped(
          devicePreset('MxDeviceMidiEffect', [
            manual('On', true),
            '<PatchSlot><Value><FileRef>'
                '${leaf('RelativePath', 'Max Devices/Slow Notes.amxd')}'
                '</FileRef></Value></PatchSlot>',
            '<ParameterList><ParameterList>',
            parameter('${leaf('Name', 'Wait')}${manual('Timeable', 0.5)}'),
            parameter(manual('Timeable', 1)),
            parameter('${leaf('Name', 'Mode')}<Timeable />'),
            '</ParameterList></ParameterList>',
            '<BlobSlot><Value><MxDBlob><Blob>$settings</Blob></MxDBlob>'
                '</Value></BlobSlot>',
          ]),
        ),
        name: 'Slow',
      );
      String hex(String text) => [
        for (final unit in text.codeUnits)
          unit.toRadixString(16).padLeft(2, '0'),
      ].join();
      const own = {
        'On': StoredValue('true'),
        'Patch': StoredValue('Slow Notes.amxd'),
        'Wait': StoredValue('0.5'),
      };
      final preset = read(
        '\n${hex('{"Turns": [3], "Name": ["a"], ')}'
        '${hex('"None": [], "Flat": 2}\x00')}\n',
      );
      expect(preset.device, 'MxDeviceMidiEffect');
      expect(preset.values, {...own, 'Settings/Turns': const StoredValue('3')});
      expect(preset.unread, isEmpty);
      for (final damaged in ['', '7', 'xy', 'ff', hex('[1]'), hex('{')]) {
        expect(read(damaged).values, own, reason: damaged);
      }
      final bare = AbletonPresetReader.decode(
        gzipped(devicePreset('MxDeviceMidiEffect', const [])),
        name: 'Bare',
      );
      expect(bare.values, isEmpty);
    });

    test('reads a rack as its rack device, without parameters', () {
      final preset = _decode(rackPreset('InstrumentGroupDevice'));
      expect(preset.device, 'InstrumentGroupDevice');
      expect(preset.kind, PresetKind.rack);
      expect(preset.values, isEmpty);
      expect(preset.unread, isEmpty);
      expect(preset.rack!.chains, isEmpty);
      expect(preset.rack!.returns, isEmpty);
    });

    test("reads a rack's chains, the racks inside them included", () {
      final preset = _decode(
        document(
          rackElement(
            'InstrumentGroupDevice',
            parameters: [
              manual('On', true),
              manual('MacroControls.0', 64, min: 0, max: 127),
              leaf('MacroDisplayNames.0', 'Tone'),
            ],
            chains: [
              rackChain(
                [
                  rackElement(
                    'InstrumentGroupDevice',
                    chains: [
                      rackChain([
                        chainDevice('Drift', [manual('Volume', 0.5)]),
                      ]),
                    ],
                  ),
                  chainDevice('Reverb', [manual('On', false)]),
                ],
                name: 'Low',
                soloed: true,
                zone: [
                  '<KeyRange><Min Value="0" /><Max Value="59" /></KeyRange>',
                ],
                mixer: [manual('Volume', 0.25, min: 0, max: 2)],
              ),
              rackChain(const []),
            ],
          ),
        ),
      );
      final rack = preset.rack!;
      expect(rack.values, {
        'On': const StoredValue('true'),
        'MacroControls.0': const StoredValue('64'),
        'MacroDisplayNames.0': const StoredValue('Tone'),
      });
      final chain = rack.chains.first;
      expect(chain.name, 'Low');
      expect(chain.soloed, isTrue);
      expect(chain.padNote, isNull);
      expect(chain.zone, {
        'KeyRange/Min': const StoredValue('0'),
        'KeyRange/Max': const StoredValue('59'),
        'BranchSelectorRange/Min': const StoredValue('0'),
        'BranchSelectorRange/Max': const StoredValue('5'),
      });
      expect(chain.mixer, {'Volume': const StoredValue('0.25')});
      expect(chain.devices.map((d) => d.device), [
        'InstrumentGroupDevice',
        'Reverb',
      ]);
      expect(chain.devices.last.values['On'], const StoredValue('false'));
      final drift = chain.devices.first.rack!.chains.single.devices.single;
      expect(drift.device, 'Drift');
      expect(drift.kind, PresetKind.device);
      expect(drift.values, {'Volume': const StoredValue('0.5')});
      expect(rack.chains.last.devices, isEmpty);
      expect(rack.chains.last.soloed, isFalse);
    });

    test("reads a drum rack's pads by the note they answer, and its "
        'returns', () {
      final rack = _decode(
        document(
          rackElement(
            'DrumGroupDevice',
            chains: [
              rackChain(
                const [],
                zone: [leaf('ReceivingNote', 92), leaf('ChokeGroup', 1)],
              ),
            ],
            returns: [
              rackChain([chainDevice('Reverb', const [])]),
            ],
          ),
        ),
      ).rack!;
      expect(rack.chains.single.padNote, 36);
      expect(rack.chains.single.zone['ChokeGroup'], const StoredValue('1'));
      expect(rack.returns.single.devices.single.device, 'Reverb');
      expect(rack.chains.single.output, isNull);
      expect(rack.chains.single.returnOutput, isNull);
      expect(rack.chains.single.sends, isEmpty);
    });

    test('reads where a chain plays, and what it sends the returns it is '
        'connected to', () {
      String send(Object gain, {required bool on}) =>
          '<AudioBranchSendInfo Id="0">${manual('Send', gain)}'
          '${leaf('EnabledByUser', on)}</AudioBranchSendInfo>';
      RackChain chain(String target) => _decode(
        document(
          rackElement(
            'DrumGroupDevice',
            chains: [
              rackChain(
                const [],
                mixer: [
                  '<SendInfos>${send(0.5, on: true)}${send(1, on: false)}'
                      '</SendInfos>',
                  '<RoutingHelper><Routable>${leaf('Target', target)}'
                      '</Routable></RoutingHelper>',
                ],
              ),
            ],
          ),
        ),
      ).rack!.chains.single;
      const second = 'AudioOut/RELATIVE/DeviceIn.PARENT.R1,ChainIn';
      expect(chain(second).sends, [0.5, null]);
      expect(chain(second).output, second);
      expect(chain(second).returnOutput, 1);
      expect(chain('AudioOut/None').output, 'AudioOut/None');
      expect(chain('AudioOut/None').returnOutput, isNull);
    });

    test('names a chain device it cannot read by its preset, and takes a '
        'chain without its parts as empty', () {
      final rack = _decode(
        document('''
<GroupDevicePreset><Device><Rack /></Device><BranchPresets>
<Chain><DevicePresets><Plugin /><GroupDevicePreset /></DevicePresets>
<ZoneSettings><KeyRange /><ReceivingNote Value="0" /></ZoneSettings></Chain>
<Chain /></BranchPresets></GroupDevicePreset>'''),
      ).rack!;
      expect(rack.chains.first.devices.map((d) => d.device), [
        'Plugin',
        'GroupDevicePreset',
      ]);
      expect(rack.chains.first.padNote, isNull);
      expect(rack.chains.last.devices, isEmpty);
      expect(rack.chains.last.name, isEmpty);
      expect(rack.chains.last.zone, isEmpty);
      expect(rack.chains.last.mixer, isEmpty);
    });

    test('refuses racks nested without end', () {
      var rack = rackElement('InstrumentGroupDevice');
      for (var i = 0; i <= maxRackDepth; i++) {
        rack = rackElement(
          'InstrumentGroupDevice',
          chains: [
            rackChain([rack]),
          ],
        );
      }
      expect(() => _decode(document(rack)), _fails(PresetFailure.device));
    });

    test('refuses a rack that holds no device', () {
      expect(
        () => _decode(
          document('<GroupDevicePreset><Device /></GroupDevicePreset>'),
        ),
        _fails(PresetFailure.device),
      );
    });

    test('refuses a document that holds no device', () {
      expect(() => _decode(document('')), _fails(PresetFailure.device));
    });

    test('refuses another schema version', () {
      expect(
        () => _decode(devicePreset('Drift', const [], major: '4')),
        _fails(PresetFailure.schema),
      );
    });

    test('refuses a document that is not an Ableton document', () {
      expect(
        () => _decode('<Other MajorVersion="5"><Drift /></Other>'),
        _fails(PresetFailure.schema),
      );
    });

    test('refuses bytes that are not gzip', () {
      expect(
        () => AbletonPresetReader.decode(
          utf8.encode(devicePreset('Drift', const [])),
          name: 'Plain',
        ),
        _fails(PresetFailure.compression),
      );
      expect(
        () => AbletonPresetReader.decode(const [0x1f, 0x8b], name: 'Short'),
        _fails(PresetFailure.compression),
      );
    });

    test('refuses a damaged gzip stream', () {
      final bytes = gzipped(devicePreset('Drift', driftParameters()));
      final damaged = [...bytes.take(10), ...List.filled(bytes.length, 0xff)];
      expect(
        () => AbletonPresetReader.decode(damaged, name: 'Damaged'),
        _fails(PresetFailure.compression),
      );
    });

    test('refuses a gzip stream cut short anywhere', () {
      final bytes = gzipped(devicePreset('Drift', driftParameters()));
      for (final length in [
        bytes.length - 1,
        bytes.length - 4,
        bytes.length - 8,
        bytes.length - 9,
        bytes.length ~/ 2,
        20,
      ]) {
        expect(
          () =>
              AbletonPresetReader.decode(bytes.sublist(0, length), name: 'Cut'),
          _fails(PresetFailure.compression),
          reason: 'cut at $length of ${bytes.length} bytes',
        );
      }
    });

    test('refuses a document that is not XML', () {
      expect(
        () => _decode('<Ableton MajorVersion="5"><Drift>'),
        _fails(PresetFailure.xml),
      );
    });

    test('refuses a document without a root element', () {
      expect(
        () => _decode('<?xml version="1.0" encoding="UTF-8"?>\n'),
        _fails(PresetFailure.xml),
      );
      expect(() => _decode(''), _fails(PresetFailure.xml));
    });

    test('refuses bytes larger than any preset file', () {
      expect(
        () => AbletonPresetReader.decode(
          List.filled(maxPresetFileBytes + 1, 0),
          name: 'Huge',
        ),
        _fails(PresetFailure.size),
      );
    });

    test('stops inflating a document larger than any preset', () {
      final bomb = _bomb(maxPresetDocumentBytes * 4);
      expect(bomb.length, lessThan(maxPresetFileBytes));
      expect(
        () => AbletonPresetReader.decode(bomb, name: 'Bomb'),
        throwsA(
          isA<AbletonPresetException>()
              .having((e) => e.failure, 'failure', PresetFailure.size)
              .having((e) => e.message, 'message', contains('inflates')),
        ),
      );
    });

    test('refuses a document that is not UTF-8', () {
      expect(
        () => AbletonPresetReader.decode(
          gzip.encode([0x3c, 0xff, 0xfe, 0x3e]),
          name: 'Binary',
        ),
        _fails(PresetFailure.xml),
      );
    });
  });

  group('AbletonPresetReader.read', () {
    late Directory directory;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('ableton_preset_');
    });

    tearDown(() => directory.deleteSync(recursive: true));

    test('names the preset after its file', () async {
      final file = File('${directory.path}/Warm Keys.adv')
        ..writeAsBytesSync(gzipped(devicePreset('Drift', [leaf('A', 1)])));
      final preset = await AbletonPresetReader.read(file, folderPath: ['Keys']);
      expect(preset.name, 'Warm Keys');
      expect(preset.folderPath, ['Keys']);
      expect(preset.values.keys, ['A']);
    });

    test('refuses a file larger than any preset before reading it', () {
      final file = File('${directory.path}/Huge.adv')
        ..writeAsBytesSync(List.filled(maxPresetFileBytes + 1, 0));
      expect(
        AbletonPresetReader.read(file),
        throwsA(
          isA<AbletonPresetException>()
              .having((e) => e.failure, 'failure', PresetFailure.size)
              .having((e) => e.message, 'message', contains('file')),
        ),
      );
    });

    test('refuses a small file that inflates past any preset', () {
      final file = File('${directory.path}/Pad.adv')
        ..writeAsBytesSync(_bomb(maxPresetDocumentBytes * 4));
      expect(AbletonPresetReader.read(file), throwsA(_size));
    });

    test('refuses a file that cannot be read', () {
      expect(
        AbletonPresetReader.read(File('${directory.path}/Missing.adv')),
        throwsA(
          isA<AbletonPresetException>()
              .having((e) => e.failure, 'failure', PresetFailure.file)
              .having((e) => e.toString(), 'toString', contains('file')),
        ),
      );
    });
  });

  group('StoredValue', () {
    test('compares by value', () {
      const a = StoredValue('1');
      expect(a, const StoredValue('1'));
      expect(a.hashCode, const StoredValue('1').hashCode);
      expect(a, isNot(const StoredValue('2')));
      expect(a.toString(), 'StoredValue(1)');
    });
  });
}
