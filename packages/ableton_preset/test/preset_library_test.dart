import 'dart:async';
import 'dart:io';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'helpers/fixtures.dart';

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('preset_library_'));

  tearDown(() {
    // Restore permissions a test took away, so the folder can be removed.
    Process.runSync('chmod', ['-R', 'u+rwx', root.path]);
    root.deleteSync(recursive: true);
  });

  File write(String relative, List<int> bytes) =>
      File(p.joinAll([root.path, ...p.posix.split(relative)]))
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);

  List<int> drift() => gzipped(devicePreset('Drift', driftParameters()));

  test('lists presets with their device, name and Live folder names', () async {
    write('Instruments/Drift/Bass/Deep.adv', drift());
    write('Instruments/Drift/Pad/Wide.adv', drift());
    write(
      'Instruments/Operator/Keys/Bell.adv',
      gzipped(devicePreset('Operator', [leaf('Volume', 1)])),
    );
    final library = await PresetLibrary.scan(root);
    expect(
      [
        for (final entry in library.entries)
          (entry.device, entry.folderPath.join('/'), entry.name, entry.kind),
      ],
      [
        ('Drift', 'Instruments/Drift/Bass', 'Deep', PresetKind.device),
        ('Drift', 'Instruments/Drift/Pad', 'Wide', PresetKind.device),
        ('Operator', 'Instruments/Operator/Keys', 'Bell', PresetKind.device),
      ],
    );
    final first = library.entries.first;
    expect(first.path, p.join(root.path, 'Instruments/Drift/Bass/Deep.adv'));
    expect(first.preset!.folderPath, ['Instruments', 'Drift', 'Bass']);
    expect(identical(first.folderPath, first.preset!.folderPath), isTrue);
    expect(() => first.folderPath.add('Other'), throwsUnsupportedError);
    expect(DriftSchema().read(first.preset!).missing, isEmpty);
    expect(first.error, isNull);
  });

  test('groups the readable presets by device in path order', () async {
    write('b/Two.adv', drift());
    write('a/One.adv', drift());
    write('Bell.adv', gzipped(devicePreset('Operator', const [])));
    write('Broken.adv', const [1, 2, 3]);
    final groups = (await PresetLibrary.scan(root)).byDevice;
    expect(groups.keys, ['Operator', 'Drift']);
    expect([for (final entry in groups['Drift']!) entry.name], ['One', 'Two']);
  });

  test('lists a rack as a rack', () async {
    write(
      'Instruments/Drum Rack/Kit.adg',
      gzipped(rackPreset('DrumGroupDevice')),
    );
    final entry = (await PresetLibrary.scan(root)).entries.single;
    expect(entry.kind, PresetKind.rack);
    // Only named: a library's racks hold over a million values.
    expect(entry.preset!.rack, isNull);
    expect(entry.device, 'DrumGroupDevice');
    expect(entry.name, 'Kit');
  });

  test('keeps what a rack holds when keepsRack says so', () async {
    String rack(String device) => rackElement(
      device,
      chains: [
        rackChain([chainDevice('Drift', driftParameters())]),
      ],
    );
    write('A.adg', gzipped(document(rack('InstrumentGroupDevice'))));
    write('B.adg', gzipped(document(rack('DrumGroupDevice'))));
    final [kept, named] = (await PresetLibrary.scan(
      root,
      keepsRack: (rack) => rack.device == 'InstrumentGroupDevice',
    )).entries;
    expect(kept.preset!.rack!.chains.single.devices.single.device, 'Drift');
    expect(named.preset!.rack, isNull);
    expect(named.device, 'DrumGroupDevice');
    expect(named.name, 'B');
  });

  test('lists a file it cannot read as unreadable, with the reason', () async {
    final bytes = drift();
    write('Cut.adv', bytes.sublist(0, bytes.length ~/ 2));
    write('Old.adv', gzipped(devicePreset('Drift', const [], major: '4')));
    final entries = (await PresetLibrary.scan(root)).entries;
    expect(
      [
        for (final entry in entries)
          (entry.name, entry.preset, entry.device, entry.kind),
      ],
      [('Cut', null, null, null), ('Old', null, null, null)],
    );
    expect(entries.first.error!.failure, PresetFailure.compression);
    expect(entries.last.error!.failure, PresetFailure.schema);
    expect(entries.first.folderPath, isEmpty);
  });

  test('reads only presets, and skips hidden files and folders', () async {
    write('Drift/Keep.ADV', drift());
    write('Drift/._Keep.adv', const [0, 5, 22, 7]);
    write('.Trash/Gone.adv', drift());
    write('Drift/notes.txt', const [65]);
    write('Drift/Ableton Folder Info/folder.cfg', const [65]);
    final entries = (await PresetLibrary.scan(root)).entries;
    expect([for (final entry in entries) entry.name], ['Keep']);
  });

  test("skips a drive's and a system's housekeeping folders", () async {
    write('Drift/Keep.adv', drift());
    for (final folder in [
      r'$RECYCLE.BIN/S-1-5-21',
      'RECYCLER',
      'System Volume Information',
      'lost+found',
      'FOUND.000',
    ]) {
      write('$folder/Gone.adv', drift());
    }
    final entries = (await PresetLibrary.scan(root)).entries;
    expect(
      [for (final entry in entries) entry.path],
      [p.join(root.path, 'Drift/Keep.adv')],
    );
  });

  test('reads a library larger than one batch, in path order', () async {
    for (var i = 0; i < 70; i++) {
      write('Drift/${i.toString().padLeft(2, '0')}.adv', drift());
    }
    final entries = (await PresetLibrary.scan(root)).entries;
    expect(entries, hasLength(70));
    expect(entries.every((entry) => entry.device == 'Drift'), isTrue);
    expect(entries.first.name, '00');
    expect(entries.last.name, '69');
  });

  test('stops when asked, between files, and returns nothing', () async {
    for (var i = 0; i < 10; i++) {
      write('Drift/$i.adv', drift());
    }
    var asked = 0;
    await expectLater(
      PresetLibrary.scan(root, stopped: () => ++asked > 6),
      throwsA(isA<PresetScanStopped>()),
    );
    // Asked again before every file, so it stopped well before the end.
    expect(asked, lessThan(12));
    await expectLater(
      PresetLibrary.scan(root, stopped: () => true),
      throwsA(isA<PresetScanStopped>()),
    );
  });

  test(
    'a stop during a decode does not wait for it: the batch is dropped',
    () async {
      for (var i = 0; i < 70; i++) {
        write('Drift/${i.toString().padLeft(2, '0')}.adv', drift());
      }
      final decoding = Completer<void>();
      final gate = Completer<void>();
      final stop = Completer<void>();
      final scan = PresetLibrary.scan(
        root,
        stopRequested: stop.future,
        runElsewhere: (decode) async {
          if (!decoding.isCompleted) decoding.complete();
          await gate.future;
          return decode();
        },
      );
      await decoding.future;
      stop.complete();
      await expectLater(scan, throwsA(isA<PresetScanStopped>()));
      expect(gate.isCompleted, isFalse, reason: 'the decode is still running');
      gate.complete();
    },
  );

  test(
    'says when the last file is read, before the last batch is decoded',
    () async {
      write('Drift/One.adv', drift());
      write('Drift/Two.adv', drift());
      final gate = Completer<void>();
      var read = false;
      var readBeforeDecoded = false;
      final scan = PresetLibrary.scan(
        root,
        filesRead: () => read = true,
        runElsewhere: (decode) async {
          await gate.future;
          return decode();
        },
      );
      for (var i = 0; i < 500 && !read; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      readBeforeDecoded = read;
      gate.complete();
      final entries = (await scan).entries;
      expect(readBeforeDecoded, isTrue);
      expect([for (final entry in entries) entry.name], ['One', 'Two']);
    },
  );

  test('does not follow links', () async {
    write('Real/Keep.adv', drift());
    Link(p.join(root.path, 'Loop')).createSync(root.path);
    Link(p.join(root.path, 'Copy.adv'))
        .createSync(p.join(root.path, 'Real/Keep.adv'));
    final entries = (await PresetLibrary.scan(root)).entries;
    expect(
      [for (final entry in entries) entry.path],
      [p.join(root.path, 'Real/Keep.adv')],
    );
  });

  test(
    'skips a folder it cannot list and lists a file it cannot open',
    () async {
      write('Locked/Hidden.adv', drift());
      final closed = write('Closed.adv', drift());
      Process.runSync('chmod', ['000', p.join(root.path, 'Locked')]);
      Process.runSync('chmod', ['000', closed.path]);
      final entries = (await PresetLibrary.scan(root)).entries;
      expect(
        [for (final entry in entries) (entry.name, entry.preset)],
        [('Closed', null)],
      );
      expect(entries.single.error!.failure, PresetFailure.file);
    },
    // Permissions do not hold back root (some CI containers), nor Windows.
    skip: Platform.isWindows || _isRoot()
        ? 'permissions are not enforced here'
        : false,
  );

  test('skips an entry the listing fails on and walks the rest', () async {
    write('A.adv', drift());
    write('Sub/B.adv', drift());
    final failing = _FailingListing(root, [
      File(p.join(root.path, 'A.adv')),
      FileSystemException('cannot stat', p.join(root.path, 'Bad.adv')),
      Directory(p.join(root.path, 'Sub')),
    ]);
    final entries = (await PresetLibrary.scan(failing)).entries;
    expect([for (final entry in entries) entry.name], ['A', 'B']);
  });

  test('keeps the wavetables it finds, and lists only the presets', () async {
    write('Instruments/Drift/Bass/Deep.adv', drift());
    write('Wavetables/Vector_Sprite_Retro Chip.wav', const [1, 2, 3]);
    write('Samples/Kick.wav', const [1, 2, 3]);
    final kept = Directory.systemTemp.createTempSync('preset_library_kept_');
    addTearDown(() => kept.deleteSync(recursive: true));
    final library = await PresetLibrary.scan(
      root,
      wavetablesInto: LiveWavetables(kept),
    );
    expect([for (final entry in library.entries) entry.name], ['Deep']);
    expect(
      [for (final file in kept.listSync()) p.basename(file.path)],
      ['Vector_Sprite_Retro Chip.wav'],
    );
  });

  group('with samplesInto', () {
    late Directory kept;

    setUp(() {
      kept = Directory.systemTemp.createTempSync('preset_library_samples_');
    });

    tearDown(() => kept.deleteSync(recursive: true));

    List<int> sampler(List<String> places) => gzipped(
      samplerPreset('OriginalSimpler', [
        for (final at in places) samplePart(at),
      ]),
    );

    File keptAt(String place) =>
        File(p.joinAll([kept.path, ...p.posix.split(place)]));

    test('copies each sample a preset names from the drive', () async {
      write('Presets/Keys.adv', sampler(['Samples/Keys/A.wav', '../x.wav']));
      write(
        'Presets/More.adv',
        sampler(['Samples/Keys/A.wav', 'Samples/B.aif']),
      );
      write('Library/Samples/Keys/A.wav', const [1, 2]);
      // Found at the drive's top when no library folder holds it.
      write('Samples/B.aif', const [3]);
      write('Samples/Unnamed.wav', const [4]);
      var released = false;
      final library = await PresetLibrary.scan(
        root,
        samplesInto: LiveSamples(kept),
        filesRead: () => released = true,
      );
      expect(released, isTrue);
      expect(library.entries, hasLength(2));
      expect(keptAt('Samples/Keys/A.wav').readAsBytesSync(), [1, 2]);
      expect(keptAt('Samples/B.aif').readAsBytesSync(), [3]);
      expect(keptAt('Samples/Unnamed.wav').existsSync(), isFalse);
    });

    test("copies the samples an Impulse preset's slots hold, with their "
        'analysis files', () async {
      write(
        'Presets/Kit.adv',
        gzipped(impulsePreset(['Samples/Kit/Kick.wav', null, 'Samples/S.aif'])),
      );
      write('Library/Samples/Kit/Kick.wav', const [1]);
      write('Library/Samples/Kit/Kick.wav.asd', const [6, 73]);
      write('Samples/S.aif', const [2]);
      await PresetLibrary.scan(root, samplesInto: LiveSamples(kept));
      expect(keptAt('Samples/Kit/Kick.wav').readAsBytesSync(), [1]);
      expect(keptAt('Samples/Kit/Kick.wav.asd').readAsBytesSync(), [6, 73]);
      expect(keptAt('Samples/S.aif').readAsBytesSync(), [2]);
      expect(keptAt('Samples/S.aif.asd').existsSync(), isFalse);
    });

    test("copies a Drum Sampler preset's sample", () async {
      write(
        'Presets/Kick.adv',
        gzipped(
          devicePreset('DrumCell', [drumSamplerSample('Samples/Kick.wav')]),
        ),
      );
      write('Library/Samples/Kick.wav', const [1]);
      await PresetLibrary.scan(root, samplesInto: LiveSamples(kept));
      expect(keptAt('Samples/Kick.wav').readAsBytesSync(), [1]);
    });

    test("copies the files of a Hybrid Reverb's response", () async {
      String slot(String name, String place) =>
          '''
<$name><Value><SampleRef><FileRef><RelativePath Value="$place" />
</FileRef></SampleRef></Value></$name>''';
      write(
        'Presets/Rack.adg',
        gzipped(
          document(
            rackElement(
              'InstrumentGroupDevice',
              chains: [
                rackChain([
                  chainDevice('Hybrid', [
                    '<ImpulseResponseHandler>',
                    slot('SampleSlot', 'Samples/Hall L.wav'),
                    slot('SampleSlotTrueStereo', 'Samples/Hall R.wav'),
                    '</ImpulseResponseHandler>',
                  ]),
                ]),
              ],
            ),
          ),
        ),
      );
      write('Builtin/Samples/Hall L.wav', const [1]);
      write('Builtin/Samples/Hall R.wav', const [2]);
      await PresetLibrary.scan(
        root,
        samplesInto: LiveSamples(kept),
        keepsRack: (_) => true,
      );
      expect(keptAt('Samples/Hall L.wav').readAsBytesSync(), [1]);
      expect(keptAt('Samples/Hall R.wav').readAsBytesSync(), [2]);
    });

    test('copies the samples the devices of a kept rack name', () async {
      String simpler(String place) => chainDevice('OriginalSimpler', [
        samplerPlayer([samplePart(place)]),
      ]);
      write(
        'Presets/Rack.adg',
        gzipped(
          document(
            rackElement(
              'InstrumentGroupDevice',
              chains: [
                rackChain([
                  rackElement(
                    'InstrumentGroupDevice',
                    chains: [
                      rackChain([simpler('Samples/A.wav')]),
                    ],
                  ),
                ]),
              ],
              returns: [
                rackChain([simpler('Samples/B.wav')]),
              ],
            ),
          ),
        ),
      );
      write('Samples/A.wav', const [1]);
      write('Samples/B.wav', const [2]);
      await PresetLibrary.scan(root, samplesInto: LiveSamples(kept));
      expect(kept.listSync(), isEmpty);
      await PresetLibrary.scan(
        root,
        samplesInto: LiveSamples(kept),
        keepsRack: (_) => true,
      );
      expect(keptAt('Samples/A.wav').readAsBytesSync(), [1]);
      expect(keptAt('Samples/B.wav').readAsBytesSync(), [2]);
    });

    test('skips a sample no folder holds', () async {
      write('Keys.adv', sampler(['Samples/Gone.wav']));
      await PresetLibrary.scan(root, samplesInto: LiveSamples(kept));
      expect(kept.listSync(), isEmpty);
    });

    test('stops when asked while copying', () async {
      write('Keys.adv', sampler(['Samples/A.wav']));
      write('Samples/A.wav', const [1]);
      // The last time a whole scan asks is before the copy.
      var asks = 0;
      final probe = Directory.systemTemp.createTempSync('preset_probe_');
      addTearDown(() => probe.deleteSync(recursive: true));
      await PresetLibrary.scan(
        root,
        samplesInto: LiveSamples(probe),
        stopped: () {
          asks++;
          return false;
        },
      );
      var asked = 0;
      await expectLater(
        PresetLibrary.scan(
          root,
          samplesInto: LiveSamples(kept),
          stopped: () => ++asked >= asks,
        ),
        throwsA(isA<PresetScanStopped>()),
      );
      expect(keptAt('Samples/A.wav').existsSync(), isFalse);
    });
  });

  test('lists nothing for a folder that does not exist', () async {
    final library = await PresetLibrary.scan(
      Directory(p.join(root.path, 'none')),
    );
    expect(library.entries, isEmpty);
    expect(library.byDevice, isEmpty);
  });
}

bool _isRoot() =>
    (Process.runSync('id', ['-u']).stdout as String).trim() == '0';

/// A folder whose listing yields [events] in order: each entity as an
/// entry, each exception as an error event, as `Directory.list` reports an
/// entry it cannot read.
final class _FailingListing implements Directory {
  new(this._real, this.events);

  final Directory _real;
  final List<Object> events;

  @override
  String get path => _real.path;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    for (final event in events) {
      if (event is FileSystemEntity) {
        yield event;
      } else {
        yield* Stream.error(event);
      }
    }
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
