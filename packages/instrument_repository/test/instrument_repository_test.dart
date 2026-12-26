import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno_engine/segno_engine.dart' hide EngineResult;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/testing.dart';

/// A mock engine that refuses the next few patch changes and route tables,
/// as a full event ring and an unacknowledged table do.
class _RefusingEngine extends MockAudioEngine {
  int refusePatches = 0;
  int refuseRoutes = 0;

  @override
  le.EngineResult setInstrument({
    required int slot,
    required int? patch,
    List<double>? params,
  }) {
    if (refusePatches > 0) {
      refusePatches--;
      return le.EngineResult.capacity;
    }
    return super.setInstrument(slot: slot, patch: patch, params: params);
  }

  /// What every note start answers, when set.
  le.EngineResult? noteResult;

  @override
  le.EngineResult instrumentNoteOn({
    required int slot,
    required int origin,
    required int note,
    required int velocity,
  }) =>
      noteResult ??
      super.instrumentNoteOn(
        slot: slot,
        origin: origin,
        note: note,
        velocity: velocity,
      );

  @override
  le.EngineResult instrumentChordOn({
    required int slot,
    required int origin,
    required List<int> notes,
    required int velocity,
  }) =>
      noteResult ??
      super.instrumentChordOn(
        slot: slot,
        origin: origin,
        notes: notes,
        velocity: velocity,
      );

  @override
  le.EngineResult setInstrumentRoutes(List<InstrumentRoute> routes) {
    if (refuseRoutes > 0) {
      refuseRoutes--;
      return le.EngineResult.notReady;
    }
    return super.setInstrumentRoutes(routes);
  }
}

void main() {
  const pad = 6;
  const keys = 1;
  const lead = 5;

  late _RefusingEngine engine;
  late StreamController<EngineSnapshot> snapshots;
  late OpenMidiCaptures captures;
  late InstrumentRepository repository;

  /// Patch [id] with its defaults, as Listen previews it (an unknown id
  /// with zeros).
  PatchSound patch(String id) => PatchSound(
    id: id,
    params: repository.soundDefaults(id) ?? const [0, 0, 0],
  );

  void tick() => snapshots.add(engine.snapshot());

  Future<void> pump() async {
    tick();
    await Future<void>.delayed(Duration.zero);
  }

  const two = InstrumentsWorkingCopy(
    instruments: [
      Instrument(
        id: 'a',
        slot: 0,
        name: 'Pad',
        sound: PatchSound(id: 'pad', params: [42, 60, 72]),
        midi: MidiNoteInput(enabled: true, deviceId: 'kb', channel: 1),
      ),
      Instrument(
        id: 'b',
        slot: 3,
        name: 'Keys',
        sound: PatchSound(id: 'keys', params: [10, 20, 30]),
      ),
    ],
  );

  setUp(() async {
    engine = _RefusingEngine();
    snapshots = StreamController<EngineSnapshot>();
    captures = OpenMidiCaptures();
    repository = InstrumentRepository(
      engine: engine,
      snapshots: snapshots.stream,
      midiCaptures: captures,
    );
    engine.start(engine.defaultConfig);
  });

  tearDown(() async {
    await repository.dispose();
    await snapshots.close();
  });

  List<int> patches() => engine.snapshot().instruments.patches;

  /// Opens a capture of device [id], as the MIDI side does when it appears.
  ({MidiClient client, FakeMidiBindings bindings}) plug(String id) {
    final bindings = FakeMidiBindings();
    final client = MidiClient(bindings: bindings, captures: captures)
      ..open(id, (_, _, _, _) {});
    addTearDown(client.dispose);
    return (client: client, bindings: bindings);
  }

  group('sound library', () {
    test('lists every sound in catalogue order with its family', () {
      final sounds = repository.sounds;
      final catalogue = engine.synthCatalogue();
      expect(sounds.map((s) => s.id), catalogue.patches.map((p) => p.id));
      expect(sounds, hasLength(19));
      final piano = sounds.first;
      expect(piano.id, 'piano');
      expect(piano.family, SoundFamily.keys);
      expect(piano.defaults, catalogue.byId('piano')!.defaults);
      expect(piano.isDrums, isFalse);
      expect(sounds.firstWhere((s) => s.id == 'drums').isDrums, isTrue);
      expect(
        sounds.first,
        InstrumentSound(
          id: 'piano',
          family: SoundFamily.keys,
          defaults: piano.defaults,
        ),
      );
    });

    test("gives a sound's three parameters with their units", () {
      final keys = repository.parametersOf('keys');
      expect(keys.map((p) => p.key), ['brightness', 'decay', 'character']);
      expect(keys.map((p) => p.unit), [
        SoundUnit.percent,
        SoundUnit.seconds,
        SoundUnit.percent,
      ]);
      expect(keys[1].valueAt(60), closeTo(1.52, 1e-9));
      final cutoff = repository.parametersOf('lead').first;
      expect(cutoff.unit, SoundUnit.hertz);
      expect(cutoff.exponential, isTrue);
      expect(cutoff.valueAt(0), closeTo(cutoff.atMin, 1e-6));
      expect(cutoff.valueAt(100), closeTo(cutoff.atMax, 1e-6));
      expect(cutoff.valueAt(double.nan), closeTo(cutoff.atMin, 1e-6));
      expect(cutoff.valueAt(150), closeTo(cutoff.atMax, 1e-6));
      expect(
        keys.first,
        const SoundParameter(
          key: 'brightness',
          unit: SoundUnit.percent,
          atMin: 0,
          atMax: 100,
        ),
      );
      expect(repository.parametersOf('no such sound'), isEmpty);
    });
  });

  group('the instrument the keyboard plays', () {
    Instrument played(String id, int slot, {bool layer = false}) => Instrument(
      id: id,
      slot: slot,
      name: id,
      sound: patch('pad'),
      midi: MidiNoteInput(enabled: true, layer: layer, deviceId: 'kb'),
    );
    List<int> playing() => [
      for (final (slot, route)
          in engine.simulatedRoutes.indexed)
        if (route.midiEnabled && !route.resting) slot,
    ];

    setUp(() async {
      plug('kb');
      repository.apply(
        InstrumentsWorkingCopy(
          instruments: [
            played('bass', 0),
            played('pads', 1, layer: true),
            played('lead', 2),
          ],
        ),
      );
      await pump();
    });

    test('is the first, with the layers', () {
      expect(repository.state.chosen!.id, 'bass');
      expect(repository.state.choices.map((i) => i.id), ['bass', 'lead']);
      expect(repository.state.layers.map((i) => i.id), ['pads']);
      expect(playing(), [0, 1]);
    });

    test('changes to the next and the one before, round the ends', () {
      expect(repository.chooseBy(1), isTrue);
      expect(playing(), [1, 2]);
      expect(repository.chooseBy(1), isTrue);
      expect(playing(), [0, 1]);
      expect(repository.chooseBy(-1), isTrue);
      expect(repository.state.chosen!.id, 'lead');
    });

    test('is not a layer, or an instrument that is gone', () {
      expect(repository.choose('pads'), isFalse);
      expect(repository.choose('nobody'), isFalse);
      expect(playing(), [0, 1]);
    });

    test('is the first again once the chosen one is gone, and with one there '
        'is nothing to change to', () {
      repository
        ..choose('lead')
        ..apply(InstrumentsWorkingCopy(instruments: [played('bass', 0)]));
      expect(repository.state.chosen!.id, 'bass');
      expect(repository.chooseBy(1), isFalse);
      repository.apply(const InstrumentsWorkingCopy());
      expect(repository.state.chosen, isNull);
      expect(repository.chooseBy(1), isFalse);
    });

    test('goes back to the first with chooseFirst', () {
      repository
        ..choose('lead')
        ..chooseFirst();
      expect(playing(), [0, 1]);
    });
  });

  group('live feedback', () {
    test('reports the monitor peaks on the first snapshot', () async {
      expect(repository.latestMonitorPeaks, isEmpty);
      final peaks = repository.monitorPeaks.first;
      await pump();
      expect(await peaks, hasLength(kMaxInstruments));
      expect(repository.latestMonitorPeaks, everyElement(0.0));
      await pump();
    });

    test('marks a refused note as an audio failure until one starts, or '
        'until Retry', () async {
      repository.apply(two);
      await pump();
      engine.noteResult = le.EngineResult.notRunning;
      repository.notes.press('b', [60]);
      expect(repository.state.audioFailed, {'b'});
      engine.noteResult = le.EngineResult.capacity;
      repository.notes.press('b', [60, 64]);
      expect(repository.state.audioFailed, {'b'});
      engine.noteResult = null;
      repository.notes.press('b', [60]);
      expect(repository.state.audioFailed, isEmpty);

      engine.noteResult = le.EngineResult.noInstrument;
      repository.notes.press('b', [62]);
      expect(repository.state.audioFailed, {'b'});
      repository
        ..retryAudio('nope')
        ..retryAudio('b');
      expect(repository.state.audioFailed, isEmpty);

      // A note the engine calls invalid is the caller's, not the audio's.
      engine.noteResult = le.EngineResult.invalid;
      repository.notes.press('b', [60]);
      expect(repository.state.audioFailed, isEmpty);

      // A removed instrument's failure goes with it.
      engine.noteResult = le.EngineResult.capacity;
      repository.notes.press('b', [60]);
      repository.apply(
        InstrumentsWorkingCopy(instruments: [two.instruments.first]),
      );
      expect(repository.state.audioFailed, isEmpty);
    });

    test('an unavailable sound is never an audio failure', () async {
      repository.apply(
        const InstrumentsWorkingCopy(
          instruments: [
            Instrument(
              id: 'gone',
              slot: 2,
              name: 'Gone',
              sound: PatchSound(id: 'no such sound', params: [0, 0, 0]),
            ),
          ],
        ),
      );
      await pump();
      engine.noteResult = le.EngineResult.noInstrument;
      repository.notes.press('gone', [60]);
      expect(repository.state.audioFailed, isEmpty);
    });

    test('says which instruments a sustain contributor holds', () async {
      repository.apply(two);
      await pump();
      repository.notes.holdSustain('pedal', 'a');
      expect(repository.state.sustained, {'a'});
      repository.notes.letGo('pedal');
      expect(repository.state.sustained, isEmpty);
    });

    test("reports a sustain the engine holds from a device's CC64", () async {
      repository.apply(two);
      await pump();
      final b = repository.workingCopy.byId('b')!;
      // the engine's own contributor: a CC64 from b's MIDI device
      engine.instrumentSustain(slot: b.slot, origin: 0x8000, on: true);
      await pump();
      expect(repository.state.sustained, {'b'});
      engine.instrumentSustain(slot: b.slot, origin: 0x8000, on: false);
      await pump();
      expect(repository.state.sustained, isEmpty);
    });
  });

  test("reads a sound's defaults from the engine's catalogue", () {
    expect(
      repository.soundDefaults('pad'),
      engine.synthCatalogue().byId('pad')!.defaults,
    );
    expect(repository.soundDefaults('no such sound'), isNull);
  });

  test('sends nothing before the engine is configured', () async {
    final fresh = MockAudioEngine();
    final stream = StreamController<EngineSnapshot>();
    final repo = InstrumentRepository(
      engine: fresh,
      snapshots: stream.stream,
      midiCaptures: captures,
    )..apply(two);
    plug('kb');
    stream.add(fresh.snapshot());
    await Future<void>.delayed(Duration.zero);
    expect(fresh.instrumentCalls, ['synthCatalogue']);
    await repo.dispose();
    await stream.close();
  });

  test('the first epoch sends every slot, parameter and the table', () async {
    plug('kb');
    repository.apply(two);
    expect(patches(), everyElement(-1)); // no epoch seen yet
    await pump();
    expect(patches(), [pad, -1, -1, keys, -1, -1, -1, -1]);
    expect(engine.simulatedParams(0), [42, 60, 72]);
    expect(engine.simulatedParams(3), [10, 20, 30]);
    expect(
      engine.simulatedRoutes[0],
      const InstrumentRoute(midiEnabled: true, channel: 1),
    );
    // A snapshot that changes nothing sends nothing.
    final calls = engine.instrumentCalls.length;
    await pump();
    expect(engine.instrumentCalls, hasLength(calls));
  });

  test(
    'a reset epoch replays every slot and the table, and ends previews',
    () async {
      plug('kb');
      repository.apply(two);
      await pump();
      repository
        ..listen('a', patch('lead'))
        ..setParamDraft('b', 0, 99);
      expect(patches()[0], lead);
      engine
        ..stop()
        ..start(engine.defaultConfig); // configure: a new synth epoch
      expect(patches(), everyElement(-1));
      await pump();
      expect(patches(), [pad, -1, -1, keys, -1, -1, -1, -1]);
      expect(engine.simulatedParams(3), [10, 20, 30]);
      expect(engine.simulatedRoutes[0].midiEnabled, isTrue);
      expect(repository.state.auditions, isEmpty);
      expect(repository.state.drafts, isEmpty);
    },
  );

  test(
    'a sound this build lacks loads as unavailable and keeps the rest',
    () async {
      final rolledBack = two.replace(
        two
            .byId('a')!
            .copyWith(
              sound: PatchSound(id: 'theremin', params: two.byId('a')!.params),
            ),
      );
      plug('kb');
      repository.apply(rolledBack);
      await pump();
      expect(repository.state.unavailable, {'a'});
      expect(patches()[0], -1);
      expect(repository.workingCopy.byId('a')!.midi.enabled, isTrue);
      expect(engine.simulatedRoutes[0].midiEnabled, isTrue);
      expect(repository.listen('a', patch('theremin')), EngineResult.invalid);
    },
  );

  group('a new instrument audition', () {
    test('plays in the first free slot and is never written', () async {
      repository.apply(two);
      await pump();
      expect(repository.auditionNew(patch('lead')), 1);
      expect(repository.newAuditionSlot, 1);
      expect(patches(), [pad, lead, -1, keys, -1, -1, -1, -1]);
      expect(engine.simulatedParams(1), [72, 2, 25]);
      expect(repository.workingCopy, two);
      final token = repository.notes.press(InstrumentRepository.newAuditionId, [
        60,
      ]);
      expect(token, isNotNull);
      expect(engine.snapshot().instruments.voices[1], 1);
      repository.notes.release(token!);
      // Another pick replaces the sound in the same slot.
      expect(repository.auditionNew(patch('keys')), 1);
      expect(patches()[1], keys);
      repository.discardNewAudition();
      expect(repository.newAuditionSlot, isNull);
      expect(patches()[1], -1);
      expect(
        repository.notes.press(InstrumentRepository.newAuditionId, [60]),
        isNull,
      );
      repository.discardNewAudition(); // nothing to discard
    });

    test('refuses an unknown sound and a full set', () async {
      expect(repository.auditionNew(patch('theremin')), isNull);
      repository.apply(
        InstrumentsWorkingCopy(
          instruments: [
            for (var slot = 0; slot < kMaxInstruments; slot++)
              Instrument(
                id: 'i$slot',
                slot: slot,
                name: 'I$slot',
                sound: const PatchSound(id: 'pad', params: [42, 60, 72]),
              ),
          ],
        ),
      );
      expect(repository.auditionNew(patch('lead')), isNull);
    });

    test('ends when a definition takes its slot', () async {
      await pump();
      expect(repository.auditionNew(patch('lead')), 0);
      repository.apply(
        const InstrumentsWorkingCopy(
          instruments: [
            Instrument(
              id: 'a',
              slot: 0,
              name: 'Pad',
              sound: PatchSound(id: 'pad', params: [42, 60, 72]),
            ),
          ],
        ),
      );
      expect(repository.newAuditionSlot, isNull);
      expect(patches()[0], pad);
    });
  });

  test('Listen previews a sound, Cancel sends the saved one back', () async {
    repository.apply(two);
    await pump();
    expect(repository.listen('a', patch('lead')), EngineResult.ok);
    expect(patches()[0], lead);
    expect(engine.simulatedParams(0), [72, 2, 25]); // the lead's defaults
    expect(repository.state.auditions, {'a': patch('lead')});
    expect(repository.workingCopy, two);
    repository.cancelAudition('a');
    expect(patches()[0], pad);
    expect(engine.simulatedParams(0), [42, 60, 72]);
    expect(repository.listen('zz', patch('lead')), EngineResult.invalid);
  });

  test(
    'writing the auditioned sound commits it and ends the audition',
    () async {
      repository.apply(two);
      await pump();
      repository.listen('a', patch('lead'));
      final chosen = two.replace(
        two
            .byId('a')!
            .copyWith(
              sound: const PatchSound(id: 'lead', params: [72, 2, 25]),
            ),
      );
      expect(repository.apply(chosen), EngineResult.ok);
      expect(repository.state.auditions, isEmpty);
      expect(patches()[0], lead);
    },
  );

  test('a parameter draft is audible but not written', () async {
    repository.apply(two);
    await pump();
    expect(repository.setParamDraft('a', 1, 5), EngineResult.ok);
    expect(engine.simulatedParams(0), [42, 5, 72]);
    expect(repository.workingCopy.byId('a')!.params, [42, 60, 72]);
    // An unrelated write keeps the draft.
    repository.apply(two.replace(two.byId('b')!.copyWith(name: 'Ivories')));
    expect(repository.state.drafts['a'], [42, 5, 72]);
    expect(engine.simulatedParams(0), [42, 5, 72]);
    repository.discardDraft('a');
    expect(engine.simulatedParams(0), [42, 60, 72]);
    expect(repository.setParamDraft('a', 3, 5), EngineResult.invalid);
    expect(repository.setParamDraft('a', 0, 101), EngineResult.invalid);
    expect(repository.setParamDraft('zz', 0, 1), EngineResult.invalid);
  });

  test('a parameter a controller moves leaves the audition and the rest of '
      'the draft alone', () async {
    repository.apply(two);
    await pump();
    InstrumentsWorkingCopy at(List<double> params) =>
        repository.workingCopy.replace(
          two
              .byId('a')!
              .copyWith(
                sound: PatchSound(id: 'pad', params: params),
              ),
        );
    repository.setParamDraft('a', 1, 5);
    expect(repository.applyParams(at([42, 60, 10])), EngineResult.ok);
    expect(repository.workingCopy.byId('a')!.params, [42, 60, 10]);
    expect(repository.state.drafts['a'], [42, 5, 10]);
    expect(engine.simulatedParams(0), [42, 5, 10]);
    repository.discardDraft('a');
    expect(engine.simulatedParams(0), [42, 60, 10]);

    repository.listen('a', const PatchSound(id: 'lead', params: [72, 2, 25]));
    expect(repository.applyParams(at([42, 60, 20])), EngineResult.ok);
    expect(patches()[0], lead);
    repository.cancelAudition('a');
    expect(engine.simulatedParams(0), [42, 60, 20]);

    expect(repository.applyParams(at([42, 60, 101])), EngineResult.invalid);
    expect(engine.simulatedParams(0), [42, 60, 20]);
  });

  test('a refused patch change is retried until accepted', () async {
    engine.refusePatches = 3;
    repository.apply(two);
    await pump(); // slots 0..2 refused
    expect(patches()[0], -1);
    await pump();
    expect(patches(), [pad, -1, -1, keys, -1, -1, -1, -1]);
  });

  test(
    'a table the engine has not taken yet is retried, latest wins',
    () async {
      repository.apply(two);
      await pump();
      engine.refuseRoutes = 2;
      plug('kb'); // refused
      final moved = two.replace(
        two
            .byId('a')!
            .copyWith(
              midi: const MidiNoteInput(
                enabled: true,
                deviceId: 'kb',
                channel: 5,
              ),
            ),
      );
      repository.apply(moved); // refused
      expect(engine.simulatedRoutes[0].midiEnabled, isFalse);
      await pump();
      expect(
        engine.simulatedRoutes[0],
        const InstrumentRoute(midiEnabled: true, channel: 5),
      );
    },
  );

  test('removing an instrument empties its slot', () async {
    repository.apply(two);
    await pump();
    repository.apply(two.remove('b', keepLabel: true));
    expect(patches()[3], -1);
  });

  test('refuses parameters out of range and changes nothing', () async {
    final bad = two.replace(
      two
          .byId('a')!
          .copyWith(
            sound: const PatchSound(id: 'pad', params: [1, 2, 300]),
          ),
    );
    expect(repository.apply(bad), EngineResult.invalid);
    expect(repository.workingCopy, const InstrumentsWorkingCopy());
  });

  test('projects voices and route problems by instrument', () async {
    final states = <InstrumentsState>[];
    repository.states.listen(states.add);
    final reversed = two
        .byId('a')!
        .copyWith(
          midi: const MidiNoteInput(
            enabled: true,
            deviceId: 'kb',
            low: 90,
            high: 10,
          ),
        );
    plug('kb');
    repository.apply(two.replace(reversed));
    await pump();
    engine.instrumentNoteOn(slot: 3, origin: 1, note: 60, velocity: 90);
    await pump();
    expect(repository.state.voices, {'a': 0, 'b': 1});
    expect(repository.state.problems, const [
      RouteProblem('a', RouteProblemKind.invalid),
    ]);
    expect(states.last, repository.state);
  });

  group('MIDI devices', () {
    MidiCaptureHandle handleOf(FakeMidiBindings bindings) =>
        MidiCaptureHandle(bindings.handle);
    int attaches() =>
        engine.instrumentCalls.where((c) => c == 'attachMidiInput').length;

    // Device A is the pedal controller, which no instrument plays from;
    // device B plays instrument a.
    final playsB = two.replace(
      two
          .byId('a')!
          .copyWith(
            midi: const MidiNoteInput(enabled: true, deviceId: 'B', channel: 1),
          ),
    );

    test('attaches only the device an instrument plays from, once', () async {
      final a = plug('A');
      final b = plug('B');
      repository.apply(playsB);
      await pump();

      expect(engine.simulatedAttached, {0: handleOf(b.bindings)});
      expect(
        engine.simulatedAttached.values,
        isNot(contains(handleOf(a.bindings))),
      );
      expect(
        engine.simulatedRoutes[0],
        const InstrumentRoute(midiEnabled: true, channel: 1),
      );
      expect(repository.state.disconnected, isEmpty);
      await pump();
      expect(attaches(), 1);
      // Each device was opened once: the instruments use B's own capture.
      expect(a.bindings.calls.where((c) => c == 'open'), hasLength(1));
      expect(b.bindings.calls.where((c) => c == 'open'), hasLength(1));
    });

    test('nothing is attached before the first epoch', () async {
      final fresh = MockAudioEngine();
      final stream = StreamController<EngineSnapshot>();
      final repo = InstrumentRepository(
        engine: fresh,
        snapshots: stream.stream,
        midiCaptures: captures,
      )..apply(playsB);
      final b = plug('B');
      stream.add(fresh.snapshot());
      await Future<void>.delayed(Duration.zero);
      expect(fresh.simulatedAttached, isEmpty);
      // B is open, so its instrument is not disconnected, engine or not.
      expect(repo.state.disconnected, isEmpty);
      b.client.close();
      expect(repo.state.disconnected, {'a'});
      await repo.dispose();
      await stream.close();
    });

    test('unplugging B detaches only its port and shows the instrument '
        'disconnected; B back attaches again with a new generation', () async {
      final a = plug('A');
      final b = plug('B');
      final keysOnA = playsB.replace(
        playsB
            .byId('b')!
            .copyWith(midi: const MidiNoteInput(enabled: true, deviceId: 'A')),
      );
      repository.apply(keysOnA);
      await pump();
      expect(engine.simulatedAttached, {
        0: handleOf(b.bindings),
        1: handleOf(a.bindings),
      });
      final before = captures.byDevice['B']!.generation;

      b.client.close(); // the hotplug poll found B gone
      expect(engine.simulatedAttached, {1: handleOf(a.bindings)});
      expect(engine.simulatedRoutes[0].midiEnabled, isFalse);
      expect(engine.simulatedRoutes[3].port, 1);
      expect(repository.state.disconnected, {'a'});

      b.client.open('B', (_, _, _, _) {}); // B is back
      expect(captures.byDevice['B']!.generation, greaterThan(before));
      expect(engine.simulatedAttached, {
        0: handleOf(b.bindings),
        1: handleOf(a.bindings),
      });
      expect(
        engine.simulatedRoutes[0],
        const InstrumentRoute(midiEnabled: true, channel: 1),
      );
      expect(repository.state.disconnected, isEmpty);
    });

    test("a port the engine's table still routes is not given to another "
        'device', () async {
      final a = plug('A');
      final c = plug('C');
      final xOnA = two.replace(
        two
            .byId('a')!
            .copyWith(midi: const MidiNoteInput(enabled: true, deviceId: 'A')),
      );
      repository.apply(xOnA);
      await pump();
      expect(engine.simulatedAttached, {0: handleOf(a.bindings)});

      // Instrument a leaves A and instrument b plays from C, in one write,
      // while the engine has not taken the next table yet.
      final yOnC = xOnA
          .replace(
            xOnA.byId('a')!.copyWith(midi: const MidiNoteInput(deviceId: 'A')),
          )
          .replace(
            xOnA
                .byId('b')!
                .copyWith(
                  midi: const MidiNoteInput(enabled: true, deviceId: 'C'),
                ),
          );
      // C never shares a port with a route other than b's.
      void cPlaysOnlyB() {
        final port = engine.simulatedAttached.entries
            .where((e) => e.value == handleOf(c.bindings))
            .map((e) => e.key)
            .single;
        final routes = engine.simulatedRoutes;
        for (var slot = 0; slot < routes.length; slot++) {
          if (slot == 3 || !routes[slot].midiEnabled) continue;
          expect(routes[slot].port, isNot(port), reason: 'slot $slot');
        }
      }

      engine.refuseRoutes = 1;
      repository.apply(yOnC);
      expect(engine.simulatedRoutes[0].midiEnabled, isTrue); // still a on 0
      cPlaysOnlyB();
      expect(engine.simulatedAttached, {1: handleOf(c.bindings)});
      await pump();
      cPlaysOnlyB();
      expect(engine.simulatedRoutes[0].midiEnabled, isFalse);
      expect(
        engine.simulatedRoutes[3],
        const InstrumentRoute(midiEnabled: true, port: 1),
      );
    });

    test('an open device left without a port is reported until it gets '
        'one', () async {
      final devices = [for (var k = 0; k < kMaxInstruments; k++) plug('d$k')];
      repository.apply(
        InstrumentsWorkingCopy(
          instruments: [
            for (var k = 0; k < kMaxInstruments; k++)
              Instrument(
                id: 'i$k',
                slot: k,
                name: 'I$k',
                sound: const PatchSound(id: 'pad', params: [42, 60, 72]),
                midi: MidiNoteInput(enabled: true, deviceId: 'd$k'),
              ),
          ],
        ),
      );
      await pump();
      expect(engine.simulatedAttached, hasLength(kMaxMidiPorts));
      expect(repository.state.problems, isEmpty);

      // d0 is replugged while the engine still plays the table that routes
      // its old port, and every other port is held.
      engine.refuseRoutes = 2;
      devices[0].client
        ..close()
        ..open('d0', (_, _, _, _) {});
      expect(engine.simulatedAttached.containsKey(0), isFalse);
      expect(repository.state.problems, const [
        RouteProblem('i0', RouteProblemKind.noPort),
      ]);
      expect(repository.state.disconnected, isEmpty);

      await pump(); // the engine takes the table without port 0
      await pump(); // so port 0 is free again
      expect(engine.simulatedAttached[0], handleOf(devices[0].bindings));
      expect(repository.state.problems, isEmpty);
      expect(engine.simulatedRoutes[0].midiEnabled, isTrue);
    });

    test('a device no instrument plays from any more is detached', () async {
      plug('B');
      repository.apply(playsB);
      await pump();
      expect(engine.simulatedAttached.keys, [0]);
      repository.apply(
        playsB.replace(
          playsB.byId('a')!.copyWith(midi: const MidiNoteInput(deviceId: 'B')),
        ),
      );
      expect(engine.simulatedAttached, isEmpty);
      expect(repository.state.disconnected, isEmpty);
    });

    test('a new synth epoch leaves the ports attached', () async {
      final b = plug('B');
      repository.apply(playsB);
      await pump();
      expect(attaches(), 1);
      engine
        ..stop()
        ..start(engine.defaultConfig);
      await pump();
      expect(attaches(), 1);
      expect(engine.simulatedAttached, {0: handleOf(b.bindings)});
      expect(engine.simulatedRoutes[0].port, 0);
    });

    test('a kept device holds a port while it is away and with no instrument '
        'on it, and shares it with one', () async {
      final b = plug('B');
      repository
        ..apply(two)
        ..keepMidiInputs({'gone', 'B'});
      await pump();
      final port = repository.midiPortOf('B')!;
      expect(repository.midiPortOf('gone'), isNotNull);
      expect(repository.midiPortOf('gone'), isNot(port));
      expect(engine.simulatedAttached, {port: handleOf(b.bindings)});

      repository.apply(playsB);
      expect(attaches(), 1);
      expect(engine.simulatedRoutes[0].port, port);

      b.client.close();
      expect(engine.simulatedAttached, isEmpty);
      expect(repository.midiPortOf('B'), port);
      b.client.open('B', (_, _, _, _) {});
      expect(engine.simulatedAttached, {port: handleOf(b.bindings)});

      repository.keepMidiInputs(const {});
      expect(repository.midiPortOf('gone'), isNull);
      expect(engine.simulatedAttached, {port: handleOf(b.bindings)});
      expect(attaches(), 2);
    });

    test('dispose detaches what it attached', () async {
      plug('B');
      repository.apply(playsB);
      await pump();
      await repository.dispose();
      expect(engine.simulatedAttached, isEmpty);
      // tearDown disposes again.
      repository = InstrumentRepository(
        engine: engine,
        snapshots: const Stream.empty(),
        midiCaptures: captures,
      );
    });
  });

  group('the voice limit and overload', () {
    void late(int periods) => engine.nextCallbackTelemetry = CallbackTelemetry(
      session: CallbackWindowStats(latePeriods: periods),
    );

    test('every epoch sends the default limit', () async {
      final stream = StreamController<EngineSnapshot>();
      final custom = InstrumentRepository(
        engine: engine,
        snapshots: stream.stream,
        midiCaptures: captures,
        defaultVoiceLimit: 24,
      );
      expect(custom.state.voiceLimit, 24);
      Future<void> tickCustom() async {
        stream.add(engine.snapshot());
        await Future<void>.delayed(Duration.zero);
      }

      await tickCustom();
      expect(engine.snapshot().instruments.voiceLimit, 24);
      engine
        ..stop()
        ..start(engine.defaultConfig); // the engine is back at 32
      await tickCustom();
      expect(engine.snapshot().instruments.voiceLimit, 24);
      await custom.dispose();
      await stream.close();
    });

    test('late periods while nothing sounds are not counted', () async {
      repository.apply(two);
      await pump();
      engine.instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90);
      await pump(); // the baseline, 0 late
      engine.instrumentRelease(1);
      await pump(); // silent
      late(4);
      await pump(); // still silent: no reduction
      engine.instrumentNoteOn(slot: 0, origin: 2, note: 60, velocity: 90);
      await pump(); // a fresh baseline at 4
      expect(repository.state.voiceLimit, 32);
    });

    test(
      'a late period while sounding lowers the limit by a quarter',
      () async {
        final reductions = <int>[];
        repository.polyphonyReductions.listen(reductions.add);
        repository.apply(two);
        await pump();
        late(5); // late periods while nothing sounds do not count
        await pump();
        engine.instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90);
        await pump(); // the baseline
        expect(repository.state.voiceLimit, 32);
        late(6);
        await pump();
        expect(repository.state.voiceLimit, 24);
        expect(repository.state.voiceLimitReduced, isTrue);
        expect(engine.snapshot().instruments.voiceLimit, 24);
        for (var n = 7; n < 14; n++) {
          late(n);
          await pump();
        }
        expect(reductions, [24, 18, 13, 9, 8]);
        expect(
          repository.state.voiceLimit,
          InstrumentRepository.minimumVoiceLimit,
        );
        repository.restoreVoiceLimit();
        expect(repository.state.voiceLimit, 32);
        expect(repository.state.voiceLimitReduced, isFalse);
        expect(engine.snapshot().instruments.voiceLimit, 32);
      },
    );

    test('an epoch returns the limit to its default', () async {
      repository.apply(two);
      await pump();
      engine.instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90);
      await pump();
      late(1);
      await pump();
      expect(repository.state.voiceLimit, 24);
      engine
        ..stop()
        ..start(engine.defaultConfig);
      await pump();
      expect(repository.state.voiceLimit, 32);
      expect(repository.state.voiceLimitReduced, isFalse);
    });

    test('an epoch drops held notes and latches', () async {
      repository.apply(two);
      await pump();
      repository.notes.holdNotes('pad', 'a', const [60]);
      engine
        ..stop()
        ..start(engine.defaultConfig);
      await pump();
      expect(repository.notes.isHeld('pad'), isFalse);
    });

    test('Cut all sound and a removed instrument end their holds', () async {
      repository.apply(two);
      await pump();
      var changes = 0;
      final sub = repository.holdChanges.listen((_) => changes++);
      repository.notes
        ..holdNotes('pad', 'a', const [60])
        ..holdSustain('pedal', 'b');
      await pump();
      expect(changes, 2);
      repository.apply(
        InstrumentsWorkingCopy(
          instruments: [
            for (final i in two.instruments)
              if (i.id != 'a') i,
          ],
        ),
      );
      expect(repository.notes.isHeld('pad'), isFalse);
      expect(repository.notes.isHeld('pedal'), isTrue);
      engine.cutSound();
      await pump();
      expect(repository.notes.isHeld('pedal'), isFalse);
      expect(changes, 4);
      await sub.cancel();
    });

    test('an owed release is retried on the next snapshot', () async {
      final refusing = _FullReleaseLane()
        ..start(MockAudioEngine().defaultConfig);
      final stream = StreamController<EngineSnapshot>();
      final repo = InstrumentRepository(
        engine: refusing,
        snapshots: stream.stream,
        midiCaptures: captures,
      )..apply(two);
      stream.add(refusing.snapshot());
      await Future<void>.delayed(Duration.zero);
      final token = repo.notes.press('a', const [60])!;
      refusing.refuse = 1;
      repo.notes.release(token);
      expect(repo.notes.owedReleases, 1);
      stream.add(refusing.snapshot());
      await Future<void>.delayed(Duration.zero);
      expect(repo.notes.owedReleases, 0);
      expect(refusing.snapshot().instruments.voices[0], 0);
      await repo.dispose();
      await stream.close();
    });
  });
}

class _FullReleaseLane extends MockAudioEngine {
  int refuse = 0;

  @override
  le.EngineResult instrumentRelease(int origin) {
    if (refuse > 0) {
      refuse--;
      return le.EngineResult.capacity;
    }
    return super.instrumentRelease(origin);
  }
}
