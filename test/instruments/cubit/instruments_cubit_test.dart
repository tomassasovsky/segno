import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart'
    show MonitorMode, kInstrumentSourceBase;
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart'
    show CallbackTelemetry, CallbackWindowStats;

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

  group('Listen while adding saves nothing', () {
    test('it plays the pick as a new instrument; Cancel discards it', () async {
      cubit
        ..openAdd()
        ..toggleListen();
      expect(cubit.state.dialog!.listening, isTrue);
      expect(rig.instruments.newAuditionSlot, 0);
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
      // Picking another sound stops the audition.
      cubit.pickSound('piano');
      expect(cubit.state.dialog!.listening, isFalse);
      expect(rig.instruments.newAuditionSlot, isNull);
      cubit
        ..toggleListen()
        ..cancelDialog();
      expect(cubit.state.dialog, isNull);
      expect(rig.instruments.newAuditionSlot, isNull);
      expect(sounding(), 0);
      expect(rig.looper.hasMonitor(kInstrumentSourceBase), isFalse);
      await settle();
      expect(rig.stored.instruments, isEmpty);
    });

    test('two quick taps start and stop it', () async {
      cubit
        ..openAdd()
        ..toggleListen()
        ..toggleListen();
      expect(cubit.state.dialog!.listening, isFalse);
      expect(rig.instruments.newAuditionSlot, isNull);
      expect(sounding(), 0);
      await settle();
      expect(rig.stored.instruments, isEmpty);
    });

    test('Add instrument after Listen adds the pick once, through the '
        'normal add', () async {
      cubit
        ..openAdd()
        ..toggleListen()
        ..pickSound('piano')
        ..toggleListen();
      final adding = cubit.confirmDialog(name: 'Grand piano');
      expect(rig.instruments.newAuditionSlot, isNull);
      // Add instrument again, and Listen, while the add runs: ignored.
      cubit
        ..openAdd()
        ..toggleListen();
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
      cubit
        ..openAdd()
        ..toggleListen();
      final adding = cubit.confirmDialog(name: 'Electric keys');
      await cubit.close();
      await adding;
      await settle();
      expect(rig.stored.instruments, hasLength(1));
      expect(rig.instruments.newAuditionSlot, isNull);
      cubit = InstrumentsCubit(settings: rig.settings, midi: rig.midi)
        ..openAdd()
        ..toggleListen();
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
      ..toggleListen();
    expect(sounding(), 1);
    cubit.pause();
    expect(cubit.state.dialog!.listening, isFalse);
    expect(rig.instruments.newAuditionSlot, isNull);
    expect(sounding(), 0);
    cubit.cancelDialog();
  });

  test('Listen on an instrument is not saved; Cancel restores, Use sound '
      'commits', () async {
    final id = await addKeys();
    cubit.openChooseSound();
    expect(cubit.state.dialog!.targetId, id);
    expect(cubit.state.dialog!.choice, 'keys');
    cubit
      ..pickSound('clav')
      ..toggleListen();
    expect(rig.instruments.state.auditions[id], 'clav');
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
    // Nothing to audition or use until a pick.
    cubit.toggleListen();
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
    'Listen says the free slots hold recorded material, as Add does',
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
      cubit
        ..openAdd()
        ..toggleListen();
      expect(cubit.state.notice, InstrumentsNotice.tombstoned);
      expect(cubit.state.dialog!.listening, isFalse);
      await cubit.confirmDialog(name: 'Electric keys');
      await settle();
      expect(cubit.state.notice, InstrumentsNotice.tombstoned);
    },
  );

  test('Listen says so when the sound cannot be played', () async {
    rig.looperEngine.monitorMuteResult = le.EngineResult.invalid;
    cubit
      ..openAdd()
      ..toggleListen();
    expect(cubit.state.notice, InstrumentsNotice.auditionFailed);
    expect(cubit.state.dialog!.listening, isFalse);
    expect(sounding(), 0);
    rig.looperEngine.monitorMuteResult = le.EngineResult.ok;
    cubit.cancelDialog();
  });

  test('a session recall under the dialog ends the audition', () async {
    cubit
      ..openAdd()
      ..toggleListen();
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
    cubit
      ..openAdd()
      ..toggleListen();
    expect(cubit.state.noticeSerial, 2);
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
}
