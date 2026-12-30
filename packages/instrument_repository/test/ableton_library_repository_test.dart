import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';

import 'helpers/presets.dart';

/// The Ableton section of the sound library over Internal and the mounted
/// drives, read with the real scanner from folders the tests write.
void main() {
  late Directory internal;
  late Directory usb;
  late StreamController<List<DrivePresets>> drives;
  late AbletonLibraryRepository repository;
  // Each drive read taken, by generation, and whether it was let go.
  late Map<int, List<_Hold>> holds;
  late List<String> logged;

  setUp(() {
    internal = Directory.systemTemp.createTempSync('presets-internal-');
    usb = Directory.systemTemp.createTempSync('presets-usb-');
    addTearDown(() {
      internal.deleteSync(recursive: true);
      usb.deleteSync(recursive: true);
    });
    drives = StreamController<List<DrivePresets>>();
    holds = {};
    logged = [];
    writePreset(
      internal,
      'Instruments/Drift/Bass/Bass One.adv',
      devicePreset('Drift', driftStored()),
    );
    writePreset(
      usb,
      'Ableton Live Devices/Instruments/Drift/Bass/Acid.adv',
      devicePreset('Drift', driftStored(shift: 0.25)),
    );
    writePreset(
      usb,
      'Instruments/Drift/Pad/Broken.adv',
      devicePreset('Drift', driftStored()..remove('Lfo_Rate')),
    );
    writePreset(
      usb,
      'Instruments/Operator/Keys/Tine.adv',
      devicePreset('Operator', deviceStored('Operator')),
    );
    writePreset(
      usb,
      'Instruments/Operator/Keys/Vintage.adv',
      devicePreset(
        'Operator',
        deviceStored('Operator')..['Globals/LegacyMode'] = 'true',
      ),
    );
    writePreset(
      usb,
      'Instruments/Analog/Bass/Round.adv',
      devicePreset('UltraAnalog', deviceStored('UltraAnalog')),
    );
    writePreset(
      usb,
      'Instruments/Unknown/Kit/Glide.adv',
      devicePreset('InstrumentUnknown', const {'Volume': '0.5'}),
    );
    writePreset(usb, 'Racks/Layer.adg', rackPreset());
  });

  tearDown(() async {
    await repository.dispose();
    await drives.close();
  });

  Future<AbletonLibrary> settled() async {
    while (true) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      if (!repository.library.scanning) return repository.library;
    }
  }

  /// Starts the repository and waits until it has read every place.
  Future<AbletonLibrary> start({
    PresetScan scan = PresetLibrary.scan,
    Future<String> Function()? internalRoot,
  }) async {
    repository = AbletonLibraryRepository(
      scan: scan,
      internalRoot: internalRoot ?? () async => internal.path,
      wavetables: internalWavetablesFolder(
        internalRoot ?? () async => internal.path,
      ),
      samples: internalSamplesFolder(internalRoot ?? () async => internal.path),
      drives: drives.stream,
      beginDriveRead: (generation) {
        final hold = _Hold();
        (holds[generation] ??= []).add(hold);
        return (stopRequested: hold.stop.future, release: hold.release);
      },
      log: logged.add,
    );
    return await settled();
  }

  const drive = 7;
  DrivePresets mounted() =>
      DrivePresets(generation: drive, label: 'STICK', path: usb.path);

  List<String> presetNames(AbletonLibrary library, String device) => [
    for (final folder
        in library.byDevice(device)?.folders ?? const <AbletonFolder>[])
      for (final preset in folder.presets) '${folder.name}/${preset.name}',
  ];

  test(
    'lists Internal on its own, device then Live folder then preset',
    () async {
      final library = await start();
      expect(library.devices.map((d) => d.device), ['Drift']);
      final bass = library.byDevice('Drift')!.folders.single;
      expect(bass.name, 'Bass');
      final entry = bass.presets.single;
      expect(entry.name, 'Bass One');
      expect(entry.folderPath, ['Instruments', 'Drift', 'Bass']);
      expect(entry.place, InternalPresets(internal.path));
      expect(entry.playable, isTrue);
      expect(entry.unplayable, isNull);
      expect(entry.sound, driftSound());
    },
  );

  test('Internal is read the same on another isolate', () async {
    repository = AbletonLibraryRepository(
      scan: PresetLibrary.scan,
      internalRoot: () async => internal.path,
      drives: drives.stream,
      beginDriveRead: (_) => null,
      log: logged.add,
      runElsewhere: Isolate.run,
    );
    final library = await settled();
    expect(logged, isEmpty);
    final entry = library.byDevice('Drift')!.folders.single.presets.single;
    expect(entry.place, InternalPresets(internal.path));
    expect(entry.sound, driftSound());
  });

  group('with a saved library', () {
    late LibraryIndex index;
    var scans = 0;

    Future<AbletonLibrary> open() async {
      repository = AbletonLibraryRepository(
        scan:
            (
              root, {
              required stopped,
              stopRequested,
              filesRead,
              wavetablesInto,
              samplesInto,
              keepsRack,
            }) {
              scans++;
              return PresetLibrary.scan(root, stopped: stopped);
            },
        internalRoot: () async => internal.path,
        drives: drives.stream,
        beginDriveRead: (_) => null,
        saved: () async => index,
        log: logged.add,
      );
      return await settled();
    }

    setUp(() {
      scans = 0;
      // One repository after another listens.
      drives = StreamController.broadcast();
      index = LibraryIndex(path: '${usb.path}/index.json', version: '1');
      // One that plays, a rack, and one whose values cannot be read.
      writePreset(internal, 'Racks/Layer.adg', rackPreset());
      writePreset(
        internal,
        'Instruments/Drift/Pad/Broken.adv',
        devicePreset('Drift', driftStored()..remove('Lfo_Rate')),
      );
    });

    test('a start with the same files reads none of them', () async {
      final read = await open();
      expect(scans, 1);
      await repository.dispose();
      final saved = await open();
      expect(scans, 1);
      expect(saved.devices, isNotEmpty);
      expect(saved.devices, read.devices);
      expect(logged, isEmpty);
    });

    test('a changed file, or Look again, reads them', () async {
      await open();
      writePreset(
        internal,
        'Instruments/Drift/Bass/New.adv',
        devicePreset('Drift', driftStored()),
      );
      await repository.dispose();
      expect(presetNames(await open(), 'Drift'), contains('Bass/New'));
      expect(scans, 2);
      await repository.rescan();
      expect(scans, 3);
    });

    test('a saved library of another shape is read again', () async {
      const unplayedWithNoReason = {
        'name': 'Pad',
        'device': 'Drift',
        'folders': <String>[],
        'path': 'Pad.adv',
      };
      for (final entry in <Object>[
        {'name': 'half'},
        unplayedWithNoReason,
        'text',
      ]) {
        scans = 0;
        index.write(LibraryIndex.stamp(internal)!, [entry]);
        expect(presetNames(await open(), 'Drift'), contains('Bass/Bass One'));
        expect(scans, 1);
        await repository.dispose();
      }
    });
  });

  test('a mounted drive adds its presets, merged by Live folder; playable '
      'devices come first, and what cannot play is listed as such', () async {
    await start();
    drives.add([mounted()]);
    final library = await settled();
    expect(library.devices.map((d) => d.device), [
      // By the names Live shows: Analog, Drift, Operator; then the rest.
      'UltraAnalog',
      'Drift',
      'Operator',
      'InstrumentGroupDevice',
      'InstrumentUnknown',
    ]);
    expect(library.devices.map((d) => d.playable), [
      true,
      true,
      true,
      false,
      false,
    ]);
    expect(presetNames(library, 'Drift'), [
      'Bass/Acid',
      'Bass/Bass One',
      'Pad/Broken',
    ]);
    final drift = library.byDevice('Drift')!;
    final acid = drift.folders.first.presets.first;
    expect(acid.place, mounted());
    expect(acid.sound, driftSound(preset: 'Acid', shift: 0.25));
    final broken = drift.folders.last.presets.single;
    expect(broken.playable, isFalse);
    expect(broken.unplayable, PresetUnplayable.valuesUnreadable);
    final [tine, vintage] = library
        .byDevice('Operator')!
        .folders
        .single
        .presets;
    expect(tine.sound!.device, 'Operator');
    expect(vintage.unplayable, PresetUnplayable.partNotSupported);
    // A device this build does not have, and a rack it cannot play.
    final glide = library
        .byDevice('InstrumentUnknown')!
        .folders
        .single
        .presets
        .single;
    expect(glide.playable, isFalse);
    expect(glide.unplayable, PresetUnplayable.deviceNotSupported);
    expect(presetNames(library, 'InstrumentGroupDevice'), ['Racks/Layer']);
    final rack = library.byDevice('InstrumentGroupDevice')!;
    expect(
      rack.folders.single.presets.single.unplayable,
      PresetUnplayable.rackNotSupported,
    );
    // The drive's read was let go once it was read.
    expect(holds[drive]!.single.released, isTrue);
  });

  test('a rack of one instrument and its effects plays, from a drive and '
      'from Internal', () async {
    final rack = rackPreset([
      rackChain([
        chainDevice('Drift', driftStored()),
        chainDevice('Reverb', effectStored('Reverb')),
      ]),
    ]);
    writePreset(internal, 'Racks/Bass/Deep.adg', rack);
    writePreset(usb, 'Racks/Bass/Wide.adg', rack);
    await start();
    drives.add([mounted()]);
    final library = await settled();
    final racks = library.byDevice('InstrumentGroupDevice')!;
    expect(racks.playable, isTrue);
    final wide = racks.folders
        .expand((folder) => folder.presets)
        .firstWhere((preset) => preset.name == 'Wide');
    expect(wide.sound!.device, 'Drift');
    expect(wide.sound!.effects, [effectOf('Reverb')]);
    expect(presetNames(library, 'InstrumentGroupDevice'), [
      'Bass/Deep',
      'Bass/Wide',
      'Racks/Layer',
    ]);
  });

  test("a drive's wavetables are copied to Internal, which plays them "
      'after the drive goes', () async {
    final frames = Float32List(2048)..[5] = 0.5;
    File('${usb.path}/Samples/Vector_Sprite_Basics Glass.wav')
      ..createSync(recursive: true)
      ..writeAsBytesSync(wavetableFile(frames));
    File('${usb.path}/Samples/Glass.wav').writeAsBytesSync(const [1, 2]);
    await start();
    drives.add([mounted()]);
    await settled();
    expect(
      Directory('${internal.path}/Wavetables')
          .listSync()
          .map((f) => f.uri.pathSegments.last),
      ['Vector_Sprite_Basics Glass.wav'],
    );
    usb
      ..deleteSync(recursive: true)
      ..createSync();
    final read = internalWavetables(
      internalWavetablesFolder(() async => internal.path),
    );
    expect(await read('Glass'), frames);
    expect(await read('Other'), isNull);
  });

  test("the samples a drive's presets name are copied to Internal, which "
      'reads them after the drive goes', () async {
    writePreset(usb, 'Simpler/Keys.adv', simplerPreset('Samples/Keys/A.wav'));
    File('${usb.path}/Core/Samples/Keys/A.wav')
      ..createSync(recursive: true)
      ..writeAsBytesSync(wavetableFile(Float32List(4)..[1] = 0.5));
    await start();
    drives.add([mounted()]);
    await settled();
    usb
      ..deleteSync(recursive: true)
      ..createSync();
    final read = internalSamples(
      internalSamplesFolder(() async => internal.path),
    );
    expect((await read('Samples/Keys/A.wav'))!.int16, [0, 16384, 0, 0]);
    expect(await read('Samples/Keys/B.wav'), isNull);
  });

  test('a removed drive takes its presets out at once; an instrument keeps '
      'the values it took', () async {
    await start();
    drives.add([mounted()]);
    final sound = (await settled())
        .byDevice('Drift')!
        .folders
        .first
        .presets
        .first
        .sound!;
    drives.add(const []);
    final library = await settled();
    expect(presetNames(library, 'Drift'), ['Bass/Bass One']);
    expect(library.byDevice('Operator'), isNull);
    // The sound is the values themselves, not a reference to the file.
    expect(sound.values, driftSound(shift: 0.25).values);
  });

  test('a drive removed while it is read never appears: the walk is told '
      'to stop and the drive is let go', () async {
    final reading = Completer<void>();
    final stops = <bool>[];
    await start(
      scan:
          (
            root, {
            required stopped,
            stopRequested,
            filesRead,
            wavetablesInto,
            samplesInto,
            keepsRack,
          }) async {
            if (root.path == usb.path) {
              await reading.future;
              stops.add(stopped());
            }
            return await PresetLibrary.scan(
              root,
              stopped: stopped,
              stopRequested: stopRequested,
              filesRead: filesRead,
            );
          },
    );
    drives.add([mounted()]);
    await Future<void>.delayed(Duration.zero);
    expect(repository.library.scanning, isTrue);
    drives.add(const []);
    reading.complete();
    final library = await settled();
    expect(stops, [true]);
    expect(presetNames(library, 'Drift'), ['Bass/Bass One']);
    expect(holds[drive]!.single.released, isTrue);
    expect(logged, isEmpty);
  });

  test('an eject asking the read to stop ends the walk and lets the drive '
      'go, listing nothing from it', () async {
    final reading = Completer<void>();
    await start(
      scan:
          (
            root, {
            required stopped,
            stopRequested,
            filesRead,
            wavetablesInto,
            samplesInto,
            keepsRack,
          }) async {
            if (root.path == usb.path) await reading.future;
            return await PresetLibrary.scan(
              root,
              stopped: stopped,
              stopRequested: stopRequested,
              filesRead: filesRead,
            );
          },
    );
    drives.add([mounted()]);
    await Future<void>.delayed(Duration.zero);
    final hold = holds[drive]!.single;
    expect(hold.released, isFalse);
    hold.stop.complete(); // the eject asks
    await Future<void>.delayed(Duration.zero);
    reading.complete();
    final library = await settled();
    expect(hold.released, isTrue);
    expect(presetNames(library, 'Drift'), ['Bass/Bass One']);
    expect(logged, isEmpty);
  });

  test('a drive that cannot be read now is skipped', () async {
    repository = AbletonLibraryRepository(
      scan: PresetLibrary.scan,
      internalRoot: () async => internal.path,
      drives: drives.stream,
      beginDriveRead: (_) => null,
    );
    await settled();
    drives.add([mounted()]);
    final library = await settled();
    expect(presetNames(library, 'Drift'), ['Bass/Bass One']);
  });

  test('a read that fails lists nothing there, is logged, and ends the '
      'scan', () async {
    final library = await start(
      internalRoot: () async => throw const FileSystemException('no home'),
    );
    expect(library.scanning, isFalse);
    expect(library.devices, isEmpty);
    expect(logged.single, contains('Internal'));
    drives.add([mounted()]);
    expect(presetNames(await settled(), 'Drift'), ['Bass/Acid', 'Pad/Broken']);
  });

  test(
    'a scan that throws lists nothing, is logged, and ends the scan',
    () async {
      final library = await start(
        scan: (
          root, {
          required stopped,
          stopRequested,
          filesRead,
          wavetablesInto,
          samplesInto,
          keepsRack,
        }) async => throw StateError('broken'),
      );
      expect(library.scanning, isFalse);
      expect(library.devices, isEmpty);
      expect(logged.single, contains('broken'));
    },
  );

  test('a rescan reads presets copied in since, and every change is '
      'announced', () async {
    await start();
    final announced = <AbletonLibrary>[];
    repository.libraries.listen(announced.add);
    writePreset(
      internal,
      'Pad.adv',
      devicePreset('Drift', driftStored(shift: 0.5)),
    );
    await repository.rescan();
    expect(presetNames(repository.library, 'Drift'), ['/Pad', 'Bass/Bass One']);
    await Future<void>.delayed(Duration.zero);
    expect(announced.first.scanning, isTrue);
    expect(announced.last, repository.library);
  });

  test('presets with one name in one Live folder are listed Internal '
      'first, then by drive, then by path', () async {
    writePreset(
      internal,
      'Other/Bass/Acid.adv',
      devicePreset('Drift', driftStored()),
    );
    writePreset(
      internal,
      'Instruments/Drift/Bass/Acid.adv',
      devicePreset('Drift', driftStored()),
    );
    await start();
    drives.add([mounted()]);
    final bass = (await settled()).byDevice('Drift')!.folders.first;
    expect(bass.name, 'Bass');
    expect(
      [for (final p in bass.presets) (p.name, p.place, p.path)],
      [
        (
          'Acid',
          InternalPresets(internal.path),
          '${internal.path}/Instruments/Drift/Bass/Acid.adv',
        ),
        (
          'Acid',
          InternalPresets(internal.path),
          '${internal.path}/Other/Bass/Acid.adv',
        ),
        (
          'Acid',
          mounted(),
          '${usb.path}/Ableton Live Devices/Instruments/Drift/Bass/Acid.adv',
        ),
        (
          'Bass One',
          InternalPresets(internal.path),
          '${internal.path}/Instruments/Drift/Bass/Bass One.adv',
        ),
      ],
    );
  });

  test(
    'a rescan that finds nothing new leaves the library as it was',
    () async {
      final before = await start();
      final announced = <AbletonLibrary>[];
      final sub = repository.libraries.listen(announced.add);
      addTearDown(sub.cancel);
      await repository.rescan();
      await Future<void>.delayed(Duration.zero);
      expect(repository.library, before);
      expect(announced.map((l) => l.scanning), [true, false]);
    },
  );

  test('a drive is let go once its last file is read, while the last batch '
      'is still decoded', () async {
    final decoded = Completer<void>();
    await start(
      scan:
          (
            root, {
            required stopped,
            stopRequested,
            filesRead,
            wavetablesInto,
            samplesInto,
            keepsRack,
          }) async {
            final found = await PresetLibrary.scan(
              root,
              stopped: stopped,
              stopRequested: stopRequested,
              filesRead: filesRead,
            );
            if (root.path == usb.path) await decoded.future;
            return found;
          },
    );
    drives.add([mounted()]);
    while (holds[drive] == null || !holds[drive]!.single.released) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(repository.library.scanning, isTrue);
    decoded.complete();
    expect(presetNames(await settled(), 'Drift'), [
      'Bass/Acid',
      'Bass/Bass One',
      'Pad/Broken',
    ]);
  });

  test('the screen gets a turn between presets while a library is typed, '
      'and a removed drive ends it', () async {
    final preset = AbletonPresetReader.decode(
      devicePreset('Operator', deviceStored('Operator')),
      name: 'Tine',
    );
    const count = 20;
    const drive = DrivePresets(generation: 1, label: 'KIT', path: '/kit');
    var scanned = 0;
    repository = AbletonLibraryRepository(
      scan:
          (
            root, {
            required stopped,
            stopRequested,
            filesRead,
            wavetablesInto,
            samplesInto,
            keepsRack,
          }) async {
            filesRead?.call();
            if (root.path != drive.path) return const PresetLibrary([]);
            scanned++;
            return PresetLibrary([
              for (var i = 0; i < count; i++)
                LibraryEntry(
                  path: '/kit/$i.adv',
                  name: '$i',
                  folderPath: const [],
                  preset: preset,
                ),
            ]);
          },
      internalRoot: () async => '/presets',
      drives: drives.stream,
      beginDriveRead: (_) =>
          (release: () {}, stopRequested: Completer<void>().future),
    );
    Future<void> turn() => Future<void>.delayed(Duration.zero);
    drives.add(const [drive]);
    while (scanned == 0) {
      await turn();
    }
    var turns = 0;
    while (repository.library.scanning) {
      await turn();
      turns++;
    }
    expect(turns, greaterThanOrEqualTo(count - 1));
    expect(
      repository.library.byDevice('Operator')!.folders.single.presets,
      hasLength(count),
    );

    // Read again, and pulled out half way through.
    unawaited(repository.rescan());
    while (scanned == 1) {
      await turn();
    }
    for (var i = 0; i < count ~/ 2; i++) {
      await turn();
    }
    expect(repository.library.scanning, isTrue);
    drives.add(const []);
    while (repository.library.scanning) {
      await turn();
    }
    for (var i = 0; i < count; i++) {
      await turn();
    }
    expect(repository.library.devices, isEmpty);
  });

  test('a missing Internal folder lists nothing', () async {
    internal.deleteSync(recursive: true);
    final library = await start();
    internal.createSync(); // for the tear-down
    expect(library.devices, isEmpty);
  });
}

/// A drive read the test hands out: the eject's stop, and whether the
/// library let go.
final class _Hold {
  final stop = Completer<void>();
  bool released = false;
  void release() {
    released = true;
  }
}
