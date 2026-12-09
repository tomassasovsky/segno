import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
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

  test('Listen while adding auditions on a provisional instrument that '
      'Cancel removes', () async {
    cubit.openAdd();
    await cubit.toggleListen(name: 'Electric keys');
    await settle();
    final dialog = cubit.state.dialog!;
    expect(dialog.listening, isTrue);
    final id = dialog.provisionalId!;
    expect(cubit.state.runtime.auditions[id], 'keys');
    expect(rig.engine.snapshot().instruments.voices.reduce((a, b) => a + b), 1);
    // The strip does not show it while the dialog is open.
    expect(cubit.state.instruments, isEmpty);
    // Picking another sound stops the audition.
    cubit.pickSound('piano');
    await settle();
    expect(cubit.state.dialog!.listening, isFalse);
    expect(cubit.state.runtime.auditions, isEmpty);
    await cubit.cancelDialog();
    await settle();
    expect(cubit.state.dialog, isNull);
    expect(rig.stored.instruments, isEmpty);
  });

  test('Add instrument after Listen keeps the auditioned instrument with '
      'the pick', () async {
    cubit.openAdd();
    await cubit.toggleListen(name: 'Electric keys');
    cubit.pickSound('piano');
    await cubit.toggleListen(name: 'Grand piano');
    await cubit.toggleListen(name: 'Grand piano'); // Stop
    expect(cubit.state.dialog!.listening, isFalse);
    await cubit.confirmDialog(name: 'Grand piano');
    await settle();
    final only = rig.stored.instruments.single;
    expect(only.soundId, 'piano');
    expect(only.name, 'Grand piano');
    expect(cubit.state.selected!.id, only.id);
    expect(cubit.state.runtime.auditions, isEmpty);
  });

  test('Listen on an instrument is not saved; Cancel restores, Use sound '
      'commits', () async {
    final id = await addKeys();
    cubit.openChooseSound();
    expect(cubit.state.dialog!.targetId, id);
    expect(cubit.state.dialog!.choice, 'keys');
    cubit.pickSound('clav');
    await cubit.toggleListen(name: 'Clavinet');
    expect(cubit.state.runtime.auditions[id], 'clav');
    expect(rig.stored.byId(id)!.soundId, 'keys');
    await cubit.cancelDialog();
    expect(cubit.state.runtime.auditions, isEmpty);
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
      cubit.setParam(0, 10);
      await settle();
      expect(cubit.state.runtime.drafts[id]!.first, 10);
      expect(cubit.state.paramsOf(cubit.state.selected!).first, 10);
      expect(rig.stored.byId(id)!.params, saved);
      await cubit.commitParams();
      await settle();
      expect(rig.stored.byId(id)!.params.first, 10);
      expect(cubit.state.runtime.drafts, isEmpty);
      await cubit.resetParam(0);
      await settle();
      expect(rig.stored.byId(id)!.params.first, saved.first);
    },
  );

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
    await cubit.toggleListen(name: 'x');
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

  test('a full set of eight refuses another add', () async {
    for (var i = 0; i < 8; i++) {
      await addKeys();
    }
    cubit.openAdd();
    await cubit.confirmDialog(name: 'Electric keys');
    await settle();
    expect(cubit.state.notice, InstrumentsNotice.full);
    cubit.openAdd();
    await cubit.toggleListen(name: 'Electric keys');
    expect(cubit.state.noticeSerial, 2);
    await cubit.cancelDialog();
  });

  test('closing with a provisional instrument removes it', () async {
    cubit.openAdd();
    await cubit.toggleListen(name: 'Electric keys');
    expect(rig.stored.instruments, hasLength(1));
    await cubit.close();
    expect(rig.stored.instruments, isEmpty);
    cubit = InstrumentsCubit(settings: rig.settings, midi: rig.midi);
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
      await cubit.cancelDialog();
    },
  );
}
