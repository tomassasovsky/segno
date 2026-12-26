import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart'
    show MonitorMode, kInstrumentSourceBase;
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart'
    show CallbackTelemetry, CallbackWindowStats;

import '../helpers/ableton_presets.dart';
import '../helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;
  late InstrumentsCubit cubit;

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
    cubit = InstrumentsCubit(settings: rig.settings, midi: rig.midi);
  });

  tearDown(() async {
    await cubit.close();
    await rig.dispose();
  });

  Future<String> addKeys() async {
    cubit.openAdd();
    await cubit.confirmDialog(name: 'Electric keys');
    await settle();
    return cubit.state.selected!.id;
  }

  test('starts with the library by family and no instrument', () {
    final library = cubit.state.library;
    expect(library.map((g) => g.family), SoundFamily.values);
    expect(library.first.sounds.map((s) => s.id), ['piano', 'keys', 'clav']);
    expect(cubit.state.parameters['keys'], hasLength(3));
    expect(cubit.state.instruments, isEmpty);
    expect(cubit.state.selected, isNull);
  });

  test('add opens on Electric keys and stores the pick', () async {
    cubit.openAdd();
    final dialog = cubit.state.dialog!;
    expect(dialog.adding, isTrue);
    expect(dialog.family, SoundFamily.keys);
    expect(dialog.choice, 'keys');
    cubit
      ..pickFamily(SoundFamily.synths)
      ..pickFamily(SoundFamily.synths);
    expect(cubit.state.dialog!.choice, 'lead');
    cubit.pickSound('pad');
    await cubit.confirmDialog(name: 'Warm pad');
    await settle();
    expect(cubit.state.dialog, isNull);
    expect(rig.stored.instruments.single.soundId, 'pad');
    expect(cubit.state.selected!.name, 'Warm pad');
    // A second one of the same name is numbered.
    cubit
      ..openAdd()
      ..pickFamily(SoundFamily.synths)
      ..pickSound('pad');
    await cubit.confirmDialog(name: 'Warm pad');
    await settle();
    expect(rig.stored.instruments.map((i) => i.name), [
      'Warm pad',
      'Warm pad 2',
    ]);
    expect(cubit.state.selected!.name, 'Warm pad 2');
  });

  int sounding() =>
      rig.engine.snapshot().instruments.voices.reduce((a, b) => a + b);

  group('Listening while adding saves nothing', () {
    test('the keys play the pick as a new instrument; Cancel discards '
        'it', () async {
      cubit.openAdd();
      expect(cubit.state.dialog!.listening, isTrue);
      expect(rig.instruments.newAuditionSlot, 0);
      expect(sounding(), 0);
      cubit.press(1, 60);
      expect(cubit.state.held, {1: 60});
      expect(sounding(), 1);
      // Heard live in the engine alone: the looper holds no monitor.
      expect(
        rig.looperEngine.monitorInputEnabled[kInstrumentSourceBase],
        isTrue,
      );
      expect(rig.looper.hasMonitor(kInstrumentSourceBase), isFalse);
      // Nothing is defined or stored, so a process death keeps nothing.
      expect(cubit.state.instruments, isEmpty);
      expect(rig.stored.instruments, isEmpty);
      expect(rig.store.values.containsKey('instruments.working_copy'), isFalse);
      // Picking another sound stops the notes and listens to that one.
      cubit.pickSound('piano');
      expect(cubit.state.held, isEmpty);
      expect(sounding(), 0);
      expect(cubit.state.dialog!.listening, isTrue);
      expect(rig.instruments.newAuditionSlot, 0);
      cubit.cancelDialog();
      expect(cubit.state.dialog, isNull);
      expect(rig.instruments.newAuditionSlot, isNull);
      expect(sounding(), 0);
      expect(rig.looper.hasMonitor(kInstrumentSourceBase), isFalse);
      await settle();
      expect(rig.stored.instruments, isEmpty);
    });

    test('Add after listening adds the pick once, through the normal '
        'add', () async {
      cubit
        ..openAdd()
        ..pickSound('piano');
      final adding = cubit.confirmDialog(name: 'Grand piano');
      expect(rig.instruments.newAuditionSlot, isNull);
      // Add instrument again while the add runs: ignored.
      cubit.openAdd();
      expect(cubit.state.dialog, isNull);
      expect(cubit.state.saving, isTrue);
      await adding;
      await settle();
      expect(cubit.state.saving, isFalse);
      final only = rig.stored.instruments.single;
      expect(only.soundId, 'piano');
      expect(only.name, 'Grand piano');
      expect(cubit.state.selected!.id, only.id);
      expect(rig.looper.monitorMode(only.source), MonitorMode.on);
      expect(cubit.state.notice, isNull);
    });

    test('closing the page ends it, and an add already started is the only '
        'instrument', () async {
      cubit.openAdd();
      final adding = cubit.confirmDialog(name: 'Electric keys');
      await cubit.close();
      await adding;
      await settle();
      expect(rig.stored.instruments, hasLength(1));
      expect(rig.instruments.newAuditionSlot, isNull);
      cubit = InstrumentsCubit(settings: rig.settings, midi: rig.midi)
        ..openAdd();
      expect(rig.instruments.newAuditionSlot, 1);
      await cubit.close();
      expect(rig.instruments.newAuditionSlot, isNull);
      expect(sounding(), 0);
      await settle();
      expect(rig.stored.instruments, hasLength(1));
      cubit = InstrumentsCubit(settings: rig.settings, midi: rig.midi);
    });
  });

  test('app pause stops the touch notes and the audition', () async {
    await addKeys();
    cubit.press(1, 60);
    expect(cubit.state.held, {1: 60});
    cubit.pause();
    expect(cubit.state.held, isEmpty);
    expect(sounding(), 0);
    cubit
      ..openAdd()
      ..press(2, 60);
    expect(sounding(), 1);
    cubit.pause();
    expect(cubit.state.dialog!.listening, isFalse);
    expect(rig.instruments.newAuditionSlot, isNull);
    expect(sounding(), 0);
    // Picking the same sound again listens again.
    cubit.pickSound(cubit.state.dialog!.choice!);
    expect(cubit.state.dialog!.listening, isTrue);
    cubit.press(2, 60);
    expect(sounding(), 1);
    cubit.cancelDialog();
  });

  test('Listening on an instrument is not saved; Cancel restores, Use sound '
      'commits', () async {
    final id = await addKeys();
    cubit.openChooseSound();
    expect(cubit.state.dialog!.targetId, id);
    expect(cubit.state.dialog!.choice, 'keys');
    cubit.pickSound('clav');
    expect(
      rig.instruments.state.auditions[id],
      PatchSound(id: 'clav', params: rig.instruments.soundDefaults('clav')!),
    );
    expect(rig.stored.byId(id)!.soundId, 'keys');
    cubit.cancelDialog();
    expect(rig.instruments.state.auditions, isEmpty);
    expect(rig.stored.byId(id)!.soundId, 'keys');

    cubit
      ..openChooseSound()
      ..pickSound('clav');
    await cubit.confirmDialog(name: 'Clavinet');
    await settle();
    final saved = rig.stored.byId(id)!;
    expect(saved.soundId, 'clav');
    expect(saved.params, rig.instruments.soundDefaults('clav'));
    expect(saved.name, 'Electric keys');
  });

  test(
    'a parameter draft is heard and not saved until it is committed',
    () async {
      final id = await addKeys();
      final saved = rig.stored.byId(id)!.params;
      cubit.setParam(id, 0, 10);
      await settle();
      expect(cubit.state.runtime.drafts[id]!.first, 10);
      expect(cubit.state.paramsOf(cubit.state.selected!).first, 10);
      expect(rig.stored.byId(id)!.params, saved);
      await cubit.commitParams(id);
      await settle();
      expect(rig.stored.byId(id)!.params.first, 10);
      expect(cubit.state.runtime.drafts, isEmpty);
      await cubit.resetParam(id, 0);
      await settle();
      expect(rig.stored.byId(id)!.params.first, saved.first);
      await cubit.resetParam('nobody', 0);
    },
  );

  test('Back during an edit discards the draft and saves nothing', () async {
    final id = await addKeys();
    final saved = rig.stored.byId(id)!.params;
    cubit.setParam(id, 1, 3);
    expect(rig.engine.simulatedParams(0)[1], 3);
    cubit.discardParams(id);
    await settle();
    expect(cubit.state.runtime.drafts, isEmpty);
    expect(rig.engine.simulatedParams(0), saved);
    await cubit.commitParams(id); // nothing left to commit
    await settle();
    expect(rig.stored.byId(id)!.params, saved);
  });

  test(
    'a draft belongs to its instrument; leaving it or the page drops it',
    () async {
      final first = await addKeys();
      final second = await addKeys();
      cubit
        ..select(first)
        ..setParam(first, 0, 7)
        // The card's instrument, not the one selected when the call lands.
        ..select(second);
      expect(rig.instruments.state.drafts, isEmpty);
      expect(
        rig.engine.simulatedParams(0).first,
        rig.stored.byId(first)!.params.first,
      );
      cubit.setParam(second, 0, 9);
      await cubit.commitParams(second);
      await settle();
      expect(rig.stored.byId(second)!.params.first, 9);
      expect(rig.stored.byId(first)!.params.first, isNot(7));
      cubit.setParam(second, 2, 1);
      await cubit.close();
      expect(rig.instruments.state.drafts, isEmpty);
      cubit = InstrumentsCubit(settings: rig.settings, midi: rig.midi);
    },
  );

  test('a Hear live that could not be saved says so', () async {
    rig.store.failing.add('mix_settings');
    cubit.openAdd();
    await cubit.confirmDialog(name: 'Electric keys');
    await settle();
    expect(rig.stored.instruments, hasLength(1));
    expect(cubit.state.notice, InstrumentsNotice.saveFailed);
  });

  test('Choose sound does nothing with no sounds at all', () async {
    final empty = InstrumentsRig();
    empty.engine.noSounds = true;
    await empty.start();
    empty.instruments.apply(
      const InstrumentsWorkingCopy(
        instruments: [
          Instrument(
            id: 'old',
            slot: 0,
            name: 'Old',
            sound: PatchSound(id: 'keys', params: [0, 0, 0]),
          ),
        ],
      ),
    );
    final page = InstrumentsCubit(settings: empty.settings, midi: empty.midi);
    expect(page.state.library, isEmpty);
    page
      ..openChooseSound()
      ..openAdd();
    expect(page.state.dialog, isNull);
    await page.close();
    await empty.dispose();
  });

  test('rename saves a new name and ignores a blank one', () async {
    final id = await addKeys();
    await cubit.rename('  ');
    await cubit.rename('Rhodes');
    await settle();
    expect(rig.stored.byId(id)!.name, 'Rhodes');
  });

  test('the controller toggles save MIDI and computer keys', () async {
    final id = await addKeys();
    await cubit.setMidiEnabled(enabled: true);
    await cubit.setComputerKeysEnabled(enabled: true);
    await settle();
    expect(rig.stored.byId(id)!.midi.enabled, isTrue);
    expect(rig.stored.byId(id)!.keys.enabled, isTrue);
  });

  test('the instrument shown is the one the keyboard plays', () async {
    final first = await addKeys();
    await cubit.setMidiEnabled(enabled: true);
    final second = await addKeys();
    expect(rig.settings.repository.state.chosen!.id, first);
    await cubit.setMidiEnabled(enabled: true);
    expect(rig.settings.repository.state.chosen!.id, second);
    cubit.select(first);
    expect(rig.settings.repository.state.chosen!.id, first);
    await cubit.setLayer(layer: true);
    await settle();
    expect(rig.stored.byId(first)!.midi.layer, isTrue);
    expect(rig.settings.repository.state.chosen!.id, second);
  });

  test('remove is refused while a track records from the instrument', () async {
    final id = await addKeys();
    await rig.routeFirstLane(0, 32);
    rig.looperEngine.nextSnapshot = rig.routed(
      input: 32,
      state: le.TrackState.recording,
    );
    await cubit.remove();
    expect(cubit.state.notice, InstrumentsNotice.capturing);
    expect(rig.stored.byId(id), isNotNull);
  });

  test(
    'removing an instrument recordings name keeps its label and says so',
    () async {
      await addKeys();
      await rig.routeFirstLane(0, 32);
      rig.looper.record();
      rig.looperEngine.nextSnapshot = rig.routed(input: 32);
      await cubit.remove();
      await settle();
      expect(cubit.state.notice, InstrumentsNotice.removedKeepsLabel);
      expect(rig.stored.tombstones, hasLength(1));
      expect(cubit.state.instruments, isEmpty);
    },
  );

  test('removing the last instrument leaves the empty page', () async {
    final first = await addKeys();
    final second = await addKeys();
    expect(cubit.state.selected!.id, second);
    await cubit.remove();
    await settle();
    expect(cubit.state.selected!.id, first);
    await cubit.remove();
    await settle();
    expect(cubit.state.selected, isNull);
    expect(cubit.state.notice, isNull);
    expect(rig.stored.instruments, isEmpty);
  });

  test('a note the audio cannot start is a failure Retry clears', () async {
    await addKeys();
    rig.engine.noteResult = le.EngineResult.notRunning;
    cubit.press(1, 60);
    await settle();
    final id = cubit.state.selected!.id;
    expect(cubit.state.runtime.audioFailed, {id});
    expect(cubit.state.held, {1: 60});
    cubit.release(1);
    expect(cubit.state.held, isEmpty);
    rig.engine.noteResult = null;
    cubit.retryAudio();
    await settle();
    expect(cubit.state.runtime.audioFailed, isEmpty);
  });

  test('an unavailable sound offers another sound and no Retry', () async {
    rig.instruments.apply(
      const InstrumentsWorkingCopy(
        instruments: [
          Instrument(
            id: 'old',
            slot: 0,
            name: 'Old',
            sound: PatchSound(id: 'theremin', params: [0, 0, 0]),
          ),
        ],
      ),
    );
    await settle();
    expect(cubit.state.runtime.unavailable, {'old'});
    cubit.press(1, 60);
    await settle();
    expect(cubit.state.runtime.audioFailed, isEmpty);
    cubit
      ..release(1)
      ..openChooseSound();
    expect(cubit.state.dialog!.choice, isNull);
    expect(cubit.state.dialog!.family, SoundFamily.keys);
    // Nothing to listen to or use until a pick.
    expect(cubit.state.dialog!.listening, isFalse);
    await cubit.confirmDialog(name: 'x');
    expect(cubit.state.dialog, isNotNull);
  });

  test('Restore returns a lowered voice limit', () async {
    await addKeys();
    rig.engine.nextCallbackTelemetry = CallbackTelemetry.empty;
    cubit.press(1, 60);
    await rig.tick();
    rig.engine.nextCallbackTelemetry = const CallbackTelemetry(
      session: CallbackWindowStats(latePeriods: 3),
    );
    await rig.tick();
    expect(cubit.state.runtime.voiceLimitReduced, isTrue);
    cubit.restoreVoiceLimit();
    await settle();
    expect(cubit.state.runtime.voiceLimitReduced, isFalse);
  });

  test(
    'listening says the free slots hold recorded material, as Add does',
    () async {
      await addKeys();
      await rig.routeFirstLane(0, 32);
      rig.looper.record();
      rig.looperEngine.nextSnapshot = rig.routed(input: 32);
      await cubit.remove();
      await settle();
      for (var i = 0; i < 7; i++) {
        await addKeys();
      }
      expect(rig.stored.tombstones, hasLength(1));
      cubit.openAdd();
      expect(cubit.state.notice, InstrumentsNotice.tombstoned);
      expect(cubit.state.dialog!.listening, isFalse);
      await cubit.confirmDialog(name: 'Electric keys');
      await settle();
      expect(cubit.state.notice, InstrumentsNotice.tombstoned);
    },
  );

  test('listening says so when the sound cannot be played', () async {
    rig.looperEngine.monitorMuteResult = le.EngineResult.invalid;
    cubit.openAdd();
    expect(cubit.state.notice, InstrumentsNotice.auditionFailed);
    expect(cubit.state.dialog!.listening, isFalse);
    expect(sounding(), 0);
    rig.looperEngine.monitorMuteResult = le.EngineResult.ok;
    cubit.cancelDialog();
  });

  test('a session recall under the dialog ends the audition', () async {
    cubit
      ..openAdd()
      ..press(1, 60);
    expect(sounding(), 1);
    await rig.settings.owner.runExclusive(
      () => rig.settings.installSession(
        const InstrumentsWorkingCopy(
          instruments: [
            Instrument(
              id: 'recalled',
              slot: 0,
              name: 'Pad',
              sound: PatchSound(id: 'pad', params: [42, 60, 72]),
            ),
          ],
        ),
      ),
    );
    await settle();
    expect(cubit.state.dialog!.listening, isFalse);
    expect(sounding(), 0);
    cubit.cancelDialog();
    expect(rig.stored.byId('recalled'), isNotNull);
  });

  test('a full set of eight refuses another add', () async {
    for (var i = 0; i < 8; i++) {
      await addKeys();
    }
    cubit.openAdd();
    await cubit.confirmDialog(name: 'Electric keys');
    await settle();
    expect(cubit.state.notice, InstrumentsNotice.full);
    cubit.openAdd();
    // Opening Add tells it once, and confirming again.
    expect(cubit.state.noticeSerial, 3);
    expect(cubit.state.notice, InstrumentsNotice.full);
    cubit.cancelDialog();
  });

  test(
    'select shows another instrument, and not while the dialog is open',
    () async {
      final first = await addKeys();
      await addKeys();
      cubit.select(first);
      expect(cubit.state.selected!.id, first);
      cubit
        ..openAdd()
        ..select('nobody');
      expect(cubit.state.selected!.id, first);
      cubit.cancelDialog();
    },
  );

  group('the Ableton section', () {
    late AbletonLibraryRepository library;
    late StreamController<List<DrivePresets>> drives;
    late InstrumentsCubit ableton;
    late List<AbletonParameter> drift;

    setUp(() async {
      drift = rig.instruments.parametersOfDevice('Drift');
      drives = StreamController<List<DrivePresets>>();
      library = fixtureLibrary(drift, [
        ...penLibrary(),
        ...rackPresets,
        const FixturePreset('Amber Pad', shift: 0.4),
      ], drives: drives.stream);
      drives.add([stageKit]);
      while (library.library.scanning || library.library.devices.isEmpty) {
        await settle();
      }
      ableton = InstrumentsCubit(
        settings: rig.settings,
        midi: rig.midi,
        ableton: library,
      );
    });

    tearDown(() async {
      await ableton.close();
      await library.dispose();
      await drives.close();
    });

    String path(String name, {String root = internalPresetsRoot}) =>
        bassPresets.firstWhere((p) => p.name == name && p.root == root).path;

    test('a build without a library shows no section', () {
      expect(cubit.state.ableton, isNull);
      cubit
        ..openAdd()
        ..openAbleton();
      expect(cubit.state.dialog!.ableton, isNull);
      cubit
        ..lookAgain()
        ..cancelDialog();
    });

    test('a saved sound joins its device in a Saved folder, and is picked '
        'and heard like a preset', () async {
      const sound = AbletonSound(
        device: 'Drift',
        presetName: 'My pad',
        values: {},
      );
      expect(
        await rig.settings.saveSound(name: 'My pad', sound: sound),
        isTrue,
      );
      await settle();
      final saved = ableton.state.ableton!.byDevice('Drift')!.folders.first;
      expect(saved.saved, isTrue);
      final entry = saved.presets.single;
      expect(entry.name, 'My pad');
      ableton
        ..openAdd()
        ..openAbleton()
        ..browseAbleton(device: 'Drift', folder: saved.name)
        ..pickPreset(entry.path);
      expect(ableton.state.dialogSound, entry.sound);
      ableton.cancelDialog();
    });

    test('device, folder, preset; Listen and Add play the preset', () async {
      expect(ableton.state.ableton!.devices.first.device, 'UltraAnalog');
      ableton
        ..openAdd()
        ..openAbleton()
        ..openAbleton();
      expect(ableton.state.dialog!.ableton, const AbletonBrowse());
      expect(ableton.state.dialogSound, isNull);
      ableton
        ..browseAbleton(device: 'Drift')
        ..pickPreset(path('Glass Sub'));
      // Nothing is picked outside a folder.
      expect(ableton.state.dialog!.ableton!.pick, isNull);
      ableton
        ..browseAbleton(device: 'Drift', folder: 'Bass')
        ..browseAbleton(device: 'Drift', folder: 'Bass')
        ..pickPreset(path('Glass Sub'))
        ..pickPreset(path('Glass Sub'));
      final glassSub = driftSoundOf(drift, bassPresets[2]);
      expect(ableton.state.pickedPreset!.name, 'Glass Sub');
      expect(ableton.state.dialogSound, glassSub);
      expect(ableton.state.dialog!.listening, isTrue);
      expect(rig.instruments.newAuditionSlot, isNotNull);
      // Moving away stops the audition.
      ableton.browseAbleton(device: 'Drift');
      expect(ableton.state.dialog!.listening, isFalse);
      ableton
        ..browseAbleton(device: 'Drift', folder: 'Bass')
        ..pickPreset(path('Glass Sub'));
      await ableton.confirmDialog(name: 'Glass Sub');
      await settle();
      final added = rig.stored.instruments.single;
      expect(added.sound, glassSub);
      expect(added.name, 'Glass Sub');
    });

    test('a refused Listen on an instrument goes back to the sound it '
        'plays', () async {
      final id = await addKeys();
      ableton
        ..select(id)
        ..openChooseSound()
        ..openAbleton()
        ..browseAbleton(device: 'Drift', folder: 'Bass');
      rig.instruments.refuseListen = true;
      ableton.pickPreset(path('Glass Sub'));
      expect(ableton.state.notice, InstrumentsNotice.auditionFailed);
      expect(rig.instruments.state.auditions, isEmpty);
      // The page shows the instrument's own sound picked again, so the
      // keys it draws suit what still plays.
      expect(ableton.state.dialog!.ableton, isNull);
      expect(ableton.state.dialog!.choice, 'keys');
      expect(
        ableton.state.dialogSound,
        PatchSound(id: 'keys', params: rig.instruments.soundDefaults('keys')!),
      );
      rig.instruments.refuseListen = false;
      ableton.cancelDialog();
    });

    test('an unplayable preset can be picked, but not heard or added', () {
      ableton
        ..openAdd()
        ..openAbleton()
        ..browseAbleton(device: 'Drift', folder: 'Bass')
        ..pickPreset(path('Rubber Low', root: stageKit.path));
      expect(
        ableton.state.pickedPreset!.unplayable,
        PresetUnplayable.valuesUnreadable,
      );
      expect(ableton.state.dialogSound, isNull);
      expect(ableton.state.dialog!.listening, isFalse);
      unawaited(ableton.confirmDialog(name: 'Rubber Low'));
      expect(ableton.state.dialog, isNotNull);
      // A Segno family leaves the section.
      ableton.pickFamily(ableton.state.dialog!.family);
      expect(ableton.state.dialog!.ableton, isNull);
      ableton.cancelDialog();
    });

    test('choosing a sound opens at the preset the instrument plays, and '
        'gives a patch instrument a preset', () async {
      final id = await addKeys();
      ableton
        ..select(id)
        ..openChooseSound();
      expect(ableton.state.dialog!.ableton, isNull);
      ableton
        ..openAbleton()
        ..browseAbleton(device: 'Drift', folder: 'Bass')
        ..pickPreset(path('Wide Mono', root: stageKit.path));
      expect(
        rig.instruments.state.auditions[id],
        driftSoundOf(drift, bassPresets[5]),
      );
      await ableton.confirmDialog(name: 'Wide Mono');
      await settle();
      expect(rig.stored.byId(id)!.sound, driftSoundOf(drift, bassPresets[5]));
      expect(rig.stored.byId(id)!.name, 'Electric keys');

      ableton.openChooseSound();
      expect(
        ableton.state.dialog!.ableton,
        AbletonBrowse(
          device: 'Drift',
          folder: 'Bass',
          pick: path('Wide Mono', root: stageKit.path),
        ),
      );
      // The same preset again changes nothing.
      await ableton.confirmDialog(name: 'Wide Mono');
      await settle();
      expect(rig.stored.byId(id)!.sound, driftSoundOf(drift, bassPresets[5]));
    });

    Future<String> editedPreset(int fixture) async {
      final id = await addKeys();
      ableton.select(id);
      await rig.settings.chooseAbletonPreset(
        id,
        driftSoundOf(drift, bassPresets[fixture]),
      );
      await settle();
      // The player edits it in the editor.
      rig.settings.setDeviceParam(id, 'Filter_Resonance', 0.9);
      await rig.settings.commitParams(id);
      await settle();
      return id;
    }

    test("a rack's sound opens on the rack, edited or not, though its "
        'device has a preset of that name', () async {
      final id = await addKeys();
      ableton.select(id);
      final rack = ableton.state.ableton!
          .byDevice('InstrumentGroupDevice')!
          .folders
          .expand((folder) => folder.presets)
          .firstWhere((entry) => entry.name == 'Amber Pad');
      final at = AbletonBrowse(
        device: 'InstrumentGroupDevice',
        folder: 'Pads',
        pick: rack.path,
      );
      await rig.settings.chooseAbletonPreset(id, rack.sound!);
      await settle();
      ableton.openChooseSound();
      expect(ableton.state.dialog!.ableton, at);
      ableton.cancelDialog();
      rig.settings.setDeviceParam(id, 'Filter_Resonance', 0.9);
      await rig.settings.commitParams(id);
      await settle();
      ableton.openChooseSound();
      expect(ableton.state.dialog!.ableton, at);
      ableton.cancelDialog();
    });

    test('an edited preset with a name of its own opens on that entry, '
        'which changes nothing; another entry loads in full', () async {
      final id = await editedPreset(5);
      final edited = rig.stored.byId(id)!.sound;
      expect(edited, isNot(driftSoundOf(drift, bassPresets[5])));

      ableton.openChooseSound();
      final wideMono = path('Wide Mono', root: stageKit.path);
      expect(ableton.state.dialog!.ableton!.pick, wideMono);
      expect(ableton.state.dialog!.openedOn, wideMono);
      expect(ableton.state.dialogConfirms, isFalse);
      await ableton.confirmDialog(name: 'Wide Mono');
      await settle();
      expect(ableton.state.dialog, isNotNull, reason: 'nothing to confirm');
      expect(rig.stored.byId(id)!.sound, edited);

      ableton.pickPreset(path('Glass Sub'));
      expect(ableton.state.dialogConfirms, isTrue);
      // Back on the one it opened on, nothing would change again.
      ableton.pickPreset(wideMono);
      expect(ableton.state.dialogConfirms, isFalse);
      // An instrument whose sound cannot play may take its own preset
      // again, which retries it.
      expect(
        ableton.state
            .copyWith(
              runtime: ableton.state.runtime.copyWith(unavailable: {id}),
            )
            .dialogConfirms,
        isTrue,
      );
      ableton.pickPreset(path('Glass Sub'));
      await ableton.confirmDialog(name: 'Glass Sub');
      await settle();
      expect(rig.stored.byId(id)!.sound, driftSoundOf(drift, bassPresets[2]));
    });

    test('an edited preset whose name several entries share opens at its '
        'folder with nothing picked; either entry loads in full', () async {
      final id = await editedPreset(0);
      ableton.openChooseSound();
      expect(
        ableton.state.dialog!.ableton,
        const AbletonBrowse(device: 'Drift', folder: 'Bass'),
      );
      expect(ableton.state.dialog!.openedOn, isNull);
      expect(ableton.state.dialogConfirms, isFalse);
      ableton.pickPreset(path('Deep Round'));
      expect(ableton.state.dialogConfirms, isTrue);
      // The same name on the drive is another preset.
      ableton.pickPreset(path('Deep Round', root: stageKit.path));
      expect(ableton.state.dialogConfirms, isTrue);
      await ableton.confirmDialog(name: 'Deep Round');
      await settle();
      expect(rig.stored.byId(id)!.sound, driftSoundOf(drift, bassPresets[1]));
    });

    test('the preset the dialog opened on is a pick like any other once the '
        "instrument's sound changes", () async {
      final id = await editedPreset(5);
      ableton.openChooseSound();
      expect(ableton.state.dialog!.openedOn, isNotNull);
      // Edited again under the dialog (another session's recall, say).
      rig.settings.setDeviceParam(id, 'Filter_Resonance', 0.2);
      await rig.settings.commitParams(id);
      await settle();
      expect(ableton.state.dialog!.openedOn, isNull);
      expect(ableton.state.dialogConfirms, isTrue);
      await ableton.confirmDialog(name: 'Wide Mono');
      await settle();
      expect(rig.stored.byId(id)!.sound, driftSoundOf(drift, bassPresets[5]));
    });

    test('a drive pulled while its preset is heard stops Listen, and the '
        'section steps back to what is still listed', () async {
      ableton
        ..openAdd()
        ..openAbleton()
        ..browseAbleton(device: 'Drift', folder: 'Bass')
        ..pickPreset(path('Wide Mono', root: stageKit.path));
      expect(ableton.state.dialog!.listening, isTrue);
      drives.add([]);
      while (ableton.state.pickedPreset != null ||
          ableton.state.dialog!.ableton!.pick != null) {
        await settle();
      }
      expect(ableton.state.dialog!.listening, isFalse);
      expect(rig.instruments.newAuditionSlot, isNull);
      expect(
        ableton.state.dialog!.ableton,
        const AbletonBrowse(device: 'Drift', folder: 'Bass'),
      );
      // Deeper levels that went step back too.
      ableton.browseAbleton(device: 'UltraAnalog', folder: 'Gone');
      await settle();
      ableton.lookAgain();
      while (ableton.state.dialog!.ableton!.folder != null) {
        await settle();
      }
      expect(
        ableton.state.dialog!.ableton,
        const AbletonBrowse(device: 'UltraAnalog'),
      );
      ableton
        ..browseAbleton(device: 'Gone')
        ..lookAgain();
      while (ableton.state.dialog!.ableton!.device != null) {
        await settle();
      }
      ableton.cancelDialog();
    });

    test(
      'a preset no longer listed opens by name, else at its device',
      () async {
        final id = await addKeys();
        ableton.select(id);
        Future<void> give(AbletonSound sound) async {
          await rig.settings.chooseAbletonPreset(id, sound);
          await settle();
        }

        await give(
          driftSoundOf(drift, const FixturePreset('Glass Sub', shift: 0.4)),
        );
        ableton.openChooseSound();
        expect(ableton.state.dialog!.ableton!.pick, path('Glass Sub'));
        ableton.cancelDialog();

        await give(
          driftSoundOf(drift, const FixturePreset('Gone', shift: 0.4)),
        );
        ableton.openChooseSound();
        expect(
          ableton.state.dialog!.ableton,
          const AbletonBrowse(device: 'Drift'),
        );
        ableton.cancelDialog();
      },
    );

    test('Look again reads every place again', () async {
      final seen = <bool>[];
      final watching = ableton.stream.listen(
        (state) => seen.add(state.ableton!.scanning),
      );
      ableton.lookAgain();
      expect(library.library.scanning, isTrue);
      while (library.library.scanning) {
        await settle();
      }
      await settle();
      await watching.cancel();
      expect(seen, containsAllInOrder([true, false]));
      expect(seen.last, isFalse);
      expect(ableton.state.ableton!.devices, hasLength(9));
    });
  });
}
