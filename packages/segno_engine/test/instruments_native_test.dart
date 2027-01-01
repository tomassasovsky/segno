@Tags(['fuzz'])
library;

import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    show le_midi;

/// The instrument seam against the REAL native engine, driven through the
/// device-free pump.
void main() {
  PumpedNativeEngine configured() {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    expect(
      engine.start(
        const EngineConfig(
          inputChannels: 1,
          outputChannels: 2,
          maxLoopFrames: 48000,
        ),
      ),
      EngineResult.ok,
    );
    return engine;
  }

  test('reads the 19 patches and the parameters of every family', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    final catalogue = engine.synthCatalogue();
    expect(catalogue.patches, hasLength(kSynthPatches));
    expect(catalogue.patches.map((p) => p.id).toSet(), hasLength(19));
    for (var i = 0; i < kSynthPatches; i++) {
      expect(catalogue.patches[i].index, i);
      expect(catalogue.patches[i].defaults, hasLength(kSynthFamilyParams));
    }
    expect(catalogue.byId('pad')!.family, SynthFamily.synths);
    for (final family in SynthFamily.values) {
      expect(
        catalogue.paramsOf(family),
        hasLength(kSynthFamilyParams),
        reason: family.name,
      );
    }
    final cutoff = catalogue.paramsOf(SynthFamily.synths).first;
    expect(cutoff.key, 'cutoff');
    expect(cutoff.exponential, isTrue);
    expect(cutoff.valueAt(100), closeTo(12600, 1));
    expect(identical(engine.synthCatalogue(), catalogue), isTrue);
  });

  test('a chord from one origin sounds whole and ends together', () {
    final engine = configured();
    final pad = engine.synthCatalogue().byId('pad')!.index;
    engine.setInstrument(slot: 0, patch: pad, params: const [42, 60, 0]);
    expect(
      engine.instrumentChordOn(
        slot: 0,
        origin: 3,
        notes: const [60, 64, 67],
        velocity: 100,
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 256);
    expect(engine.snapshot().instruments.voices[0], 3);
    expect(
      engine.instrumentChordOn(
        slot: 0,
        origin: 4,
        notes: const [],
        velocity: 100,
      ),
      EngineResult.invalid,
    );
    engine.instrumentRelease(3);
    for (var i = 0; i < 48; i++) {
      engine.pump();
    }
    expect(engine.snapshot().instruments.voices[0], 0);
  });

  test('a note sounds one voice and its release ends it', () {
    final engine = configured();
    final pad = engine.synthCatalogue().byId('pad')!.index;
    expect(
      engine.instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 100),
      EngineResult.noInstrument,
    );
    expect(engine.setInstrument(slot: 0, patch: 19), EngineResult.unknownPatch);
    expect(engine.setInstrument(slot: 0, patch: pad), EngineResult.ok);
    expect(
      engine.setInstrumentParam(slot: 0, param: 2, value: 0),
      EngineResult.ok,
    );
    expect(engine.setNotesRoom(-1), EngineResult.invalid);
    expect(engine.setNotesRoom(1250), EngineResult.ok);
    expect(
      engine.instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 100),
      EngineResult.ok,
    );
    engine.pump(frames: 256);
    var instruments = engine.snapshot().instruments;
    expect(instruments.patches[0], pad);
    expect(instruments.voices[0], 1);
    expect(instruments.peaks[0], greaterThan(0));
    expect(engine.instrumentRelease(1), EngineResult.ok);
    // Release 0 is the shortest release (0.08 s): well within 0.5 s.
    for (var i = 0; i < 48; i++) {
      engine.pump();
    }
    instruments = engine.snapshot().instruments;
    expect(instruments.voices[0], 0);
    expect(instruments.synthEpoch, greaterThan(0));
  });

  test('a slot plays a device, takes one parameter, and a patch ends it', () {
    final engine = configured();
    // Zero is clamped into every Drift parameter's range.
    final values = List<double>.filled(InstrumentDevice.drift.params, 0);
    expect(
      engine.setInstrumentDevice(
        slot: 0,
        device: InstrumentDevice.drift,
        values: values.sublist(1),
      ),
      EngineResult.invalid,
    );
    expect(
      engine.setInstrumentDeviceParam(slot: 0, param: 0, value: 1),
      EngineResult.noInstrument,
    );
    expect(
      engine.setInstrumentDevice(
        slot: 0,
        device: InstrumentDevice.drift,
        values: values,
      ),
      EngineResult.ok,
    );
    expect(
      engine.instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 100),
      EngineResult.ok,
    );
    engine.pump(frames: 256);
    expect(engine.snapshot().instruments.patches[0], -1);
    expect(engine.snapshot().instruments.voices[0], greaterThan(0));
    expect(
      engine.setInstrumentDeviceParam(slot: 0, param: 0, value: 4),
      EngineResult.ok,
    );
    expect(
      engine.setInstrumentDeviceParam(
        slot: 0,
        param: InstrumentDevice.drift.params,
        value: 0,
      ),
      EngineResult.invalid,
    );
    EngineResult setAll(List<double> values) =>
        engine.setInstrumentDeviceParams(
          slot: 0,
          device: InstrumentDevice.drift,
          values: values,
        );
    expect(setAll(values), EngineResult.ok);
    expect(setAll(values.sublist(1)), EngineResult.invalid);
    expect(setAll([...values]..[2] = double.nan), EngineResult.invalid);
    engine.pump(frames: 256);
    expect(engine.snapshot().instruments.voices[0], greaterThan(0));
    final pad = engine.synthCatalogue().byId('pad')!.index;
    expect(engine.setInstrument(slot: 0, patch: pad), EngineResult.ok);
    expect(setAll(values), EngineResult.noInstrument);
    expect(
      engine.setInstrumentDeviceParam(slot: 0, param: 0, value: 1),
      EngineResult.noInstrument,
    );
  });

  test('a slot plays through its effects, and takes their defaults', () {
    final engine = configured();
    final effects = [
      for (final effect in InstrumentEffect.values)
        InstrumentEffectValues(effect, engine.instrumentEffectDefaults(effect)),
    ];
    expect(effects.every((e) => e.isComplete), isTrue);
    // More than one slot takes: the later ones first, and then the others.
    final split = effects.length - kInstrumentEffectsMax;
    for (final some in [effects.sublist(split), effects.sublist(0, split)]) {
      expect(
        engine.setInstrumentEffects(slot: 0, effects: some),
        EngineResult.ok,
      );
    }
    expect(
      engine.setInstrumentEffectParams(slot: 0, index: 0, values: effects[0]),
      EngineResult.ok,
    );
    expect(
      engine.setInstrumentEffectParams(slot: 1, index: 0, values: effects[0]),
      EngineResult.invalid,
    );
    const short = InstrumentEffectValues(InstrumentEffect.mixer, [1]);
    expect(
      engine.setInstrumentEffects(slot: 0, effects: const [short]),
      EngineResult.invalid,
    );
    expect(
      engine.setInstrumentEffectParams(slot: 0, index: 0, values: short),
      EngineResult.invalid,
    );
    expect(
      engine.setInstrumentEffectParams(
        slot: 0,
        index: 0,
        values: InstrumentEffectValues(
          InstrumentEffect.reverb,
          engine.instrumentEffectDefaults(InstrumentEffect.reverb),
        ),
      ),
      EngineResult.invalid,
      reason: 'the slot holds another effect there',
    );
    // One of them takes a sound.
    EngineResult playing(InstrumentEffect effect, {int channels = 2}) =>
        engine.setInstrumentEffects(
          slot: 0,
          effects: [
            effects[0],
            InstrumentEffectValues(
              effect,
              engine.instrumentEffectDefaults(effect),
              sound: InstrumentEffectSound(
                samples: Float32List(24)..[0] = 1,
                channels: channels,
                sampleRate: 48000,
              ),
            ),
          ],
        );
    expect(playing(InstrumentEffect.hybridReverb), EngineResult.ok);
    expect(
      playing(InstrumentEffect.hybridReverb, channels: 3),
      EngineResult.invalid,
    );
    expect(playing(InstrumentEffect.reverb), EngineResult.invalid);
    engine.pump(frames: 256);
    expect(
      engine.setInstrumentEffects(slot: 0, effects: const []),
      EngineResult.ok,
    );
  });

  test('tells whether a sound fits, and what effects take', () {
    final engine = configured();
    InstrumentEffectValues reverb({InstrumentEffectSound? sound}) =>
        InstrumentEffectValues(
          InstrumentEffect.hybridReverb,
          engine.instrumentEffectDefaults(InstrumentEffect.hybridReverb),
          sound: sound,
        );
    final dry = engine.instrumentEffectsBytes([reverb()]);
    final wet = engine.instrumentEffectsBytes([
      reverb(
        sound: InstrumentEffectSound(
          samples: Float32List(96000)..[0] = 1,
          channels: 2,
          sampleRate: 48000,
        ),
      ),
    ]);
    expect(dry, greaterThan(0));
    expect(wet, greaterThan(dry));
    expect(engine.instrumentEffectsBytes(const []), 0);
    expect(
      engine.instrumentEffectsBytes(const [
        InstrumentEffectValues(InstrumentEffect.mixer, [1]),
      ]),
      0,
    );
    // A rack is its chains' instruments, effects and samples; the zones of one
    // chain that play one file hold it once.
    InstrumentRackChain sampler(List<InstrumentSampleZone> zones) =>
        InstrumentRackChain(
          device: InstrumentDevice.sampler,
          effects: [reverb()],
          zones: zones,
        );
    final file = Int16List(4800);
    final zone = InstrumentSampleZone(
      settings: List.filled(kSamplerZoneSettings, 0),
      int16: file,
      channels: 1,
      sampleRate: 48000,
    );
    final bare = engine.instrumentRackBytes([sampler(const [])]);
    expect(bare, greaterThan(dry));
    expect(
      engine.instrumentRackBytes([
        sampler([zone, zone]),
        const InstrumentRackChain.returning(),
      ]),
      bare + file.lengthInBytes,
    );
    expect(engine.instrumentRackBytes(const []), 0);
    // What an instrument only fills on first use is not in it, so a rack of
    // many is not refused while there is room.
    final melds = List.filled(
      32,
      const InstrumentRackChain(device: InstrumentDevice.meld),
    );
    expect(engine.instrumentRackBytes(melds), lessThan(100 << 20));
    expect(engine.instrumentSoundFits(1), isTrue);
    final idle = PumpedNativeEngine();
    addTearDown(idle.dispose);
    expect(idle.instrumentSoundFits(1), isFalse);
  });

  test('every device gives one default per parameter, and takes '
      'them back', () {
    final engine = configured();
    for (final device in InstrumentDevice.values) {
      final defaults = engine.instrumentDeviceDefaults(device);
      expect(defaults, hasLength(device.params), reason: device.name);
      expect(defaults.every((v) => v.isFinite), isTrue, reason: device.name);
      expect(
        defaults.any((v) => v != 0),
        device.params > 0,
        reason: device.name,
      );
      // The engine takes its own defaults.
      expect(
        engine.setInstrumentDevice(slot: 0, device: device, values: defaults),
        EngineResult.ok,
        reason: device.name,
      );
    }
  });

  test('the sample player plays the zones it is handed, none silence', () {
    final engine = configured();
    const frames = 24000;
    final sine = Float32List.fromList([
      for (var i = 0; i < frames; i++)
        0.5 * math.sin(2 * math.pi * 220 * i / 48000),
    ]);
    final pcm = Int16List.fromList([
      for (final v in sine) (v * 32767).round(),
      for (final v in sine) (v * 32767).round(),
    ]);
    final mono = InstrumentSampleZone(
      settings: sampleZoneSettings(frames),
      float32: sine,
      channels: 1,
      sampleRate: 48000,
      markers: const [0, 6000, 12000, frames],
      warp: const InstrumentSampleWarp(
        mode: SampleWarpMode.beats,
        repeat: SampleWarpRepeat.forward,
        envelope: 0.5,
        frames: [0, frames / 2],
        beats: [0, 1],
        onsets: [0, 6000],
      ),
    );
    final stereo = InstrumentSampleZone(
      settings: sampleZoneSettings(frames),
      int16: pcm,
      channels: 2,
      sampleRate: 44100,
      warp: const InstrumentSampleWarp(
        mode: SampleWarpMode.rePitch,
        frames: [0, 1000],
        beats: [0, 0.25],
      ),
    );
    expect(
      engine.setInstrumentSamples(slot: 0, zones: [mono, stereo]),
      EngineResult.ok,
    );
    expect(
      engine.setInstrumentDevice(
        slot: 0,
        device: InstrumentDevice.sampler,
        values: engine.instrumentDeviceDefaults(InstrumentDevice.sampler),
      ),
      EngineResult.ok,
    );
    expect(
      engine.instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 100),
      EngineResult.ok,
    );
    engine.pump(frames: 256);
    expect(engine.snapshot().instruments.peaks[0], greaterThan(0));
    expect(
      engine.setInstrumentSamples(slot: -1, zones: [mono]),
      EngineResult.invalid,
    );
    expect(
      engine.setInstrumentSamples(
        slot: 0,
        zones: [
          InstrumentSampleZone(
            settings: sampleZoneSettings(frames),
            channels: 1,
            sampleRate: 48000,
          ),
        ],
      ),
      EngineResult.invalid,
    );
    // An empty set: the sounding note fades and new ones play nothing.
    expect(engine.setInstrumentSamples(slot: 0, zones: []), EngineResult.ok);
    for (var i = 0; i < 8; i++) {
      engine.pump();
    }
    expect(
      engine.instrumentNoteOn(slot: 0, origin: 2, note: 62, velocity: 100),
      EngineResult.ok,
    );
    for (var i = 0; i < 8; i++) {
      engine.pump();
    }
    expect(engine.snapshot().instruments.peaks[0], 0);
  });

  group('samples that are handed over more than once (SEG-333)', () {
    const frames = 24000;
    final silent = Float32List(frames);
    final loud = Float32List.fromList([
      for (var i = 0; i < frames; i++)
        0.5 * math.sin(2 * math.pi * 220 * i / 48000),
    ]);

    /// Whether each of [notes] sounds, on an engine of its own that [handOver]
    /// gives the samples.
    List<bool> sounds(
      InstrumentDevice device,
      List<int> notes,
      EngineResult Function(PumpedNativeEngine engine) handOver,
    ) => [
      for (final note in notes)
        () {
          final engine = configured();
          expect(handOver(engine), EngineResult.ok);
          expect(
            engine.setInstrumentDevice(
              slot: 0,
              device: device,
              values: engine.instrumentDeviceDefaults(device),
            ),
            EngineResult.ok,
          );
          engine
            ..instrumentNoteOn(slot: 0, origin: 1, note: note, velocity: 100)
            ..pump(frames: 256);
          return engine.snapshot().instruments.peaks[0] > 0;
        }(),
    ];

    test('sound in every zone that plays them', () {
      InstrumentSampleZone zone(
        int key,
        Float32List sample, {
        InstrumentSampleWarp? warp,
      }) => InstrumentSampleZone(
        settings: sampleZoneSettings(frames, key: key),
        float32: sample,
        channels: 1,
        sampleRate: 48000,
        markers: [key, frames],
        warp: warp,
      );
      final played = sounds(
        InstrumentDevice.sampler,
        [60, 61, 62, 63, 64],
        (engine) => engine.setInstrumentSamples(
          slot: 0,
          zones: [
            zone(60, silent),
            zone(61, loud),
            zone(62, silent),
            zone(
              63,
              loud,
              warp: const InstrumentSampleWarp(
                mode: SampleWarpMode.rePitch,
                frames: [0, 1000],
                beats: [0, 0.25],
              ),
            ),
          ],
        ),
      );
      expect(played, [false, true, false, true, false]);
    });

    test('sound on every pad that plays them, also once the pad that had them '
        'first plays another', () {
      PadSample pad(int pad, Float32List sample) => PadSample(
        pad: pad,
        start: 0,
        end: frames.toDouble(),
        float32: sample,
        channels: 1,
        sampleRate: 48000,
      );
      // The pads are on the white keys from 60.
      final played = sounds(
        InstrumentDevice.impulse,
        [60, 62, 64, 65],
        (engine) => engine.setPadSamples(
          slot: 0,
          device: InstrumentDevice.impulse,
          samples: [
            pad(0, loud),
            pad(1, loud),
            pad(0, silent),
            pad(2, loud),
            pad(3, silent),
          ],
        ),
      );
      expect(played, [false, true, true, false]);
    });
  });

  test('the drum sampler plays the pad samples it is handed', () {
    final engine = configured();
    const frames = 24000;
    final pcm = Int16List.fromList([
      for (var i = 0; i < 2 * frames; i++)
        (16000 * math.sin(2 * math.pi * 220 * (i ~/ 2) / 48000)).round(),
    ]);
    final kick = PadSample(
      pad: 0,
      start: 0,
      end: frames.toDouble(),
      int16: pcm,
      channels: 2,
      sampleRate: 44100,
      markers: const [0, 12000, frames],
    );
    expect(
      engine.setPadSamples(
        slot: 0,
        device: InstrumentDevice.impulse,
        samples: [kick],
      ),
      EngineResult.ok,
    );
    expect(
      engine.setInstrumentDevice(
        slot: 0,
        device: InstrumentDevice.impulse,
        values: engine.instrumentDeviceDefaults(InstrumentDevice.impulse),
      ),
      EngineResult.ok,
    );
    // Key 60 plays the first pad; another key plays nothing.
    engine
      ..instrumentNoteOn(slot: 0, origin: 1, note: 61, velocity: 100)
      ..pump(frames: 256);
    expect(engine.snapshot().instruments.peaks[0], 0);
    engine
      ..instrumentNoteOn(slot: 0, origin: 2, note: 60, velocity: 100)
      ..pump(frames: 256);
    expect(engine.snapshot().instruments.peaks[0], greaterThan(0));
    expect(
      engine.setPadSamples(
        slot: -1,
        device: InstrumentDevice.impulse,
        samples: [kick],
      ),
      EngineResult.invalid,
    );
    expect(
      engine.setPadSamples(
        slot: 0,
        device: InstrumentDevice.impulse,
        samples: [
          PadSample(
            pad: 0,
            start: 0,
            end: 1,
            channels: 1,
            sampleRate: 48000,
            float32: Float32List(4),
            markers: const [3, 1],
          ),
        ],
      ),
      EngineResult.invalid,
    );
    expect(
      engine.setPadSamples(
        slot: 0,
        device: InstrumentDevice.impulse,
        samples: [],
      ),
      EngineResult.ok,
    );
  });

  test('a rack plays the pad a key asks for, through its return', () {
    final engine = configured();
    const frames = 24000;
    final tone = Float32List.fromList([
      for (var i = 0; i < frames; i++) 0.5 * math.sin(i / 20),
    ]);
    final pad = InstrumentRackChain(
      device: InstrumentDevice.impulse,
      values: engine.instrumentDeviceDefaults(InstrumentDevice.impulse),
      samples: [
        PadSample(
          pad: 0,
          start: 0,
          end: frames.toDouble(),
          float32: tone,
          channels: 1,
          sampleRate: 48000,
        ),
      ],
      pad: const InstrumentPad(note: 36, plays: 60, choke: 1),
      out: 0,
      sends: const [0.5],
    );
    final table = InstrumentRackChain(
      device: InstrumentDevice.wavetable,
      values: engine.instrumentDeviceDefaults(InstrumentDevice.wavetable),
      wavetables: [Float32List(0), Float32List(kWavetableFrame)],
      keys: const InstrumentRange(high: 40, fadeHigh: 20),
      rack: 1,
    );
    final player = InstrumentRackChain(
      device: InstrumentDevice.sampler,
      values: engine.instrumentDeviceDefaults(InstrumentDevice.sampler),
      zones: [
        InstrumentSampleZone(
          settings: sampleZoneSettings(frames),
          float32: tone,
          channels: 1,
          sampleRate: 48000,
        ),
      ],
    );
    final back = InstrumentRackChain.returning(
      effects: [
        InstrumentEffectValues(
          InstrumentEffect.mixer,
          engine.instrumentEffectDefaults(InstrumentEffect.mixer),
        ),
      ],
    );
    const inner = InstrumentRackChain(
      device: InstrumentDevice.rack,
      pad: InstrumentPad(note: 38, plays: 48),
    );
    EngineResult hand(List<InstrumentRackChain> chains, {int slot = 0}) =>
        engine.setInstrumentRack(slot: slot, chains: chains);
    expect(hand([pad, inner, table, player, back]), EngineResult.ok);
    expect(
      engine.setInstrumentDevice(
        slot: 0,
        device: InstrumentDevice.rack,
        values: engine.instrumentDeviceDefaults(InstrumentDevice.rack),
      ),
      EngineResult.ok,
    );
    expect(
      hand([const InstrumentRackChain(device: InstrumentDevice.drift)]),
      EngineResult.invalid,
    );
    expect(hand([back], slot: -1), EngineResult.invalid);
    final up = InstrumentRackChain(
      device: InstrumentDevice.impulse,
      values: pad.values,
      samples: pad.samples,
      pad: pad.pad,
      out: 0,
      noteEffects: const [
        InstrumentNoteEffectValues(InstrumentNoteEffect.pitch, [12, 0, 127, 0]),
        InstrumentNoteEffectValues(InstrumentNoteEffect.velocity, [
          0,
          0,
          0,
          2,
          100,
          0,
          127,
          0,
        ]),
      ],
      modulation: 0.5,
      pressure: 0.25,
      slide: 1,
    );
    expect(hand([up, back]), EngineResult.ok);
    expect(
      hand([
        InstrumentRackChain(
          device: InstrumentDevice.impulse,
          values: pad.values,
          noteEffects: const [
            InstrumentNoteEffectValues(InstrumentNoteEffect.pitch, [
              double.nan,
              0,
              127,
              0,
            ]),
          ],
        ),
      ]),
      EngineResult.invalid,
    );
    expect(hand([pad, back]), EngineResult.ok);
    engine
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 100)
      ..pump(frames: 256);
    expect(engine.snapshot().instruments.peaks[0], 0);
    engine
      ..instrumentNoteOn(slot: 0, origin: 2, note: 36, velocity: 100)
      ..pump(frames: 256);
    expect(engine.snapshot().instruments.peaks[0], greaterThan(0));
    expect(hand(const []), EngineResult.ok);
  });

  test('sustain holds a released note on until the contributor lets go', () {
    final engine = configured();
    final pad = engine.synthCatalogue().byId('pad')!.index;
    engine
      ..setInstrument(slot: 0, patch: pad, params: const [42, 60, 0])
      ..instrumentSustain(slot: 0, origin: 9, on: true)
      ..instrumentNoteOn(slot: 0, origin: 1, note: 60, velocity: 100)
      ..pump(frames: 256)
      ..instrumentRelease(1);
    for (var i = 0; i < 48; i++) {
      engine.pump();
    }
    expect(engine.snapshot().instruments.voices[0], 1);
    expect(engine.snapshot().instruments.sustained(0), isTrue);
    engine.instrumentSustain(slot: 0, origin: 9, on: false);
    for (var i = 0; i < 48; i++) {
      engine.pump();
    }
    expect(engine.snapshot().instruments.voices[0], 0);
    expect(engine.snapshot().instruments.sustainMask, 0);
  });

  test('publishes routes and attaches and detaches a capture handle', () {
    final engine = configured();
    expect(
      engine.setInstrumentRoutes(const [
        InstrumentRoute(
          midiEnabled: true,
          port: 2,
          channel: 10,
          remaps: [
            InstrumentRemap(
              port: 2,
              kind: MidiRemapKind.note,
              number: 36,
              notes: [48, 52, 55],
            ),
          ],
        ),
      ]),
      EngineResult.ok,
    );
    expect(
      engine.setInstrumentRoutes(const [
        InstrumentRoute(midiEnabled: true, low: 80, high: 20),
      ]),
      EngineResult.invalid,
    );
    // A capture stand-in: the engine reaches a capture only through the
    // sink at its start, which a zeroed block is (le_midi_port.h).
    final capture = calloc<Uint8>(64).cast<le_midi>();
    addTearDown(() => calloc.free(capture));
    final handle = MidiCaptureHandle(capture);
    expect(engine.attachMidiInput(handle, port: 3), EngineResult.ok);
    engine.pump(frames: 0);
    expect(engine.snapshot().midiInput.isAttached(3), isTrue);
    // A reconfigure keeps it: attaching it again would be a rebind, which
    // ends the MIDI clock it carries.
    final rebinds = engine.snapshot().midiInput.rebinds;
    expect(engine.start(const EngineConfig()), EngineResult.ok);
    engine.pump(frames: 0);
    expect(engine.snapshot().midiInput.isAttached(3), isTrue);
    expect(engine.snapshot().midiInput.rebinds, rebinds);
    expect(engine.attachMidiInput(handle, port: 8), EngineResult.invalid);
    expect(engine.detachMidiInput(3), EngineResult.ok);
    engine.pump(frames: 0);
    expect(engine.snapshot().midiInput.attachedMask, 0);
    expect(engine.snapshot().midiInput.rebinds, greaterThan(0));
  });
}

/// A zone over every key and velocity, rooted at middle C, playing the whole
/// of [frames] frames.
List<double> sampleZoneSettings(int frames, {int? key}) {
  final s = List<double>.filled(kSamplerZoneSettings, 0);
  s[0] = key?.toDouble() ?? 0; // key min
  s[1] = key?.toDouble() ?? 127; // key max
  s[2] = s[0]; // key fade min
  s[3] = s[1]; // key fade max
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
