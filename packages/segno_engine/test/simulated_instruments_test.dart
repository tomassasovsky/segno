import 'dart:ffi';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';
import 'package:segno_engine/src/simulated_instruments.dart'
    show referenceSynthCatalogue;

/// The mock engine's instrument model ([SimulatedInstruments]), which the
/// test fakes share.
void main() {
  late MockAudioEngine engine;

  const pad = 6;
  const drums = 14;

  setUp(() {
    engine = MockAudioEngine()..start(MockAudioEngine().defaultConfig);
  });

  List<int> voices() => engine.snapshot().instruments.voices;

  test('refuses instrument calls until the engine is configured', () {
    final fresh = MockAudioEngine();
    expect(fresh.setInstrument(slot: 0, patch: pad), EngineResult.notRunning);
    expect(fresh.setNotesRoom(1250), EngineResult.notRunning);
    expect(fresh.setInstrumentRoutes(const []), EngineResult.notRunning);
    // Attaching does not need a configured engine.
    expect(
      fresh.attachMidiInput(
        MidiCaptureHandle(Pointer.fromAddress(0x10)),
        port: 0,
      ),
      EngineResult.ok,
    );
  });

  test('returns the catalogue and refuses unknown patches and bad slots', () {
    expect(engine.synthCatalogue(), referenceSynthCatalogue);
    expect(engine.setInstrument(slot: 0, patch: 19), EngineResult.unknownPatch);
    expect(engine.setInstrument(slot: 8, patch: pad), EngineResult.invalid);
    expect(
      engine.setInstrument(slot: 0, patch: pad, params: const [1, 2]),
      EngineResult.invalid,
    );
    expect(
      engine.setInstrumentParam(slot: 0, param: 0, value: 50),
      EngineResult.noInstrument,
    );
  });

  test('a slot takes the patch defaults or the given params', () {
    engine
      ..setInstrument(slot: 0, patch: pad)
      ..setInstrument(slot: 1, patch: pad, params: const [10, 200, -5]);
    expect(engine.simulatedParams(0), [42, 60, 72]);
    expect(engine.simulatedParams(1), [10, 100, 0]);
    expect(
      engine.setInstrumentParam(slot: 1, param: 2, value: 33),
      EngineResult.ok,
    );
    expect(engine.simulatedParams(1), [10, 100, 33]);
    expect(engine.snapshot().instruments.patches.take(2), [pad, pad]);
  });

  test('notes sound until released by origin, on every slot', () {
    engine
      ..setInstrument(slot: 0, patch: pad)
      ..setInstrument(slot: 1, patch: pad);
    expect(
      engine.instrumentNoteOn(slot: 3, origin: 1, note: 60, velocity: 90),
      EngineResult.noInstrument,
    );
    engine
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90)
      ..instrumentNoteOn(slot: 1, origin: 1, note: 64, velocity: 90)
      ..instrumentNoteOn(slot: 1, origin: 2, note: 67, velocity: 90);
    expect(voices().take(2), [1, 2]);
    engine.instrumentRelease(1);
    expect(voices().take(2), [0, 1]);
    // One origin, one sounding note: a new strike replaces it, whatever its
    // note, on that slot only.
    engine
      ..instrumentNoteOn(slot: 1, origin: 2, note: 67, velocity: 90)
      ..instrumentNoteOn(slot: 1, origin: 2, note: 72, velocity: 90);
    expect(voices()[1], 1);
    expect(engine.simulatedVoices.last.note, 72);
    expect(
      engine.instrumentNoteOn(slot: 0, origin: 1, note: 128, velocity: 9),
      EngineResult.invalid,
    );
    expect(
      engine.instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 0),
      EngineResult.invalid,
    );
  });

  test('a chord sounds whole for one origin and replaces its held voice', () {
    engine
      ..setInstrument(slot: 0, patch: pad)
      ..instrumentNoteOn(slot: 0, origin: 5, note: 48, velocity: 90);
    expect(
      engine.instrumentChordOn(
        slot: 0,
        origin: 5,
        notes: const [60, 64, 67],
        velocity: 90,
      ),
      EngineResult.ok,
    );
    expect(engine.simulatedVoices.map((v) => v.note), [60, 64, 67]);
    engine.instrumentRelease(5);
    expect(voices()[0], 0);
    expect(
      engine.instrumentChordOn(
        slot: 0,
        origin: 5,
        notes: const [],
        velocity: 9,
      ),
      EngineResult.invalid,
    );
    expect(
      engine.instrumentChordOn(
        slot: 0,
        origin: 5,
        notes: List.filled(kMaxChordNotes + 1, 60),
        velocity: 9,
      ),
      EngineResult.invalid,
    );
    expect(
      engine.instrumentChordOn(
        slot: 4,
        origin: 5,
        notes: const [60],
        velocity: 9,
      ),
      EngineResult.noInstrument,
    );
  });

  test('a re-strike under sustain stays a distinct voice', () {
    engine
      ..setInstrument(slot: 0, patch: pad)
      ..instrumentSustain(slot: 0, origin: 100, on: true)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90)
      ..instrumentRelease(1)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90);
    expect(voices()[0], 2);
  });

  test('a kit plays only its GM notes', () {
    engine
      ..setInstrument(slot: 0, patch: drums)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 37, velocity: 90)
      ..instrumentNoteOn(slot: 0, origin: 2, note: 38, velocity: 90);
    expect(voices()[0], 1);
  });

  test('sustain holds released notes until every contributor lets go', () {
    engine
      ..setInstrument(slot: 0, patch: pad)
      ..instrumentSustain(slot: 0, origin: 100, on: true)
      ..instrumentSustain(slot: 0, origin: 101, on: true)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90)
      ..instrumentRelease(1);
    expect(voices()[0], 1);
    expect(engine.simulatedVoices.single.sustained, isTrue);
    expect(engine.snapshot().instruments.sustained(0), isTrue);
    engine.instrumentSustain(slot: 0, origin: 100, on: false);
    expect(voices()[0], 1);
    engine.instrumentSustain(slot: 0, origin: 101, on: false);
    expect(voices()[0], 0);
    expect(engine.snapshot().instruments.sustainMask, 0);
  });

  test('the drum sampler ignores the sustain pedal', () {
    engine.setInstrumentDevice(
      slot: 0,
      device: InstrumentDevice.impulse,
      values: List<double>.filled(InstrumentDevice.impulse.params, 0),
    );
    expect(
      engine.instrumentSustain(slot: 0, origin: 100, on: true),
      EngineResult.ok,
    );
    expect(engine.simulatedSustain(0), isEmpty);
    expect(engine.snapshot().instruments.sustainMask, 0);
  });

  test('a seventeenth contributor is refused and counted', () {
    engine.setInstrument(slot: 0, patch: pad);
    for (var o = 0; o < 17; o++) {
      engine.instrumentSustain(slot: 0, origin: o, on: true);
    }
    expect(engine.simulatedSustain(0), hasLength(16));
    expect(engine.snapshot().instruments.sustainRefused, 1);
  });

  test('drums ignore sustain', () {
    engine
      ..setInstrument(slot: 0, patch: drums)
      ..instrumentSustain(slot: 0, origin: 100, on: true)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 36, velocity: 90)
      ..instrumentRelease(1);
    expect(engine.simulatedSustain(0), isEmpty);
    expect(engine.snapshot().instruments.sustainMask, 0);
    expect(voices()[0], 0);
    expect(
      engine.instrumentSustain(slot: 1, origin: 1, on: true),
      EngineResult.noInstrument,
    );
  });

  test('takes effects as the engine does', () {
    final mixer = InstrumentEffectValues(
      InstrumentEffect.mixer,
      engine.instrumentEffectDefaults(InstrumentEffect.mixer),
    );
    const quiet = InstrumentEffectValues(InstrumentEffect.mixer, [1, 0.5, 0]);
    const short = InstrumentEffectValues(InstrumentEffect.mixer, [1]);
    expect(
      engine.setInstrumentEffects(slot: 0, effects: [mixer, mixer]),
      EngineResult.ok,
    );
    expect(
      engine.setInstrumentEffectParams(slot: 0, index: 1, values: quiet),
      EngineResult.ok,
    );
    expect(engine.simulatedEffects(0), [mixer, quiet]);
    for (final (slot, index, values) in [
      (0, 2, quiet),
      (0, -1, quiet),
      (0, 0, short),
      (-1, 0, quiet),
    ]) {
      expect(
        engine.setInstrumentEffectParams(
          slot: slot,
          index: index,
          values: values,
        ),
        EngineResult.invalid,
      );
    }
    expect(
      engine.setInstrumentEffects(slot: 0, effects: const [short]),
      EngineResult.invalid,
    );
    expect(
      engine.setInstrumentEffects(
        slot: 0,
        effects: List.filled(kInstrumentEffectsMax + 1, quiet),
      ),
      EngineResult.invalid,
    );
    expect(engine.simulatedEffects(0), [mixer, quiet]);
  });

  test('a slot plays a device in place of a patch, and back', () {
    final drift = List<double>.filled(InstrumentDevice.drift.params, 0.5);
    expect(
      engine.setInstrumentDevice(
        slot: 0,
        device: InstrumentDevice.drift,
        values: const [1, 2],
      ),
      EngineResult.invalid,
    );
    expect(
      engine.setInstrumentDeviceParam(slot: 0, param: 0, value: 1),
      EngineResult.noInstrument,
    );
    engine
      ..setInstrument(slot: 0, patch: pad)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 100);
    expect(
      engine.setInstrumentDevice(
        slot: 0,
        device: InstrumentDevice.drift,
        values: drift,
      ),
      EngineResult.ok,
    );
    // The patch's voice ends; the device plays notes.
    expect(voices()[0], 0);
    expect(engine.snapshot().instruments.patches[0], -1);
    expect(engine.simulatedDevice(0), InstrumentDevice.drift);
    expect(engine.simulatedParams(0), isEmpty);
    expect(
      engine.setInstrumentParam(slot: 0, param: 0, value: 1),
      EngineResult.noInstrument,
    );
    expect(
      engine.instrumentNoteOn(slot: 0, origin: 2, note: 60, velocity: 100),
      EngineResult.ok,
    );
    expect(voices()[0], 1);
    expect(
      engine.setInstrumentDeviceParam(slot: 0, param: 3, value: 0.25),
      EngineResult.ok,
    );
    expect(engine.simulatedDeviceValues(0)[3], 0.25);
    // Every parameter at once: the voice sounds on.
    expect(
      engine.setInstrumentDeviceParams(
        slot: 0,
        device: InstrumentDevice.drift,
        values: drift,
      ),
      EngineResult.ok,
    );
    expect(engine.simulatedDeviceValues(0), drift);
    expect(voices()[0], 1);
    expect(
      engine.setInstrumentDeviceParams(
        slot: 0,
        device: InstrumentDevice.drift,
        values: const [1],
      ),
      EngineResult.invalid,
    );
    expect(
      engine.setInstrumentDeviceParam(
        slot: 0,
        param: InstrumentDevice.drift.params,
        value: 0,
      ),
      EngineResult.invalid,
    );
    // A patch ends the device.
    engine.setInstrument(slot: 0, patch: pad);
    expect(engine.simulatedDevice(0), isNull);
    expect(engine.simulatedDeviceValues(0), isEmpty);
    expect(voices()[0], 0);
  });

  test('a slot keeps the sample zones it was handed, and refuses bad ones', () {
    final zone = InstrumentSampleZone(
      settings: sampleZoneSettings(4),
      int16: Int16List.fromList([1, 2, 3, 4]),
      channels: 1,
      sampleRate: 44100,
      markers: const [0, 2, 2, 4],
    );
    expect(engine.simulatedSampleZones(0), isEmpty);
    expect(
      engine.setInstrumentSamples(slot: 0, zones: [zone, zone]),
      EngineResult.ok,
    );
    expect(engine.simulatedSampleZones(0), [zone, zone]);
    expect(zone.frames, 4);
    expect(engine.instrumentCalls.last, 'setInstrumentSamples');
    expect(
      engine.setInstrumentSamples(slot: kMaxInstruments, zones: [zone]),
      EngineResult.invalid,
    );
    for (final bad in [
      InstrumentSampleZone(
        settings: sampleZoneSettings(4),
        channels: 1,
        sampleRate: 44100,
      ),
      InstrumentSampleZone(
        settings: sampleZoneSettings(4),
        int16: Int16List(4),
        float32: Float32List(4),
        channels: 1,
        sampleRate: 44100,
      ),
      InstrumentSampleZone(
        settings: sampleZoneSettings(4),
        float32: Float32List(3),
        channels: 2,
        sampleRate: 44100,
      ),
      InstrumentSampleZone(
        settings: sampleZoneSettings(4),
        float32: Float32List(4),
        channels: 3,
        sampleRate: 44100,
      ),
      InstrumentSampleZone(
        settings: const [0],
        float32: Float32List(4),
        channels: 1,
        sampleRate: 44100,
      ),
      InstrumentSampleZone(
        settings: sampleZoneSettings(4)..[0] = double.nan,
        float32: Float32List(4),
        channels: 1,
        sampleRate: 44100,
      ),
      InstrumentSampleZone(
        settings: sampleZoneSettings(4),
        float32: Float32List(4),
        channels: 1,
        sampleRate: 0,
      ),
      InstrumentSampleZone(
        settings: sampleZoneSettings(4),
        float32: Float32List(4),
        channels: 1,
        sampleRate: 44100,
        markers: const [3, 1],
      ),
      InstrumentSampleZone(
        settings: sampleZoneSettings(4),
        float32: Float32List(4),
        channels: 1,
        sampleRate: 44100,
        markers: const [0, 5],
      ),
      InstrumentSampleZone(
        settings: sampleZoneSettings(4),
        float32: Float32List(4),
        channels: 1,
        sampleRate: 44100,
        markers: List.filled(kSamplerMarkersMax + 1, 0),
      ),
      for (final warp in const [
        InstrumentSampleWarp(
          mode: SampleWarpMode.beats,
          frames: [0],
          beats: [0],
        ),
        InstrumentSampleWarp(
          mode: SampleWarpMode.beats,
          frames: [0, 2, 3],
          beats: [0, 1],
        ),
        InstrumentSampleWarp(
          mode: SampleWarpMode.beats,
          frames: [2, 2],
          beats: [0, 1],
        ),
        InstrumentSampleWarp(
          mode: SampleWarpMode.beats,
          frames: [0, 2],
          beats: [0, double.infinity],
        ),
        InstrumentSampleWarp(
          mode: SampleWarpMode.beats,
          frames: [0, 2],
          beats: [0, 1],
          onsets: [0, 5],
        ),
      ])
        InstrumentSampleZone(
          settings: sampleZoneSettings(4),
          float32: Float32List(4),
          channels: 1,
          sampleRate: 44100,
          warp: warp,
        ),
    ]) {
      expect(bad.isValid, isFalse);
      expect(
        engine.setInstrumentSamples(slot: 0, zones: [bad]),
        EngineResult.invalid,
      );
    }
    expect(
      engine.setInstrumentSamples(
        slot: 0,
        zones: List.filled(kSamplerZonesMax + 1, zone),
      ),
      EngineResult.invalid,
    );
    expect(engine.simulatedSampleZones(0), [zone, zone]);
    expect(engine.setInstrumentSamples(slot: 0, zones: []), EngineResult.ok);
    expect(engine.simulatedSampleZones(0), isEmpty);
    expect(InstrumentDevice.sampler.params, 230);
  });

  test('a slot keeps the rack it was handed, and refuses a bad one', () {
    const octave = InstrumentNoteEffectValues(InstrumentNoteEffect.pitch, [
      12,
      0,
      127,
      0,
    ]);
    final drift = InstrumentRackChain(
      device: InstrumentDevice.drift,
      values: List.filled(InstrumentDevice.drift.params, 0),
    );
    InstrumentRackChain rack({
      List<double> values = const [],
      InstrumentPad? pad,
      InstrumentRange keys = const InstrumentRange(),
      InstrumentRange velocities = const InstrumentRange(),
      List<double> sends = const [],
      List<Float32List> wavetables = const [],
      List<InstrumentNoteEffectValues> noteEffects = const [],
      double? slide,
    }) => InstrumentRackChain(
      device: InstrumentDevice.rack,
      noteEffects: noteEffects,
      slide: slide,
      values: values,
      pad: pad,
      keys: keys,
      velocities: velocities,
      sends: sends,
      wavetables: wavetables,
    );
    final chains = [
      drift,
      rack(
        pad: const InstrumentPad(note: 36, plays: 60, choke: 1),
        sends: const [0.5],
        wavetables: [Float32List(0), Float32List(kWavetableFrame)],
        noteEffects: const [octave],
        slide: 0.5,
      ),
      const InstrumentRackChain.returning(sends: [0, 1]),
    ];
    EngineResult hand(List<InstrumentRackChain> chains, {int slot = 1}) =>
        engine.setInstrumentRack(slot: slot, chains: chains);
    expect(hand(chains), EngineResult.ok);
    expect(engine.instrumentCalls.last, 'setInstrumentRack');
    expect(engine.simulatedRack(1), chains);
    for (final bad in [
      const InstrumentRackChain(device: InstrumentDevice.drift),
      rack(values: const [1]),
      rack(pad: const InstrumentPad(note: 128, plays: 60)),
      rack(pad: const InstrumentPad(note: 36, plays: 60, choke: 17)),
      rack(keys: const InstrumentRange(low: 5)),
      rack(velocities: const InstrumentRange(high: 128)),
      rack(sends: const [5]),
      rack(sends: List.filled(kRackReturnsMax + 1, 0)),
      rack(wavetables: [Float32List(3)]),
      rack(
        noteEffects: const [
          InstrumentNoteEffectValues(InstrumentNoteEffect.pitch, [1]),
        ],
      ),
      rack(noteEffects: List.filled(kNoteEffectsMax + 1, octave)),
      rack(slide: 1.5),
      rack(slide: -0.5),
    ]) {
      expect(hand([bad]), EngineResult.invalid);
    }
    expect(hand(chains, slot: kMaxInstruments), EngineResult.invalid);
    expect(hand(List.filled(kRackChainsMax + 1, drift)), EngineResult.invalid);
    expect(engine.simulatedRack(1), chains);
    expect(hand(const []), EngineResult.ok);
    expect(engine.simulatedRack(1), isEmpty);
    expect(InstrumentDevice.rack.params, 0);
    expect(
      [for (final effect in InstrumentNoteEffect.values) effect.params],
      [8, 18, 4, 17, 5, 19, 9],
    );
    engine.stop();
  });

  test('a slot keeps the pad samples it was handed, and refuses bad ones', () {
    final sample = PadSample(
      pad: 2,
      start: 0,
      end: 3,
      channels: 2,
      sampleRate: 44100,
      int16: Int16List(8),
      markers: const [0, 2, 4],
    );
    expect(
      engine.setPadSamples(
        slot: 1,
        device: InstrumentDevice.impulse,
        samples: [sample],
      ),
      EngineResult.ok,
    );
    expect(engine.instrumentCalls.last, 'setPadSamples');
    expect(engine.simulatedPadSamples(1), [sample]);
    expect(sample.frames, 4);
    for (final bad in [
      PadSample(
        pad: -1,
        start: 0,
        end: 1,
        channels: 1,
        sampleRate: 44100,
        float32: Float32List(4),
      ),
      PadSample(
        pad: kPadsMax,
        start: 0,
        end: 1,
        channels: 1,
        sampleRate: 44100,
        float32: Float32List(4),
      ),
      PadSample(
        pad: 0,
        start: double.nan,
        end: 1,
        channels: 1,
        sampleRate: 44100,
        float32: Float32List(4),
      ),
      PadSample(
        pad: 0,
        start: 0,
        end: double.infinity,
        channels: 1,
        sampleRate: 44100,
        float32: Float32List(4),
      ),
      PadSample(
        pad: 0,
        start: 0,
        end: 1,
        channels: 1,
        sampleRate: 0,
        float32: Float32List(4),
      ),
      PadSample(
        pad: 0,
        start: 0,
        end: 1,
        channels: 1,
        sampleRate: 10000000,
        float32: Float32List(4),
      ),
      PadSample(
        pad: 0,
        start: 0,
        end: 1,
        channels: 3,
        sampleRate: 44100,
        float32: Float32List(6),
      ),
      PadSample(
        pad: 0,
        start: 0,
        end: 1,
        channels: 1,
        sampleRate: 44100,
        int16: Int16List(4),
        float32: Float32List(4),
      ),
      const PadSample(pad: 0, start: 0, end: 1, channels: 1, sampleRate: 44100),
      PadSample(
        pad: 0,
        start: 0,
        end: 1,
        channels: 1,
        sampleRate: 44100,
        float32: Float32List(4),
        markers: const [0, 5],
      ),
    ]) {
      expect(
        engine.setPadSamples(
          slot: 1,
          device: InstrumentDevice.impulse,
          samples: [bad],
        ),
        EngineResult.invalid,
      );
    }
    expect(
      engine.setPadSamples(
        slot: kMaxInstruments,
        device: InstrumentDevice.impulse,
        samples: [sample],
      ),
      EngineResult.invalid,
    );
    expect(
      engine.setPadSamples(
        slot: 1,
        device: InstrumentDevice.impulse,
        samples: List.filled(kPadsMax + 1, sample),
      ),
      EngineResult.invalid,
    );
    expect(
      engine.setPadSamples(
        slot: 1,
        device: InstrumentDevice.sampler,
        samples: [sample],
      ),
      EngineResult.invalid,
    );
    // Each device keeps its own.
    expect(
      engine.setPadSamples(
        slot: 1,
        device: InstrumentDevice.drumSampler,
        samples: [],
      ),
      EngineResult.ok,
    );
    expect(
      engine.simulatedPadSamples(1, device: InstrumentDevice.drumSampler),
      isEmpty,
    );
    expect(engine.simulatedPadSamples(1), [sample]);
    expect(
      engine.setPadSamples(
        slot: 1,
        device: InstrumentDevice.impulse,
        samples: [],
      ),
      EngineResult.ok,
    );
    expect(engine.simulatedPadSamples(1), isEmpty);
    expect(InstrumentDevice.impulse.params, 4 + kPadsMax * kImpulsePadFields);
  });

  test('a full pool takes the oldest voice, sustained ones first', () {
    engine
      ..setInstrument(slot: 0, patch: pad)
      ..instrumentNoteOn(slot: 0, origin: 9, note: 40, velocity: 90)
      ..instrumentSustain(slot: 0, origin: 100, on: true)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90)
      ..instrumentNoteOn(slot: 0, origin: 2, note: 62, velocity: 90)
      ..instrumentRelease(2);
    for (var k = 0; k < 29; k++) {
      engine.instrumentNoteOn(
        slot: 0,
        origin: 20 + k,
        note: 70 + k,
        velocity: 90,
      );
    }
    expect(engine.snapshot().instruments.voicesStolen, 0);
    engine
      ..instrumentNoteOn(slot: 0, origin: 3, note: 64, velocity: 90)
      ..instrumentNoteOn(slot: 0, origin: 4, note: 65, velocity: 90);
    final notes = engine.simulatedVoices.map((v) => v.note);
    expect(notes, hasLength(32));
    expect(notes, isNot(contains(62)), reason: 'only sustained: first');
    expect(notes, isNot(contains(40)), reason: 'then the oldest held');
    expect(notes, containsAll(<int>[60, 64, 65]));
    expect(engine.snapshot().instruments.voicesStolen, 2);
  });

  test('keeps the time the notes were given until a reconfigure', () {
    expect(engine.simulatedNotesRoom, 0);
    expect(engine.setNotesRoom(1250), EngineResult.ok);
    expect(engine.setNotesRoom(-1), EngineResult.invalid);
    expect(engine.simulatedNotesRoom, 1250);
    engine
      ..stop()
      ..start(engine.defaultConfig);
    expect(engine.simulatedNotesRoom, 0);
  });

  test('a patch change and a reset end the slot, a reconfigure everything', () {
    engine
      ..setInstrument(slot: 0, patch: pad)
      ..setInstrument(slot: 1, patch: pad)
      ..instrumentSustain(slot: 0, origin: 100, on: true)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90)
      ..instrumentNoteOn(slot: 1, origin: 2, note: 60, velocity: 90)
      // The same patch again: nothing ends.
      ..setInstrument(slot: 0, patch: pad);
    expect(voices().take(2), [1, 1]);
    engine.setInstrument(slot: 0, patch: 5);
    expect(voices().take(2), [0, 1]);
    expect(engine.simulatedSustain(0), isEmpty);
    engine.resetInstrument(1);
    expect(voices()[1], 0);
    final epoch = engine.snapshot().instruments.synthEpoch;
    engine
      ..instrumentNoteOn(slot: 1, origin: 2, note: 60, velocity: 90)
      ..setInstrumentRoutes(const [InstrumentRoute(midiEnabled: true)])
      ..stop()
      ..start(engine.defaultConfig);
    final after = engine.snapshot().instruments;
    expect(after.synthEpoch, epoch + 1);
    expect(after.patches, everyElement(-1));
    expect(after.totalVoices, 0);
    expect(engine.simulatedRoutes, isEmpty);
  });

  test('routes are validated and kept', () {
    expect(
      engine.setInstrumentRoutes(const [
        InstrumentRoute(midiEnabled: true, low: 70, high: 60),
      ]),
      EngineResult.invalid,
    );
    expect(
      engine.setInstrumentRoutes(
        List.filled(kMaxInstruments + 1, InstrumentRoute.disabled),
      ),
      EngineResult.invalid,
    );
    const routes = [InstrumentRoute(midiEnabled: true, port: 1, channel: 10)];
    expect(engine.setInstrumentRoutes(routes), EngineResult.ok);
    expect(engine.simulatedRoutes, routes);
  });

  test('attaching moves a capture between ports; detaching clears', () {
    final a = MidiCaptureHandle(Pointer.fromAddress(0x10));
    final b = MidiCaptureHandle(Pointer.fromAddress(0x20));
    engine
      ..attachMidiInput(a, port: 0)
      ..attachMidiInput(b, port: 3);
    expect(engine.snapshot().midiInput.attachedMask, 0x9);
    engine.attachMidiInput(a, port: 5);
    expect(engine.snapshot().midiInput.attachedMask, 0x28);
    expect(engine.simulatedAttached[5], a);
    engine.detachMidiInput(3);
    expect(engine.snapshot().midiInput.attachedMask, 0x20);
    expect(engine.detachMidiInput(3), EngineResult.ok);
    expect(engine.attachMidiInput(a, port: 8), EngineResult.invalid);
    expect(engine.detachMidiInput(-1), EngineResult.invalid);
  });

  test('records every call by name', () {
    engine
      ..synthCatalogue()
      ..setInstrument(slot: 0, patch: pad)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 90)
      ..instrumentRelease(1);
    expect(engine.instrumentCalls, [
      'synthCatalogue',
      'setInstrument',
      'instrumentNoteOn',
      'instrumentRelease',
    ]);
  });
}

/// A zone over every key and velocity, rooted at middle C, playing the whole
/// of [frames] frames.
List<double> sampleZoneSettings(int frames) {
  final s = List<double>.filled(kSamplerZoneSettings, 0);
  s[1] = 127; // key max
  s[3] = 127; // key fade max
  s[4] = 1; // velocity min
  s[5] = 127; // velocity max
  s[6] = 1; // velocity fade min
  s[7] = 127; // velocity fade max
  s[12] = 60; // root key
  s[14] = 100; // tune scale
  s[16] = 1; // volume
  s[18] = frames - 1.0; // end
  s[26] = 3; // release loop mode: the sustain loop plays on
  return s;
}
