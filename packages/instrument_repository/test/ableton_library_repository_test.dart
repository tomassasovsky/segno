import 'dart:async';
import 'dart:io';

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

  setUp(() {
    internal = Directory.systemTemp.createTempSync('presets-internal-');
    usb = Directory.systemTemp.createTempSync('presets-usb-');
    addTearDown(() {
      internal.deleteSync(recursive: true);
      usb.deleteSync(recursive: true);
    });
    drives = StreamController<List<DrivePresets>>();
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
      devicePreset('Operator', const {'Volume': '0.5'}),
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
  Future<AbletonLibrary> start({PresetScan scan = PresetLibrary.scan}) async {
    repository = AbletonLibraryRepository(
      scan: scan,
      internalRoot: () async => internal.path,
      drives: drives.stream,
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
      expect(entry.sound, driftSound());
    },
  );

  test('a mounted drive adds its presets, merged by Live folder; playable '
      'devices come first, and what cannot play is listed as such', () async {
    await start();
    drives.add([mounted()]);
    final library = await settled();
    expect(library.devices.map((d) => d.device), [
      'Drift',
      'InstrumentGroupDevice',
      'Operator',
    ]);
    expect(library.devices.map((d) => d.playable), [true, false, false]);
    expect(presetNames(library, 'Drift'), [
      'Bass/Acid',
      'Bass/Bass One',
      'Pad/Broken',
    ]);
    final drift = library.byDevice('Drift')!;
    final acid = drift.folders.first.presets.first;
    expect(acid.place, mounted());
    expect(acid.sound, driftSound(preset: 'Acid', shift: 0.25));
    expect(drift.folders.last.presets.single.playable, isFalse);
    final operator = library.byDevice('Operator')!;
    expect(operator.folders.single.presets.single.playable, isFalse);
    expect(presetNames(library, 'InstrumentGroupDevice'), ['Racks/Layer']);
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

  test('a drive removed while it is read never appears', () async {
    final reading = Completer<void>();
    await start(
      scan: (root) async {
        if (root.path == usb.path) await reading.future;
        return await PresetLibrary.scan(root);
      },
    );
    drives.add([mounted()]);
    await Future<void>.delayed(Duration.zero);
    expect(repository.library.scanning, isTrue);
    drives.add(const []);
    reading.complete();
    final library = await settled();
    expect(presetNames(library, 'Drift'), ['Bass/Bass One']);
  });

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

  test('a missing Internal folder lists nothing', () async {
    internal.deleteSync(recursive: true);
    final library = await start();
    internal.createSync(); // for the tear-down
    expect(library.devices, isEmpty);
  });
}
