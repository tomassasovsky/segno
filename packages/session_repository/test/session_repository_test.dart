import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart'
    hide
        ClickMode,
        GridDivision,
        HistoryEntry,
        HistoryKind,
        LoopQuantize,
        LoopQuantizeNote,
        LooperMode,
        MonitorThrough,
        PitchMode,
        RecordTiming,
        SpeedFactor,
        TempoSource,
        TrackHistory;
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/src/engine_contract.dart';
import 'package:session_repository/testing.dart';
import 'package:wav_codec/wav_codec.dart';

import 'helpers/bundle_files.dart';
import 'helpers/fake_session_engine.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('segno_session');
  });
  tearDown(() => tempDir.deleteSync(recursive: true));

  SessionRepository repoFor(AudioEngine engine) => SessionRepository(
    guards: GuardRegistry(),
    engine: engine,
    clearPollInterval: Duration.zero,
    clearPollAttempts: 4,
    syncDirectory: (_) {},
  );

  test('a save without the input and output settings writes the takes and '
      'keeps the settings its file has', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
    final repository = repoFor(engine);
    const pans = {0: -0.5};
    const outputs = SessionOutputSetup(level: {0: 0.5});
    const unknown = SessionSettings(interfaceKnown: false);
    final dir = '${tempDir.path}/kept';
    await repository.save(
      dir,
      settings: const SessionSettings(inputPans: pans, outputSetup: outputs),
    );

    engine.seedTrack(1, Float32List.fromList([2, 2, 2, 2]));
    await repository.save(dir, settings: unknown);
    final kept = (await repository.read(dir)).session;
    expect(kept.tracks.map((t) => t.channel), [0, 1]);
    expect(kept.inputPans, pans);
    expect(kept.outputSetup, outputs);

    // A new file has none to keep.
    final fresh = '${tempDir.path}/fresh';
    await repository.save(fresh, settings: unknown);
    final written = (await repository.read(fresh)).session;
    expect(written.tracks, hasLength(2));
    expect(written.inputPans, isEmpty);

    // Unless it is told whose to take.
    final copy = '${tempDir.path}/copy';
    await repository.save(copy, settings: unknown, setupOf: dir);
    final copied = (await repository.read(copy)).session;
    expect(copied.inputPans, pans);
    expect(copied.outputSetup, outputs);
  });

  test(
    'read rejects newer, too old and missing schema before inspecting stems',
    () async {
      final dir = '${tempDir.path}/obsolete';
      Directory(dir).createSync();
      final manifest = const Session(
        sampleRate: 48000,
        channels: 1,
        baseLengthFrames: 4,
        tracks: [
          SessionTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            multiple: 1,
            lengthFrames: 4,
            lanes: [
              SessionLane(
                lane: 0,
                volume: 1,
                muted: false,
                outputMask: 3,
                inputChannel: 0,
                layers: [SessionLayer(file: 'missing.wav')],
                history: TrackHistory.none,
              ),
            ],
          ),
        ],
      ).toJson();
      final file = File('$dir/${Session.manifestName}');
      await file.writeAsString(
        jsonEncode(manifest..['version'] = Session.formatVersion + 1),
      );
      await expectLater(
        repoFor(FakeSessionEngine()).read(dir),
        throwsA(isA<SessionUnsupportedVersion>()),
      );
      await file.writeAsString(
        jsonEncode(manifest..['version'] = oldestConvertibleSessionVersion - 1),
      );
      await expectLater(
        repoFor(FakeSessionEngine()).read(dir),
        throwsA(isA<SessionUnconvertible>()),
      );
      manifest.remove('version');
      await file.writeAsString(jsonEncode(manifest));
      await expectLater(
        repoFor(FakeSessionEngine()).read(dir),
        throwsFormatException,
      );
    },
  );

  test('save writes the manifest, a stem per track, and a mixdown', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..seedTrack(
        1,
        Float32List.fromList([2, 2, 2, 2, 3, 3, 3, 3]),
        multiple: 2,
      );
    final dir = '${tempDir.path}/sess';

    final session = await repoFor(engine)
        .save(dir, settings: const SessionSettings());

    expect(File('$dir/${Session.manifestName}').existsSync(), isTrue);
    expect(File(layerPath(dir)!).existsSync(), isTrue);
    expect(File(layerPath(dir, track: 1)!).existsSync(), isTrue);
    expect(audioFiles(dir), hasLength(2));
    expect(File('$dir/${SessionRepository.mixdownName}').existsSync(), isTrue);
    expect(session.baseLengthFrames, 4);
    expect(session.tracks, hasLength(2));
    expect(session.tracks[1].multiple, 2);
  });

  test(
    'empty-track gain, pan and input pans survive a session save and read',
    () async {
      final engine = FakeSessionEngine();
      final directory = '${tempDir.path}/empty-mix';
      const settings = SessionSettings(
        trackLevels: {7: .65},
        trackPans: {7: 0.75},
        inputPans: {1: -0.5},
      );

      final saved = await repoFor(engine).save(directory, settings: settings);
      final loaded = (await repoFor(engine).read(directory)).session;
      expect(saved.tracks, isEmpty);
      expect(loaded.tracks, isEmpty);
      expect(loaded.trackLevels, {7: .65});
      expect(loaded.trackPans, {7: 0.75});
      expect(loaded.inputPans, {1: -0.5});
    },
  );

  test('save waits out an in-flight overdub layer before capturing', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..layerInFlightPolls = 2; // the punch-tail/drain window, then settled
    final dir = '${tempDir.path}/sess';

    final session = await repoFor(engine)
        .save(dir, settings: const SessionSettings());

    expect(session.tracks, hasLength(1)); // captured AFTER the settle
    expect(engine.layerInFlightPolls, 0); // the wait actually consumed polls
  });

  test(
    'save freezes caller overrides before waiting for audio to settle',
    () async {
      final engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
        ..layerInFlightPolls = 1;
      final timings = {0: RecordTiming.bar};
      final decays = {0: 25};
      final playback = {0: false};
      final presets = {0: 4};
      final pans = {6: -0.6};
      final gains = {6: .7};
      final inputPans = {2: 0.3};
      final dir = '${tempDir.path}/detached';
      final pending = repoFor(engine).save(
        dir,
        settings: SessionSettings(
          trackRecordTimingOverrides: timings,
          trackOverdubDecayOverrides: decays,
          trackOneShotOverrides: playback,
          trackLengthPresetOverrides: presets,
          trackPans: pans,
          trackLevels: gains,
          inputPans: inputPans,
        ),
      );
      // The save is waiting for the in-flight layer; these edits belong to the
      // caller's next save, not the request already accepted above.
      expect(engine.layerInFlightPolls, 0);
      timings[0] = RecordTiming.sixteenth;
      decays.clear();
      playback[0] = true;
      presets[0] = 8;
      pans[6] = 0.4;
      gains[6] = 1.2;
      inputPans.clear();
      final saved = await pending;
      final read = (await repoFor(engine).read(dir)).session;
      for (final session in [saved, read]) {
        expect(session.trackRecordTimingOverrides, {0: RecordTiming.bar});
        expect(session.trackOverdubDecayOverrides, {0: 25});
        expect(session.trackOneShotOverrides, {0: false});
        expect(session.trackLengthPresetOverrides, {0: 4});
        expect(session.trackLevels, {6: .7});
        expect(session.trackPans, {6: -0.6});
        expect(session.inputPans, {2: 0.3});
      }
      expect(
        () => saved.trackOneShotOverrides[0] = true,
        throwsUnsupportedError,
      );
      expect(() => saved.trackPans[6] = 0, throwsUnsupportedError);
    },
  );

  test('save freezes the instruments down to their lists (#1197)', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..layerInFlightPolls = 1;
    final params = <double>[10, 20, 30];
    final chord = <int>[60, 64];
    final keyNotes = <int>[36];
    final buttonNotes = [60, 67];
    final remaps = [
      SessionNoteRemap(trigger: 'note', number: 36, notes: chord),
    ];
    final pending = repoFor(engine).save(
      '${tempDir.path}/instruments',
      settings: SessionSettings(
        instruments: SessionInstruments(
          definitions: [
            SessionInstrument(
              id: 'a',
              slot: 0,
              name: 'Pad',
              sound: SessionPatchSound(soundId: 'pad', params: params),
              midi: SessionMidiInput(
                enabled: true,
                layer: true,
                low: 0,
                high: 127,
                remaps: remaps,
              ),
              keys: SessionComputerKeys(
                enabled: true,
                mappings: [SessionKeyMapping(key: 'A', notes: keyNotes)],
              ),
              buttonNotes: buttonNotes,
            ),
          ],
        ),
      ),
    );
    params[0] = 99;
    chord.add(67);
    keyNotes[0] = 48;
    buttonNotes[0] = 72;
    remaps.clear();
    final saved = (await pending).instruments.definitions.single;
    final sound = saved.sound as SessionPatchSound;
    expect(sound.params, [10, 20, 30]);
    expect(saved.midi.layer, isTrue);
    expect(saved.midi.remaps.single.notes, [60, 64]);
    expect(saved.keys.mappings.single.notes, [36]);
    expect(saved.buttonNotes, [60, 67]);
    expect(() => sound.params[0] = 0, throwsUnsupportedError);
  });

  test("save freezes a device's values (SEG-109)", () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..layerInFlightPolls = 1;
    final values = <String, double>{'Filter_Frequency': 440};
    final drive = <String, double>{'PreDrive': 6};
    final root = <String, double>{'RootKey': 60};
    final sends = <double>[0.5];
    final pending = repoFor(engine).save(
      '${tempDir.path}/device',
      settings: SessionSettings(
        instruments: SessionInstruments(
          definitions: [
            SessionInstrument(
              id: 'a',
              slot: 0,
              name: 'Drift',
              sound: SessionAbletonSound(
                device: 'Drift',
                preset: 'Bass One',
                values: values,
                zones: [SessionSampleZone(place: 'Click.wav', values: root)],
                effects: [
                  SessionSoundEffect(device: 'Saturator', values: drive),
                ],
                chains: [
                  SessionSoundChain(
                    sound: SessionAbletonSound(
                      device: 'Drift',
                      preset: 'Kick',
                      values: values,
                    ),
                    sends: sends,
                  ),
                ],
                returns: [
                  SessionSoundReturn(
                    effects: [
                      SessionSoundEffect(device: 'Saturator', values: drive),
                    ],
                    sends: sends,
                  ),
                ],
              ),
              midi: const SessionMidiInput(
                enabled: false,
                layer: false,
                low: 0,
                high: 127,
              ),
              keys: const SessionComputerKeys(enabled: false, mappings: []),
              buttonNotes: const [60],
            ),
          ],
        ),
      ),
    );
    values['Filter_Frequency'] = 880;
    drive['PreDrive'] = 12;
    root['RootKey'] = 48;
    sends[0] = 1;
    final saved = (await pending).instruments.definitions.single;
    final sound = saved.sound as SessionAbletonSound;
    expect(sound.values, {'Filter_Frequency': 440});
    expect(sound.zones.single.values, {'RootKey': 60});
    expect(sound.effects.single.values, {'PreDrive': 6});
    expect(sound.chains.single.sound.values, {'Filter_Frequency': 440});
    expect(sound.chains.single.sends, [0.5]);
    expect(sound.returns.single.effects.single.values, {'PreDrive': 6});
    expect(sound.returns.single.sends, [0.5]);
    expect(() => sound.values['Lfo_Rate'] = 1, throwsUnsupportedError);
  });

  test('a tempo the external clock set is saved as manual', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..tempoBpm = 124
      ..tempoSource = le.TempoSource.external;
    final dir = '${tempDir.path}/clocked';
    await repoFor(engine).save(dir, settings: const SessionSettings());
    final read = (await repoFor(engine).read(dir)).session;
    expect(read.tempoBpm, 124);
    expect(read.tempoSource, TempoSource.manual);
  });

  test(
    'save waits for commands and captures one newer tempo-grid report',
    () async {
      final engine = _CommandSettlementEngine()
        ..pendingCommands = true
        ..tempoBpm = 90
        ..tempoSource = le.TempoSource.manual
        ..reportedLoopBars = 2
        ..seedTrack(0, Float32List.fromList([1, 2, 3, 4]));
      final dir = '${tempDir.path}/queued';
      final pending = repoFor(engine).save(
        dir,
        settings: const SessionSettings(
          tempoBpm: 120,
          tempoSource: TempoSource.derived,
          loopBars: 4,
          looperMode: LooperMode.song,
          primaryTrack: 1,
          trackOneShotOverrides: {0: false},
        ),
      );
      expect(engine.commandChecks, 1);
      expect(engine.snapshotTempos, [90]);
      expect(engine.exports, 0);
      expect(Directory(dir).existsSync(), isFalse);
      // A callback has now applied the queued command and published its report.
      engine
        ..tempoBpm = 156
        ..tempoSource = le.TempoSource.tapped
        ..reportedLoopBars = 7
        ..tsNum = 7
        ..tsDen = 8
        ..looperMode = le.LooperMode.sync
        ..primaryTrack = 0
        ..pendingCommands = false;
      final saved = await pending;
      expect(engine.commandChecks, 2);
      expect(engine.snapshotTempos, [90, 156, 156]);
      expect(engine.exports, greaterThan(0));
      final read = (await repoFor(engine).read(dir)).session;
      for (final session in [saved, read]) {
        expect(session.tempoBpm, 156);
        expect(session.tempoSource, TempoSource.tapped);
        expect(session.loopBars, 7);
        expect(session.tsNum, 7);
        expect(session.tsDen, 8);
        expect(session.looperMode, LooperMode.sync);
        expect(session.primaryTrack, 0);
        expect(session.trackOneShotOverrides, {0: false});
      }
    },
  );

  test('save waits for a layer published by the settling command', () async {
    final engine = _LayerAtSettlementEngine()
      ..seedTrack(0, Float32List.fromList([1, 2, 3, 4]));
    final saved = await repoFor(
      engine,
    ).save('${tempDir.path}/settled-layer', settings: const SessionSettings());
    expect(saved.tracks, hasLength(1));
    expect(engine.commandChecks, 2);
    expect(engine.capturedInFlight, isFalse);
  });

  test('device lifetime change during settlement writes no bundle', () async {
    final engine = _CommandSettlementEngine()
      ..pendingCommands = true
      ..seedTrack(0, Float32List.fromList([1, 2, 3, 4]));
    final dir = '${tempDir.path}/restarted';
    var generation = 0;
    final acceptedGeneration = generation;
    final pending = repoFor(engine).save(
      dir,
      settings: const SessionSettings(trackPans: {0: .7}),
      captureStillValid: () => generation == acceptedGeneration,
    );
    expect(engine.commandChecks, 1);
    generation++;
    engine.pendingCommands = false;

    await expectLater(pending, throwsStateError);
    expect(engine.exports, 0);
    expect(Directory(dir).existsSync(), isFalse);
  });

  test('save times out without writing when commands never settle', () async {
    final engine = _CommandSettlementEngine()
      ..pendingCommands = true
      ..seedTrack(0, Float32List.fromList([1, 2, 3, 4]));
    final dir = '${tempDir.path}/unsettled';
    await expectLater(
      repoFor(engine).save(dir, settings: const SessionSettings()),
      throwsStateError,
    );
    expect(engine.commandChecks, 4);
    expect(engine.exports, 0);
    expect(Directory(dir).existsSync(), isFalse);
  });

  test(
    'offline save bypasses command settlement and retains the intended grid',
    () async {
      final engine = _CommandSettlementEngine()
        ..reportsRunning = false
        ..pendingCommands = true
        ..tempoBpm = 90
        ..tempoSource = le.TempoSource.tapped
        ..reportedLoopBars = 7;
      final dir = '${tempDir.path}/offline';
      final saved = await repoFor(engine).save(
        dir,
        settings: const SessionSettings(
          tempoBpm: 128,
          tempoSource: TempoSource.manual,
          loopBars: 3,
        ),
      );
      expect(engine.commandChecks, 1);
      expect(saved.tempoBpm, 128);
      expect(saved.tempoSource, TempoSource.manual);
      expect(saved.loopBars, 3);
      expect((await repoFor(engine).read(dir)).session, saved);
    },
  );

  test('save throws when an overdub layer never settles', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..layerInFlightPolls = 1 << 30; // never settles within the attempts
    final dir = '${tempDir.path}/sess';

    await expectLater(
      repoFor(engine).save(dir, settings: const SessionSettings()),
      throwsStateError,
    );
  });

  test('saving an all-empty looper persists no ghost grid — an empty session '
      'reads back with no master to establish', () async {
    // The engine keeps the master grid after the last track is undone to
    // empty (redo needs it live) — but a zero-track session must not carry
    // that ghost tempo to disk.
    final engine = FakeSessionEngine()..masterLength = 48000;
    final dir = '${tempDir.path}/sess';

    final session = await repoFor(engine)
        .save(dir, settings: const SessionSettings());
    expect(session.baseLengthFrames, 0);
    expect(session.tracks, isEmpty);

    // Reading it back carries no grid: the apply path (looper repository)
    // leaves the cleared engine free to define a fresh loop length.
    final bundle = await repoFor(FakeSessionEngine()).read(dir);
    expect(bundle.session.baseLengthFrames, 0);
    expect(bundle.laneStems, isEmpty);
  });

  test(
    'save persists the lane chains and monitors, read returns them',
    () async {
      final source = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final dir = '${tempDir.path}/fx';

      const chains = SessionChains(
        laneChains: [
          SessionLaneChain(channel: 0, lane: 0, encoded: '[{"t":1}]'),
        ],
        monitors: [
          SessionMonitor(
            input: 2,
            mode: 'on',
            outputMask: 0x1,
            volume: 0.6,
            muted: true,
            encoded: '[{"t":7}]',
          ),
        ],
      );
      final session = await repoFor(source)
          .save(dir, settings: const SessionSettings(), chains: chains);
      expect(session.laneChains, chains.laneChains);
      expect(session.monitors, chains.monitors);

      final bundle = await repoFor(FakeSessionEngine()).read(dir);
      expect(bundle.session.laneChains, chains.laneChains);
      expect(bundle.session.monitors, chains.monitors);
    },
  );

  test('save persists the two BUS stages (Track + Master, schema v5), read '
      'returns them byte-intact', () async {
    final source = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
    final dir = '${tempDir.path}/bus-fx';

    const chains = SessionChains(
      trackChains: [
        SessionTrackChain(
          channel: 0,
          // A chain-DISABLED Track stage: the flag rides inside the opaque
          // envelope, so persisting it needs no manifest field of its own.
          encoded: '{"chainEnabled":false,"entries":[{"t":1}]}',
        ),
      ],
      outputChains: [
        SessionOutputChain(
          bus: 1,
          encoded: '{"chainEnabled":true,"entries":[{"t":7}]}',
        ),
      ],
    );
    final session = await repoFor(source)
        .save(dir, settings: const SessionSettings(), chains: chains);
    expect(session.trackChains, chains.trackChains);
    expect(session.outputChains, chains.outputChains);

    final bundle = await repoFor(FakeSessionEngine()).read(dir);
    expect(bundle.session.trackChains, chains.trackChains);
    // The DESTINATION round-trips with the chain: a manifest that carried
    // only the envelope would restore the second pair's FX onto the first.
    expect(bundle.session.outputChains, chains.outputChains);
  });

  test(
    'save without bus-stage chains writes both stages empty (never null)',
    () async {
      final source = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final dir = '${tempDir.path}/no-bus-fx';

      await repoFor(source).save(dir, settings: const SessionSettings());

      final bundle = await repoFor(FakeSessionEngine()).read(dir);
      expect(bundle.session.trackChains, isEmpty);
      expect(bundle.session.outputChains, isEmpty);
    },
  );

  test("a save writes no pedal map: the console's map is the only one "
      '(SEG-197)', () async {
    final source = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
    final dir = '${tempDir.path}/no-pedal-map';

    await repoFor(source).save(dir, settings: const SessionSettings());

    final manifest = jsonDecode(
      File('$dir/${Session.manifestName}').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(manifest['version'], Session.formatVersion);
    expect(manifest, isNot(contains('pedalBindings')));
  });

  test(
    'save reads desired musical settings independently of audio capture',
    () async {
      final source = _CommandSettlementEngine()
        ..tempoBpm = 96
        ..tempoSource = le.TempoSource.tapped
        ..reportedLoopBars = 5
        ..tsNum = 7
        ..tsDen = 8
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      const settings = SessionSettings(
        tempoBpm: 110,
        tempoSource: TempoSource.manual,
        tsNum: 3,
        syncTempo: false,
        quantizeDiv: GridDivision.quarter,
        loopBars: 2,
        recordTiming: RecordTiming.quarter,
        overdubDecay: 25,
        defaultOneShot: true,
        trackRecordTimingOverrides: {
          0: RecordTiming.eighth,
          2: RecordTiming.quarter,
        },
        trackOverdubDecayOverrides: {0: 40, 2: 25},
        trackOneShotOverrides: {0: true, 2: false},
        trackLengthPresetOverrides: {0: 4, 2: 8},
        clickMode: ClickMode.playRec,
        clickMask: 0x1,
        clickVolume: 0.4,
        countInBars: 2,
        recDub: true,
      );
      final dir = '${tempDir.path}/tempo';
      final session = await repoFor(source).save(dir, settings: settings);
      final bundle = await repoFor(FakeSessionEngine()).read(dir);
      expect(bundle.session, session);
      expect(session.recordTiming, RecordTiming.quarter);
      expect(session.overdubDecay, 25);
      expect(session.defaultOneShot, isTrue);
      expect(session.trackRecordTimingOverrides, {
        0: RecordTiming.eighth,
        2: RecordTiming.quarter,
      });
      expect(session.trackOverdubDecayOverrides, {0: 40, 2: 25});
      expect(session.trackOneShotOverrides, {0: true, 2: false});
      expect(session.trackLengthPresetOverrides, {0: 4, 2: 8});
      expect(session.tracks.single.channel, 0);
      expect(session.tempoBpm, 96);
      expect(session.tempoSource, TempoSource.tapped);
      expect(session.tsNum, 7);
      expect(session.tsDen, 8);
      expect(session.syncTempo, isFalse);
      expect(session.quantizeDiv, GridDivision.quarter);
      expect(session.loopBars, 5);
      expect(session.clickMode, ClickMode.playRec);
      expect(session.clickOutputMask, 0x1);
      expect(session.clickVolume, 0.4);
      expect(session.countInBars, 2);
      expect(session.recDub, isTrue);
      expect(session.autoRecord, isFalse);
    },
  );

  test(
    'stopped capture retains desired settings and empty-track overrides',
    () async {
      final engine = MockAudioEngine();
      expect(engine.snapshot().isRunning, isFalse);
      const settings = SessionSettings(
        tempoBpm: 123,
        tempoSource: TempoSource.manual,
        tsNum: 3,
        tsDen: 8,
        quantizeDiv: GridDivision.sixteenth,
        recordTiming: RecordTiming.bar,
        overdubDecay: 50,
        defaultOneShot: true,
        trackRecordTimingOverrides: {1: RecordTiming.bar},
        trackOverdubDecayOverrides: {1: 50, 2: 0},
        trackOneShotOverrides: {1: false, 2: true},
        trackLengthPresetOverrides: {1: 8},
        autoRecord: true,
        looperMode: LooperMode.free,
      );
      final dir = '${tempDir.path}/stopped';
      final saved = await repoFor(engine).save(dir, settings: settings);
      final read = (await repoFor(engine).read(dir)).session;
      expect(read, saved);
      expect(read.tracks, isEmpty);
      expect(read.tempoBpm, 123);
      expect(read.tempoSource, TempoSource.manual);
      expect(read.tsNum, 3);
      expect(read.tsDen, 8);
      expect(read.quantizeDiv, GridDivision.sixteenth);
      expect(read.recordTiming, RecordTiming.bar);
      expect(read.overdubDecay, 50);
      expect(read.defaultOneShot, isTrue);
      expect(read.trackRecordTimingOverrides, {1: RecordTiming.bar});
      expect(read.trackOverdubDecayOverrides, {1: 50, 2: 0});
      expect(read.trackOneShotOverrides, {1: false, 2: true});
      expect(read.trackLengthPresetOverrides, {1: 8});
      expect(read.autoRecord, isTrue);
      expect(read.looperMode, LooperMode.free);
      final otherRate = repoFor(FakeSessionEngine(sampleRate: 44100));
      expect((await otherRate.read(dir)).session, saved);
    },
  );

  test(
    'saving Use default removes previously saved explicit overrides',
    () async {
      final engine = FakeSessionEngine();
      final repo = repoFor(engine);
      final dir = '${tempDir.path}/inherit';
      await repo.save(
        dir,
        settings: const SessionSettings(
          trackRecordTimingOverrides: {0: RecordTiming.immediately},
          trackOverdubDecayOverrides: {0: 0},
          trackOneShotOverrides: {0: false},
          trackLengthPresetOverrides: {0: 4},
        ),
      );
      final explicit = (await repo.read(dir)).session;
      expect(explicit.trackRecordTimingOverrides, {
        0: RecordTiming.immediately,
      });
      expect(explicit.trackOverdubDecayOverrides, {0: 0});
      expect(explicit.trackOneShotOverrides, {0: false});
      expect(explicit.trackLengthPresetOverrides, {0: 4});

      await repo.save(dir, settings: const SessionSettings());
      final inherited = (await repo.read(dir)).session;
      expect(inherited.trackRecordTimingOverrides, isEmpty);
      expect(inherited.trackOverdubDecayOverrides, isEmpty);
      expect(inherited.trackOneShotOverrides, isEmpty);
      expect(inherited.trackLengthPresetOverrides, isEmpty);
    },
  );

  test(
    'a derived tempo persists in the manifest even when saved with zero '
    'tracks (D6: clearing all tracks offers a tempo reset, never forces it)',
    () async {
      // Unlike baseLengthFrames (zeroed for a zero-track save, see the
      // "persists no ghost grid" test above), tempo/signature/click/
      // count-in are session-level settings, not derived-from-content
      // state — the engine's "grid survives a clear" behavior must round
      // -trip through a save exactly as the live engine reports it.
      final engine = FakeSessionEngine()
        ..tempoBpm = 140.0
        ..tempoSource = le.TempoSource.derived;
      final dir = '${tempDir.path}/dead-tempo';

      final session = await repoFor(engine).save(
        dir,
        settings: const SessionSettings(
          tempoBpm: 140,
          tempoSource: TempoSource.derived,
        ),
      );
      expect(session.tracks, isEmpty);
      expect(session.baseLengthFrames, 0);
      expect(session.tempoBpm, 140.0);
      expect(session.tempoSource, TempoSource.derived);
    },
  );

  test(
    'save without chains writes an empty (but present) v2 chain list',
    () async {
      final source = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final dir = '${tempDir.path}/nofx';

      final session = await repoFor(source)
          .save(dir, settings: const SessionSettings());
      expect(session.laneChains, isEmpty);
      expect(session.monitors, isEmpty);
    },
  );

  test('save then read returns the manifest and every decoded stem', () async {
    final source = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..seedTrack(
        1,
        Float32List.fromList([2, 2, 2, 2, 3, 3, 3, 3]),
        multiple: 2,
        volume: 0.5,
        muted: true,
      );
    final dir = '${tempDir.path}/s';
    await repoFor(source).save(dir, settings: const SessionSettings());

    final bundle = await repoFor(FakeSessionEngine()).read(dir);

    expect(bundle.session.baseLengthFrames, 4);
    expect(bundle.session.tracks, hasLength(2));
    expect(bundle.session.tracks[1].multiple, 2);
    expect(bundle.session.tracks[1].lanes.single.muted, isTrue);
    expect(bundle.session.tracks[1].lanes.single.volume, 0.5);
    expect((await stemsOf(bundle.laneStems))[(0, 0)], [
      Float32List.fromList([1, 1, 1, 1]),
    ]);
    expect((await stemsOf(bundle.laneStems))[(1, 0)], [
      Float32List.fromList([2, 2, 2, 2, 3, 3, 3, 3]),
    ]);
  });

  test("save captures each track's playback direction", () async {
    final source = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]), reversed: true)
      ..seedTrack(1, Float32List.fromList([2, 2, 2, 2]));
    final dir = '${tempDir.path}/s';
    await repoFor(source).save(dir, settings: const SessionSettings());
    final bundle = await repoFor(FakeSessionEngine()).read(dir);
    expect([for (final t in bundle.session.tracks) t.reversed], [true, false]);
  });

  test('save captures the lap each take was played on (#854)', () async {
    final source = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..seedTrack(
        1,
        Float32List.fromList([2, 2, 2, 2, 3, 3, 3, 3]),
        multiple: 2,
      )
      ..seedAnchor(1, 1);
    final dir = '${tempDir.path}/s';
    await repoFor(source).save(dir, settings: const SessionSettings());
    final bundle = await repoFor(FakeSessionEngine()).read(dir);
    expect([for (final t in bundle.session.tracks) t.anchorLap], [0, 1]);
  });

  test('save keeps a lap within the multiple it pairs with (#854)', () async {
    // A snapshot inside a length edit's block: the lap of the 4-loop take,
    // the multiple of the 2-loop one it became.
    final source = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..seedTrack(
        1,
        Float32List.fromList([2, 2, 2, 2, 3, 3, 3, 3]),
        multiple: 2,
      )
      ..seedAnchor(1, 3);
    final dir = '${tempDir.path}/s';
    await repoFor(source).save(dir, settings: const SessionSettings());
    final bundle = await repoFor(FakeSessionEngine()).read(dir);
    expect(bundle.session.tracks[1].anchorLap, 1);
  });

  group('Audio & tempo capture (#1179)', () {
    test("a retimed rig saves its recorded pair and every take's span: "
        "the engine's span, the clock in force for a take laid down "
        'after the retime, 0 on the recorded master', () async {
      final source = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
        ..seedTrack(1, Float32List.fromList([2, 2, 2, 2, 2, 2]))
        ..seedTrack(2, Float32List.fromList([3, 3, 3, 3, 3, 3, 3, 3]))
        ..tempoBpm = 80
        ..tempoSource = le.TempoSource.manual
        ..recordedTempoBpm = 120
        ..recordedLengthFrames = 4
        // The master is 6 at 80 BPM; track 0 was laid down at 120 (span 4),
        // track 1 at 80 (span 0: the clock in force), track 2 at 96 (span 5).
        ..masterLength = 6
        ..seedSpan(0, 4)
        ..seedSpan(2, 5);
      final dir = '${tempDir.path}/s';
      await repoFor(source).save(
        dir,
        settings: const SessionSettings(
          tempoBpm: 80,
          tempoSource: TempoSource.manual,
          defaultFollowTempo: false,
          trackFollowTempoOverrides: {0: true},
          defaultPitchMode: PitchMode.followsSpeed,
          trackPitchModeOverrides: {1: PitchMode.unchanged},
          defaultLoopQuantize: LoopQuantize(LoopQuantizeNote.eighth),
          trackLoopQuantizeOverrides: {1: LoopQuantize.off},
          trackMonitorThrough: {
            0: MonitorThrough.armed,
            1: MonitorThrough.recording,
          },
        ),
      );
      final session = (await repoFor(FakeSessionEngine()).read(dir)).session;
      expect(session.baseLengthFrames, 6);
      expect(session.recordedTempoBpm, 120);
      expect(session.recordedLengthFrames, 4);
      expect(session.tracks.map((t) => t.spanFrames), [0, 6, 5]);
      expect(session.defaultFollowTempo, isFalse);
      expect(session.trackFollowTempoOverrides, {0: true});
      expect(session.defaultPitchMode, PitchMode.followsSpeed);
      expect(session.trackPitchModeOverrides, {1: PitchMode.unchanged});
      expect(
        session.defaultLoopQuantize,
        const LoopQuantize(LoopQuantizeNote.eighth),
      );
      expect(session.trackLoopQuantizeOverrides, {1: LoopQuantize.off});
      expect(session.trackMonitorThrough, {
        0: MonitorThrough.armed,
        1: MonitorThrough.recording,
      });
    });

    test('a save keeps the speed, the bypasses and each pitch the player set, '
        'not the one the Transpose bypass plays', () async {
      final source = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
        ..seedTrack(1, Float32List.fromList([2, 2, 2, 2]))
        ..speed = le.SpeedFactor.half
        ..transposeBypass = true
        ..loopQuantizeBypass = true
        ..seedTranspose(1, -5);
      final dir = '${tempDir.path}/s';
      await repoFor(source).save(dir, settings: const SessionSettings());
      final session = (await repoFor(FakeSessionEngine()).read(dir)).session;
      expect(session.speed, SpeedFactor.half);
      expect(session.transposeBypass, isTrue);
      expect(session.loopQuantizeBypass, isTrue);
      expect(session.tracks.map((t) => t.transposeSemitones), [0, -5]);

      // Without takes there is nothing to play at a speed or to bypass.
      final empty = FakeSessionEngine()
        ..speed = le.SpeedFactor.half
        ..transposeBypass = true
        ..loopQuantizeBypass = true;
      final bare = '${tempDir.path}/bare';
      await repoFor(empty).save(bare, settings: const SessionSettings());
      final saved = (await repoFor(FakeSessionEngine()).read(bare)).session;
      expect(saved.speed, SpeedFactor.normal);
      expect(saved.transposeBypass, isFalse);
      expect(saved.loopQuantizeBypass, isFalse);
    });

    test('a rig on its recorded master saves no pair and no spans', () async {
      final source = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
        ..tempoBpm = 120
        ..tempoSource = le.TempoSource.manual
        ..recordedTempoBpm = 120
        ..recordedLengthFrames = 4;
      final dir = '${tempDir.path}/s';
      await repoFor(source).save(dir, settings: const SessionSettings());
      final session = (await repoFor(FakeSessionEngine()).read(dir)).session;
      expect(session.recordedTempoBpm, 0);
      expect(session.recordedLengthFrames, 0);
      expect(session.tracks.single.spanFrames, 0);
      expect(session.defaultFollowTempo, isTrue);
    });
  });

  test('save then read round-trips a multi-lane track per lane', () async {
    final source = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..seedLane(
        0,
        1,
        Float32List.fromList([2, 2, 2, 2]),
        volume: 0.5,
        muted: true,
        outputMask: 0x2,
        inputChannel: 1,
      );
    final dir = '${tempDir.path}/multilane';
    await repoFor(source).save(dir, settings: const SessionSettings());

    final bundle = await repoFor(FakeSessionEngine()).read(dir);
    final track = bundle.session.tracks.single;
    expect(track.lanes, hasLength(2));
    expect(track.lanes[1].volume, 0.5);
    expect(track.lanes[1].muted, isTrue);
    expect(track.lanes[1].outputMask, 0x2);
    expect(track.lanes[1].inputChannel, 1);
    expect((await stemsOf(bundle.laneStems))[(0, 0)], [
      Float32List.fromList([1, 1, 1, 1]),
    ]);
    expect((await stemsOf(bundle.laneStems))[(0, 1)], [
      Float32List.fromList([2, 2, 2, 2]),
    ]);
  });

  test('save then read round-trips an 8-track Free-mode session with '
      'independent per-track lengths (B5c)', () async {
    // Mutually distinct lengths, none a multiple of another — proves each
    // track's own length round-trips independently rather than being
    // forced to a shared base/multiple relationship (Free mode's whole
    // point: "four un-synced, independently playing, free-form tracks",
    // extended to segno's 8).
    const lengths = [5, 7, 9, 11, 13, 17, 19, 23];
    final source = FakeSessionEngine()..looperMode = le.LooperMode.free;
    for (final (channel, length) in lengths.indexed) {
      source.seedTrack(
        channel,
        Float32List.fromList(List.filled(length, channel + 1.0)),
      );
    }
    final dir = '${tempDir.path}/free8';
    await repoFor(
      source,
    ).save(dir, settings: const SessionSettings(looperMode: LooperMode.free));

    final bundle = await repoFor(FakeSessionEngine()).read(dir);

    expect(bundle.session.looperMode, LooperMode.free);
    expect(bundle.session.tracks, hasLength(8));
    for (final (channel, length) in lengths.indexed) {
      final track = bundle.session.tracks.firstWhere(
        (t) => t.channel == channel,
      );
      expect(track.lengthFrames, length, reason: 'track $channel');
      expect(
        (await stemsOf(bundle.laneStems))[(channel, 0)]!.single,
        Float32List.fromList(List.filled(length, channel + 1.0)),
        reason: 'track $channel PCM',
      );
    }
  });

  test(
    'save preserves mode, crown, and playback choices for every track',
    () async {
      final source = FakeSessionEngine()
        ..looperMode = le.LooperMode.sync
        ..primaryTrack = 1
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
        ..seedTrack(1, Float32List.fromList([2, 2, 2, 2]));
      final dir = '${tempDir.path}/mode';
      await repoFor(source).save(
        dir,
        settings: const SessionSettings(
          looperMode: LooperMode.sync,
          primaryTrack: 1,
          defaultOneShot: true,
          trackOneShotOverrides: {0: true, 1: false, 2: false},
        ),
      );
      final bundle = await repoFor(FakeSessionEngine()).read(dir);
      expect(bundle.session.looperMode, LooperMode.sync);
      expect(bundle.session.primaryTrack, 1);
      expect(bundle.session.defaultOneShot, isTrue);
      expect(bundle.session.trackOneShotOverrides, {
        0: true,
        1: false,
        2: false,
      });
      expect(bundle.session.tracks.map((track) => track.channel), [0, 1]);
    },
  );

  test(
    'a tempo-bearing session preserves an intentionally absent grid',
    () async {
      final engine = FakeSessionEngine()
        ..tempoBpm = 120
        ..tempoSource = le.TempoSource.manual
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final dir = '${tempDir.path}/no-musical-grid';
      await repoFor(engine).save(
        dir,
        settings: const SessionSettings(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
          syncTempo: false,
        ),
      );
      final session = (await repoFor(engine).read(dir)).session;
      expect(session.baseLengthFrames, 4);
      expect(session.tempoBpm, 120);
      expect(session.loopBars, 0);
      expect(session.syncTempo, isFalse);
    },
  );

  test(
    'default musical choices round-trip for a plain Multi session',
    () async {
      final source = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final dir = '${tempDir.path}/plain';
      await repoFor(source).save(dir, settings: const SessionSettings());
      final session = (await repoFor(source).read(dir)).session;
      expect(session.looperMode, LooperMode.multi);
      expect(session.primaryTrack, -1);
      expect(session.defaultOneShot, isFalse);
      expect(session.trackOneShotOverrides, isEmpty);
      expect(session.trackRecordTimingOverrides, isEmpty);
      expect(session.trackOverdubDecayOverrides, isEmpty);
      expect(session.trackLengthPresetOverrides, isEmpty);
    },
  );

  test(
    "save then read round-trips a lane's full overdub layer stack",
    () async {
      final undo0 = Float32List.fromList([1, 1, 1, 1]);
      final live = Float32List.fromList([2, 2, 2, 2]);
      final redo0 = Float32List.fromList([3, 3, 3, 3]);
      final source = FakeSessionEngine()
        ..seedLayers(0, [undo0, live, redo0], undoDepth: 1, redoDepth: 1);
      final dir = '${tempDir.path}/layers';
      await repoFor(source).save(dir, settings: const SessionSettings());

      // One WAV per layer.
      expect(audioFiles(dir), hasLength(3));

      final bundle = await repoFor(FakeSessionEngine()).read(dir);
      final lane = bundle.session.tracks.single.lanes.single;
      expect(lane.undoCount, 1);
      expect(lane.redoCount, 1);
      expect(lane.liveIndex, 1);
      // The layers round-trip in ordinal order (undo → live → redo).
      expect((await stemsOf(bundle.laneStems))[(0, 0)], [undo0, live, redo0]);
    },
  );

  group('heard images (#1713)', () {
    Float32List stereo(int frames, double left, double right) =>
        Float32List.fromList([
          for (var f = 0; f < frames; f++) ...[left, right],
        ]);

    test(
      'save writes each heard image as a stereo WAV beside its layer and read '
      'returns them in layer order',
      () async {
        final undo0 = Float32List.fromList([1, 1, 1, 1]);
        final live = Float32List.fromList([2, 2, 2, 2]);
        final redo0 = Float32List.fromList([3, 3, 3, 3]);
        final heard0 = stereo(4, .5, -.5);
        final heard1 = stereo(4, .25, -.25);
        final source = FakeSessionEngine()
          ..seedLayers(0, [undo0, live, redo0], undoDepth: 1, redoDepth: 1)
          ..seedHeard(0, 0, [heard0, heard1, Float32List(0)]);
        final dir = '${tempDir.path}/heard';
        final saved = await repoFor(source)
            .save(dir, settings: const SessionSettings());

        expect(
          [
            for (final layer in saved.tracks.single.lanes.single.layers)
              ('$dir/${layer.file}', layer.heard != null),
          ],
          [
            (layerPath(dir), true),
            (layerPath(dir, layer: 1), true),
            (layerPath(dir, layer: 2), false),
          ],
        );
        expect(audioFiles(dir), hasLength(5));
        final wav = WavCodec.decodeFloat32(
          File(layerPath(dir, layer: 1, heard: true)!).readAsBytesSync(),
        );
        expect(wav.channels, 2);
        expect(wav.samples, heard1);

        final bundle = await repoFor(FakeSessionEngine()).read(dir);
        expect((await stemsOf(bundle.laneStems))[(0, 0)], [undo0, live, redo0]);
        expect((await stemsOf(bundle.heardStems))[(0, 0)], [
          heard0,
          heard1,
          Float32List(0),
        ]);
      },
    );

    test('a lane without heard images has no heardStems entry', () async {
      final source = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final dir = '${tempDir.path}/dry';
      final saved = await repoFor(source)
          .save(dir, settings: const SessionSettings());

      expect(saved.tracks.single.lanes.single.layers.single.heard, isNull);
      expect(
        saved.toJson().toString(),
        isNot(contains('heard')),
        reason: 'a dry layer writes no heard key',
      );
      final bundle = await repoFor(FakeSessionEngine()).read(dir);
      expect(bundle.heardStems, isEmpty);
    });

    test('a re-save without the heard image prunes its file', () async {
      final pcm = Float32List.fromList([1, 1, 1, 1]);
      final engine = FakeSessionEngine()
        ..seedTrack(0, pcm)
        ..seedHeard(0, 0, [stereo(4, .5, .5)]);
      final dir = '${tempDir.path}/prune';
      final repository = repoFor(engine);
      await repository.save(dir, settings: const SessionSettings());
      final heard = File(layerPath(dir, heard: true)!);
      expect(heard.existsSync(), isTrue);

      engine.seedHeard(0, 0, const []);
      await repository.save(dir, settings: const SessionSettings());
      expect(heard.existsSync(), isFalse);
      expect(File(layerPath(dir)!).existsSync(), isTrue);
    });

    for (final (name, bad) in [
      ('mono', Float32List.fromList([1, 1, 1, 1])),
      ('shorter than its layer', stereo(3, 1, 1)),
    ]) {
      test('read refuses a heard image that is $name', () async {
        final engine = FakeSessionEngine()
          ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
          ..seedHeard(0, 0, [stereo(4, .5, .5)]);
        final dir = '${tempDir.path}/corrupt';
        await repoFor(engine).save(dir, settings: const SessionSettings());
        File(layerPath(dir, heard: true)!).writeAsBytesSync(
          WavCodec.encodeFloat32(
            samples: bad,
            sampleRate: 48000,
            channels: bad.length == 4 ? 1 : 2,
          ),
        );
        dropIdentities(dir);

        await expectLater(
          repoFor(FakeSessionEngine()).read(dir),
          throwsA(isA<SessionCorruptLayers>()),
        );
      });
    }

    test('read refuses a layer that is stereo (SEG-288)', () async {
      final engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final dir = '${tempDir.path}/stereo';
      await repoFor(engine).save(dir, settings: const SessionSettings());
      File(layerPath(dir)!).writeAsBytesSync(
        WavCodec.encodeFloat32(
          samples: stereo(4, 1, 1),
          sampleRate: 48000,
          channels: 2,
        ),
      );
      dropIdentities(dir);

      await expectLater(
        repoFor(FakeSessionEngine()).read(dir),
        throwsA(isA<SessionCorruptLayers>()),
      );
    });
  });

  test('save then read round-trips a redo-side Peel marker with the kinds of '
      'every entry (#1164)', () async {
    // Undo side: the original take, then the image beneath one overdub.
    // Redo side: that overdub's undone Peel (a marker, no image) above the
    // live image.
    final original = Float32List.fromList([1, 1, 1, 1]);
    final middle = Float32List.fromList([1.5, 1.5, 1.5, 1.5]);
    final live = Float32List.fromList([.125, .125, .125, .125]);
    const history = [
      HistoryEntry(HistoryKind.layer),
      HistoryEntry(HistoryKind.layer),
      HistoryEntry(HistoryKind.peel),
    ];
    final source = FakeSessionEngine()
      ..seedLayers(
        0,
        [original, middle, live],
        undoDepth: 2,
        redoDepth: 1,
        history: [for (final entry in history) entry.toEngine],
      );
    final dir = '${tempDir.path}/peel_history';
    await repoFor(source).save(dir, settings: const SessionSettings());

    // Three images for three entries plus live: the marker takes none.
    expect(audioFiles(dir), hasLength(3));

    final bundle = await repoFor(FakeSessionEngine()).read(dir);
    final lane = bundle.session.tracks.single.lanes.single;
    expect(lane.history.entries, history);
    expect(lane.undoCount, 2);
    expect(lane.redoCount, 1);
    expect(lane.liveIndex, 2);
    expect((await stemsOf(bundle.laneStems))[(0, 0)], [original, middle, live]);
  });

  test('save splits the history by the raw undo count while the published '
      'undo depth reads 0 (#1164 review finding 1)', () async {
    // Undo restored a Clear: the audio side applied it, but no drain has
    // republished the depth yet, so the snapshot still reads 0 while the
    // stacks hold two undo entries and the Clear point on the redo side.
    final undo0 = Float32List.fromList([1, 1, 1, 1]);
    final undo1 = Float32List.fromList([1.5, 1.5, 1.5, 1.5]);
    final live = Float32List.fromList([2, 2, 2, 2]);
    final clear = Float32List.fromList([2, 2, 2, 2]);
    const history = [
      HistoryEntry(HistoryKind.layer),
      HistoryEntry(HistoryKind.layer),
      HistoryEntry(HistoryKind.clear),
    ];
    final source = FakeSessionEngine()
      ..seedLayers(
        0,
        [undo0, undo1, live, clear],
        undoDepth: 2,
        redoDepth: 1,
        publishedUndoDepth: 0,
        history: [for (final entry in history) entry.toEngine],
      );
    final dir = '${tempDir.path}/gated_depth';
    final saved = await repoFor(source)
        .save(dir, settings: const SessionSettings());

    // The track is saved, not dropped, with the live image at ordinal 2.
    expect(saved.tracks, hasLength(1));
    final bundle = await repoFor(FakeSessionEngine()).read(dir);
    final lane = bundle.session.tracks.single.lanes.single;
    expect(lane.history, const TrackHistory(history, undoCount: 2));
    expect(lane.liveIndex, 2);
    expect((await stemsOf(bundle.laneStems))[(0, 0)], [
      undo0,
      undo1,
      live,
      clear,
    ]);
  });

  test('read rejects a history that names more images than the bundle '
      'stores', () async {
    final source = FakeSessionEngine()
      ..seedLayers(
        0,
        [
          Float32List.fromList([1, 1, 1, 1]),
          Float32List.fromList([2, 2, 2, 2]),
        ],
        undoDepth: 1,
        redoDepth: 1,
        history: const [
          le.HistoryEntry(le.HistoryKind.layer),
          le.HistoryEntry(le.HistoryKind.peel),
        ],
      );
    final dir = '${tempDir.path}/corrupt_history';
    await repoFor(source).save(dir, settings: const SessionSettings());
    final file = File('$dir/${Session.manifestName}');
    final manifest = jsonDecode(await file.readAsString()) as Map;
    final lane = ((manifest['tracks'] as List).single as Map)['lanes'] as List;
    // The marker relabelled as an overdub image the bundle does not hold.
    ((lane.single as Map)['history'] as List)[1] = {
      'kind': 'layer',
      'skipped': 0,
    };
    await file.writeAsString(jsonEncode(manifest));
    await expectLater(
      repoFor(FakeSessionEngine()).read(dir),
      throwsA(isA<SessionCorruptLayers>()),
    );
  });

  group('length edits (#1168)', () {
    // A Double undone, its Last half undone: the live image is 8 frames and
    // the images either side are 4, each length edit with its map.
    final original = Float32List.fromList([1, 2, 3, 4]);
    final doubled = Float32List.fromList([1, 2, 3, 4, 1, 2, 3, 4]);
    final half = Float32List.fromList([1, 2, 3, 4]);
    const history = [
      HistoryEntry(HistoryKind.length),
      HistoryEntry(HistoryKind.length, start: 4),
    ];
    FakeSessionEngine edited() => FakeSessionEngine()
      ..seedLayers(
        0,
        [original, doubled, half],
        undoDepth: 1,
        redoDepth: 1,
        history: [for (final entry in history) entry.toEngine],
      );

    test('save then read keeps every image at its own length and each '
        'map', () async {
      final dir = '${tempDir.path}/length_edits';
      await repoFor(edited()).save(dir, settings: const SessionSettings());
      final manifest = jsonDecode(
        await File('$dir/${Session.manifestName}').readAsString(),
      ) as Map;
      expect(manifest['version'], Session.formatVersion);
      final lane =
          (((manifest['tracks'] as List).single as Map)['lanes'] as List).single
              as Map;
      expect(lane['history'], [
        {'kind': 'length', 'skipped': 0, 'start': 0},
        {'kind': 'length', 'skipped': 0, 'start': 4},
      ]);
      final bundle = await repoFor(FakeSessionEngine()).read(dir);
      final read = bundle.session.tracks.single;
      expect(read.lengthFrames, 8);
      expect(
        read.lanes.single.history,
        const TrackHistory(history, undoCount: 1),
      );
      expect((await stemsOf(bundle.laneStems))[(0, 0)], [
        original,
        doubled,
        half,
      ]);
    });

    test('read refuses an image at a length its lineage does not give, '
        'before anything is applied', () async {
      // An overdub beneath the live image, a Last half above it: the
      // overdub is as long as live, the edit's image its own 4 frames.
      final overdub = Float32List.fromList([...doubled.reversed]);
      final source = FakeSessionEngine()
        ..seedLayers(
          0,
          [overdub, doubled, half],
          undoDepth: 1,
          redoDepth: 1,
          history: const [
            le.HistoryEntry(le.HistoryKind.layer),
            le.HistoryEntry(le.HistoryKind.length, start: 4),
          ],
        );
      final dir = '${tempDir.path}/length_lineage';
      await repoFor(source).save(dir, settings: const SessionSettings());
      expect(
        (await stemsOf(
          (await repoFor(FakeSessionEngine()).read(dir)).laneStems,
        ))[(0, 0)],
        [overdub, doubled, half],
      );
      // The overdub rewritten at the edit's length.
      await File(layerPath(dir)!).writeAsBytes(
        WavCodec.encodeFloat32(samples: half, sampleRate: 48000, channels: 1),
      );
      dropIdentities(dir);
      await expectLater(
        repoFor(FakeSessionEngine()).read(dir),
        throwsA(
          isA<SessionCorruptLayers>().having(
            (e) => e.reason,
            'reason',
            'image 0 is 4 frames, its lineage gives 8',
          ),
        ),
      );
    });

    test('read refuses a live length that is neither a whole multiple of '
        'the base nor half of it (#1244 L1); a quarter no longer fits the '
        'mode (SEG-200)', () async {
      Float32List frames(int n) => Float32List.fromList(List.filled(n, .5));
      for (final (live, refused) in [
        (6, true),
        (3, true),
        (2, false),
        (1, true),
        (8, false),
      ]) {
        final quarter = live == 1;
        // The base is the last seeded track's length: 4 frames.
        final source = FakeSessionEngine()
          ..seedTrack(1, frames(live))
          ..seedTrack(0, frames(4));
        final dir = '${tempDir.path}/live_$live';
        await repoFor(source).save(dir, settings: const SessionSettings());
        final read = repoFor(FakeSessionEngine()).read(dir);
        if (quarter) {
          await expectLater(
            read,
            throwsA(
              isA<SessionModeMismatch>()
                  .having((e) => e.channel, 'channel', 1)
                  .having((e) => e.reason, 'reason', contains('quarter')),
            ),
          );
        } else if (refused) {
          await expectLater(
            read,
            throwsA(
              isA<SessionCorruptLayers>()
                  .having((e) => e.channel, 'channel', 1)
                  .having((e) => e.reason, 'reason', contains('base 4')),
            ),
          );
        } else {
          expect(
            (await stemsOf((await read).laneStems))[(1, 0)]!.single.length,
            live,
          );
        }
      }
      // Free mode keeps independent lengths.
      final free = FakeSessionEngine()
        ..seedTrack(1, frames(6))
        ..seedTrack(0, frames(4))
        ..looperMode = le.LooperMode.free;
      final dir = '${tempDir.path}/live_free';
      await repoFor(free).save(dir, settings: const SessionSettings());
      expect(
        (await repoFor(FakeSessionEngine()).read(dir)).session.tracks,
        hasLength(2),
      );
    });

    test('save then read keeps a sub-bar grid in beats; a bar count that '
        'disagrees with the beats is refused (#1168)', () async {
      final source = edited()..loopBeats = 2;
      final dir = '${tempDir.path}/beats';
      await repoFor(source).save(dir, settings: const SessionSettings());
      final bundle = await repoFor(FakeSessionEngine()).read(dir);
      expect(bundle.session.loopBeats, 2);
      expect(bundle.session.loopBars, 0);
      final file = File('$dir/${Session.manifestName}');
      final manifest = jsonDecode(await file.readAsString()) as Map;
      for (final (bars, beats) in [(1, 2), (0, 8), (0, -1)]) {
        await file.writeAsString(
          jsonEncode({...manifest, 'loopBars': bars, 'loopBeats': beats}),
        );
        await expectLater(
          repoFor(FakeSessionEngine()).read(dir),
          throwsFormatException,
          reason: '$bars bars, $beats beats',
        );
      }
      await file.writeAsString(
        jsonEncode({...manifest, 'loopBars': 2, 'loopBeats': 8}),
      );
      expect(
        (await repoFor(FakeSessionEngine()).read(dir)).session.loopBars,
        2,
      );
    });

    test('read refuses lanes of one track at different lengths', () async {
      final dir = '${tempDir.path}/length_lanes';
      await repoFor(edited()).save(dir, settings: const SessionSettings());
      // A second lane whose three images are all 8 frames: a lineage of its
      // own (each length edit names its image), but not lane 0's.
      final file = File('$dir/${Session.manifestName}');
      final manifest = jsonDecode(await file.readAsString()) as Map;
      final lanes =
          ((manifest['tracks'] as List).single as Map)['lanes'] as List;
      final second = jsonDecode(jsonEncode(lanes.single)) as Map;
      second['lane'] = 1;
      second['layers'] = [
        for (var o = 0; o < 3; o++) {'file': 'track0_lane1_L$o.wav'},
      ];
      lanes.add(second);
      await file.writeAsString(jsonEncode(manifest));
      for (var o = 0; o < 3; o++) {
        await File('$dir/track0_lane1_L$o.wav').writeAsBytes(
          WavCodec.encodeFloat32(
            samples: doubled,
            sampleRate: 48000,
            channels: 1,
          ),
        );
      }
      await expectLater(
        repoFor(FakeSessionEngine()).read(dir),
        throwsA(isA<SessionCorruptLayers>().having((e) => e.lane, 'lane', 1)),
      );
    });
  });

  test('re-saving with fewer layers prunes the orphaned layer WAVs', () async {
    final dir = '${tempDir.path}/prune';
    // First save: a 3-layer history.
    await repoFor(
      FakeSessionEngine()..seedLayers(
        0,
        [
          Float32List.fromList([1, 1, 1, 1]),
          Float32List.fromList([2, 2, 2, 2]),
          Float32List.fromList([3, 3, 3, 3]),
        ],
        undoDepth: 1,
        redoDepth: 1,
      ),
    ).save(dir, settings: const SessionSettings());
    expect(audioFiles(dir), hasLength(3));

    // Re-save the same bundle with a single-layer (no-history) track.
    await repoFor(
      FakeSessionEngine()..seedTrack(0, Float32List.fromList([9, 9, 9, 9])),
    ).save(dir, settings: const SessionSettings());

    expect(File(layerPath(dir)!).existsSync(), isTrue);
    expect(audioFiles(dir), hasLength(1));
  });

  /// A repository rooted at `<tempDir>/sessions`, the layout the catalog
  /// exports read from.
  SessionRepository rooted(AudioEngine engine) => SessionRepository(
    guards: GuardRegistry(),
    engine: engine,
    sessionsRoot: () async => '${tempDir.path}/sessions',
    clearPollInterval: Duration.zero,
    clearPollAttempts: 4,
    syncDirectory: (_) {},
  );

  test('save and the mixdown export apply track gain once after unequal part '
      'levels', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(
        0,
        Float32List.fromList([.2, .2, .2, .2]),
        volume: .25,
        trackVolume: .5,
      )
      ..seedLane(0, 1, Float32List.fromList([.1, .1, .1, .1]), volume: 1.5);
    final repository = rooted(engine);
    final directory = await repository.bundlePathOf('separate-gains');
    final saved = await repository.save(
      directory,
      settings: const SessionSettings(
        trackLevels: {0: .5},
        laneMix: {
          (0, 0): (level: .25, imagePan: 0, balance: 1, recordedInput: 0),
          (0, 1): (level: 1.5, imagePan: 0, balance: 1, recordedInput: 1),
        },
      ),
    );
    final exported = '${tempDir.path}/out/mix.wav';
    await repository.exportMixdown('separate-gains', exported);
    // (.2 * .25 + .1 * 1.5) * .5 = .1. Applying the fader to
    // lane zero only, deriving it from that lane, or applying twice differs.
    for (final path in [
      '$directory/${SessionRepository.mixdownName}',
      exported,
    ]) {
      final wav = WavCodec.decodeFloat32(File(path).readAsBytesSync());
      expect(wav.samples, everyElement(closeTo(.1, 1e-6)));
    }
    expect(saved.trackLevels, {0: .5});
    expect(saved.tracks.single.lanes.map((lane) => lane.volume), [.25, 1.5]);
    final original0 = WavCodec.decodeFloat32(
      File(layerPath(directory)!).readAsBytesSync(),
    );
    final original1 = WavCodec.decodeFloat32(
      File(layerPath(directory, lane: 1)!).readAsBytesSync(),
    );
    expect(original0.samples, everyElement(closeTo(.2, 1e-6)));
    expect(original1.samples, everyElement(closeTo(.1, 1e-6)));
  });

  /// Saves [engine]'s rig as bundle [id] and returns its decoded mixdown.
  Future<WavData> savedMixdown(FakeSessionEngine engine, String id) async {
    final repository = rooted(engine);
    final dir = await repository.bundlePathOf(id);
    await repository.save(dir, settings: const SessionSettings());
    return WavCodec.decodeFloat32(
      File('$dir/${SessionRepository.mixdownName}').readAsBytesSync(),
    );
  }

  test('mixdown sums unmuted tracks over the LCM period', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1])) // base 2
      ..seedTrack(
        1,
        Float32List.fromList([0.5, 0.5, 0.5, 0.5]),
        multiple: 2,
      ); // length 4, base 2

    final wav = await savedMixdown(engine, 'lcm');

    expect(wav.frames, 4); // lcm(2, 4)
    for (final sample in wav.samples) {
      expect(sample, closeTo(1.5, 1e-6));
    }
  });

  test('a mixdown of lanes on independent clocks spans the longest lane '
      'instead of their LCM (SEG-107)', () async {
    // The console's Song-mode rig: 453,792 and 435,680 frames share only
    // 32, an LCM of 6,178,378,080 frames (a 24.7 GB Float32List).
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List(453792)..fillRange(0, 453792, 1))
      ..seedTrack(1, Float32List(435680)..fillRange(0, 435680, .5));

    final wav = await savedMixdown(engine, 'song');

    expect(wav.frames, 453792);
    expect(wav.samples[0], closeTo(1.5, 1e-6));
    expect(wav.samples[435679], closeTo(1.5, 1e-6));
    // The shorter lane repeats within the longer one.
    expect(wav.samples[435680], closeTo(1.5, 1e-6));
    expect(wav.samples[453791], closeTo(1.5, 1e-6));
  });

  test(
    'a mixdown keeps the LCM of independent lanes while it fits a loop',
    () async {
      // 1 s and 1.5 s at 48 kHz close together after 3 s.
      final engine = FakeSessionEngine()
        ..seedTrack(0, Float32List(48000)..fillRange(0, 48000, 1))
        ..seedTrack(1, Float32List(72000)..fillRange(0, 72000, .5));

      final wav = await savedMixdown(engine, 'fits');

      expect(wav.frames, 144000);
      expect(wav.samples, everyElement(closeTo(1.5, 1e-6)));
    },
  );

  test('a save refuses a track or layer longer than any loop can be, '
      'before it writes anything (SEG-107)', () async {
    // At 100 Hz a loop holds at most 60,000 frames.
    final engine = FakeSessionEngine(sampleRate: 100)
      ..seedTrack(0, Float32List(100 * kMaxLoopSeconds + 1));
    final repository = rooted(engine);
    final dir = await repository.bundlePathOf('too-long');

    await expectLater(
      repository.save(dir, settings: const SessionSettings()),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('longer than the 60000 a loop can hold'),
        ),
      ),
    );
    expect(File('$dir/${Session.manifestName}').existsSync(), isFalse);
  });

  test('mixdown sums a lane playing its heard image as that, its sides '
      'averaged, and one re-amped as its clean take (#1713)', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1]))
      ..seedHeard(0, 0, [
        Float32List.fromList([.5, .25, .5, .25]),
      ]);
    var wav = await savedMixdown(engine, 'heard');
    expect(wav.samples, everyElement(closeTo(.375, 1e-6)));

    engine.setLaneSource(channel: 0, lane: 0, source: LaneSource.clean);
    wav = await savedMixdown(engine, 'reamped');
    expect(wav.samples, everyElement(closeTo(1, 1e-6)));
  });

  test('mixdown sums both lanes of a multi-lane track', () async {
    // Two lanes on ONE track must both contribute — summed, never merged.
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..seedLane(0, 1, Float32List.fromList([0.25, 0.25, 0.25, 0.25]));

    final wav = await savedMixdown(engine, 'two-lanes');

    expect(wav.frames, 4);
    for (final sample in wav.samples) {
      expect(sample, closeTo(1.25, 1e-6)); // 1.0 (lane 0) + 0.25 (lane 1)
    }
  });

  test('the saved mixdown plays a lane at its level times its balance, the '
      'gain the engine held', () async {
    final engine = FakeSessionEngine()
      // The engine's own gain (0.25) is what the level times the balance
      // came to; the save reads the two factors and multiplies them back.
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]), volume: 0.25);
    final dir = '${tempDir.path}/mix_gain';

    await repoFor(engine).save(
      dir,
      settings: const SessionSettings(
        laneMix: {
          (0, 0): (level: 0.5, imagePan: 0, balance: 0.5, recordedInput: 0),
        },
      ),
    );
    final wav = WavCodec.decodeFloat32(
      File('$dir/${SessionRepository.mixdownName}').readAsBytesSync(),
    );

    expect(wav.frames, 4);
    for (final sample in wav.samples) {
      expect(sample, closeTo(0.25, 1e-6));
    }
  });

  test("a lane's recorded input survives save and reopen, apart from its "
      'input setting; a lane the settings do not describe takes the setting '
      '(#1678)', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..seedLane(0, 1, Float32List.fromList([1, 1, 1, 1]), inputChannel: 1);
    final dir = '${tempDir.path}/recorded_input';

    await repoFor(engine).save(
      dir,
      settings: const SessionSettings(
        laneMix: {
          (0, 0): (level: 1, imagePan: 0, balance: 1, recordedInput: 3),
        },
      ),
    );
    final lanes = (await repoFor(FakeSessionEngine()).read(dir))
        .session
        .tracks
        .single
        .lanes;

    expect(lanes[0].recordedInput, 3);
    expect(lanes[0].inputChannel, 0);
    expect(lanes[1].recordedInput, 1);
  });

  test('mixdown excludes a muted lane of a multi-lane track', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..seedLane(0, 1, Float32List.fromList([9, 9, 9, 9]), muted: true);

    final wav = await savedMixdown(engine, 'muted-lane');

    for (final sample in wav.samples) {
      expect(sample, closeTo(1, 1e-6)); // only lane 0 contributes
    }
  });

  test('mixdown excludes muted tracks', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
      ..seedTrack(1, Float32List.fromList([9, 9, 9, 9]), muted: true);

    final wav = await savedMixdown(engine, 'muted-track');

    for (final sample in wav.samples) {
      expect(sample, closeTo(1, 1e-6));
    }
  });

  test('a re-save whose mix is empty deletes the previous mixdown', () async {
    final dir = '${tempDir.path}/emptied';
    await repoFor(
      FakeSessionEngine()..seedTrack(0, Float32List.fromList([1, 1, 1, 1])),
    ).save(dir, settings: const SessionSettings());
    final mixdown = File('$dir/${SessionRepository.mixdownName}');
    expect(mixdown.existsSync(), isTrue);

    // The same identity re-saved with no recorded content at all.
    await repoFor(FakeSessionEngine())
        .save(dir, settings: const SessionSettings());

    expect(mixdown.existsSync(), isFalse);
    // The manifest is the fresh one (no tracks), not a stale leftover.
    final bundle = await repoFor(FakeSessionEngine()).read(dir);
    expect(bundle.session.tracks, isEmpty);
  });

  test(
    'a re-save whose mix is all-muted deletes the previous mixdown too',
    () async {
      final dir = '${tempDir.path}/all-muted';
      await repoFor(
        FakeSessionEngine()..seedTrack(0, Float32List.fromList([1, 1, 1, 1])),
      ).save(dir, settings: const SessionSettings());
      await repoFor(
        FakeSessionEngine()
          ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]), muted: true),
      ).save(dir, settings: const SessionSettings());

      expect(
        File('$dir/${SessionRepository.mixdownName}').existsSync(),
        isFalse,
      );
    },
  );

  test('save writes the display name into the manifest when given', () async {
    final dir = '${tempDir.path}/named';
    final saved = await repoFor(FakeSessionEngine())
        .save(dir, settings: const SessionSettings(), name: 'Evening loop');
    expect(saved.name, 'Evening loop');
    final json = jsonDecode(
      File('$dir/${Session.manifestName}').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(json['name'], 'Evening loop');
    expect(json['version'], Session.formatVersion);
    expect(
      (await repoFor(FakeSessionEngine()).read(dir)).session.name,
      'Evening loop',
    );
  });

  test('save without a name writes no name key', () async {
    final dir = '${tempDir.path}/unnamed';
    await repoFor(FakeSessionEngine())
        .save(dir, settings: const SessionSettings());
    final json = jsonDecode(
      File('$dir/${Session.manifestName}').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(json.containsKey('name'), isFalse);
  });

  test('exportMixdown copies the saved bundle mixdown byte-for-byte', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 0.5, 0.25, 0.125]));
    final repository = rooted(engine);
    final dir = await repository.bundlePathOf('export-me');
    await repository.save(dir, settings: const SessionSettings());
    final exported = '${tempDir.path}/out/nested/mix.wav';

    // The live engine must not be consulted: a different rig at export
    // time changes nothing in the copy.
    await rooted(
      FakeSessionEngine()..seedTrack(0, Float32List.fromList([9, 9, 9, 9])),
    ).exportMixdown('export-me', exported);

    expect(
      File(exported).readAsBytesSync(),
      File('$dir/${SessionRepository.mixdownName}').readAsBytesSync(),
    );
  });

  test(
    'exportMixdown refuses a missing bundle or a bundle without a mixdown',
    () async {
      final repository = rooted(FakeSessionEngine());
      await expectLater(
        repository.exportMixdown('ghost', '${tempDir.path}/x.wav'),
        throwsStateError,
      );
      final dir = await repository.bundlePathOf('silent');
      await repository.save(dir, settings: const SessionSettings());
      await expectLater(
        repository.exportMixdown('silent', '${tempDir.path}/x.wav'),
        throwsStateError,
      );
      expect(File('${tempDir.path}/x.wav').existsSync(), isFalse);
    },
  );

  test(
    'exportStems writes every lane live layer as L0, history dropped',
    () async {
      final engine = FakeSessionEngine()
        ..seedLayers(
          0,
          [
            Float32List.fromList([1, 1, 1, 1]), // undo
            Float32List.fromList([2, 2, 2, 2]), // live
            Float32List.fromList([3, 3, 3, 3]), // redo
          ],
          undoDepth: 1,
          redoDepth: 1,
        )
        ..seedTrack(1, Float32List.fromList([5, 5, 5, 5]));
      final repository = rooted(engine);
      final dir = await repository.bundlePathOf('stems-me');
      await repository.save(dir, settings: const SessionSettings());
      final out = '${tempDir.path}/stems';

      await rooted(FakeSessionEngine()).exportStems('stems-me', out);

      final names = Directory(out)
          .listSync()
          .whereType<File>()
          .map((f) => f.path.split(RegExp(r'[/\\]')).last)
          .toSet();
      expect(names, {'track0_lane0_L0.wav', 'track1_lane0_L0.wav'});
      expect(
        File('$out/track0_lane0_L0.wav').readAsBytesSync(),
        File(layerPath(dir, layer: 1)!).readAsBytesSync(),
        reason: 'the live layer of a 1-undo lane is ordinal 1',
      );
      expect(
        WavCodec.decodeFloat32(
          File('$out/track1_lane0_L0.wav').readAsBytesSync(),
        ).samples,
        everyElement(5),
      );
    },
  );

  test(
    'exportStems writes a live heard image beside its stem (#1713)',
    () async {
      final heard = Float32List.fromList([.5, -.5, .5, -.5, .5, -.5, .5, -.5]);
      final engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]))
        ..seedHeard(0, 0, [heard]);
      final repository = rooted(engine);
      final dir = await repository.bundlePathOf('stems-heard');
      await repository.save(dir, settings: const SessionSettings());
      final out = '${tempDir.path}/stems';

      await rooted(FakeSessionEngine()).exportStems('stems-heard', out);

      final wav = WavCodec.decodeFloat32(
        File('$out/track0_lane0_L0_heard.wav').readAsBytesSync(),
      );
      expect(wav.channels, 2);
      expect(wav.samples, heard);
      expect(File('$out/track0_lane0_L0.wav').existsSync(), isTrue);

      // Re-recorded dry and exported again: the earlier heard stem goes.
      engine.seedHeard(0, 0, const []);
      await repository.save(dir, settings: const SessionSettings());
      await rooted(FakeSessionEngine()).exportStems('stems-heard', out);
      expect(File('$out/track0_lane0_L0_heard.wav').existsSync(), isFalse);
    },
  );

  test('an export scratch directory starts empty, lists the files written '
      'into it sorted, and is deleted with them', () {
    final repository = rooted(FakeSessionEngine());
    final scratch = repository.createExportScratch();
    expect(Directory(scratch).listSync(), isEmpty);
    File('$scratch/track1_lane0_L0.wav').writeAsBytesSync([1]);
    File('$scratch/track0_lane0_L0.wav').writeAsBytesSync([0]);
    Directory('$scratch/not-a-stem').createSync();

    expect(repository.exportedFiles(scratch), [
      'track0_lane0_L0.wav',
      'track1_lane0_L0.wav',
    ]);

    repository.deleteExportScratch(scratch);
    expect(Directory(scratch).existsSync(), isFalse);
    // Deleting it again is nothing.
    repository.deleteExportScratch(scratch);
  });

  test('exportStems refuses a missing bundle', () async {
    await expectLater(
      rooted(FakeSessionEngine()).exportStems('ghost', '${tempDir.path}/s'),
      throwsStateError,
    );
  });

  test('read rejects an invalid restored bar grid', () async {
    final dir = '${tempDir.path}/invalid-grid';
    Directory(dir).createSync();
    for (final bars in [-1, 0x7fffffff]) {
      final manifest = Session(
        sampleRate: 48000,
        channels: 1,
        baseLengthFrames: 0,
        tracks: const [],
        loopBars: bars,
      );
      File('$dir/${Session.manifestName}')
          .writeAsStringSync(jsonEncode(manifest.toJson()));
      await expectLater(
        repoFor(FakeSessionEngine()).read(dir),
        throwsFormatException,
      );
    }
  });

  test(
    'read rejects invalid or unsupported tempo before returning a rig',
    () async {
      final dir = '${tempDir.path}/invalid-tempo';
      Directory(dir).createSync();
      final file = File('$dir/${Session.manifestName}');
      for (final (bpm, source) in [
        (120.0, TempoSource.none),
        (0.0, TempoSource.manual),
        (29.0, TempoSource.tapped),
        (301.0, TempoSource.derived),
        (120.0, TempoSource.external),
      ]) {
        final manifest = Session(
          sampleRate: 48000,
          channels: 1,
          baseLengthFrames: 0,
          tracks: const [],
          tempoBpm: bpm,
          tempoSource: source,
        );
        file.writeAsStringSync(jsonEncode(manifest.toJson()));
        await expectLater(
          repoFor(FakeSessionEngine()).read(dir),
          throwsFormatException,
          reason: '$bpm / $source',
        );
      }
    },
  );

  test('open refuses a layer that is missing or cut short', () async {
    final dir = '${tempDir.path}/damaged-layer';
    final engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
    await repoFor(engine).save(dir, settings: const SessionSettings());
    final manifest = Session.fromJson(
      jsonDecode(File('$dir/${Session.manifestName}').readAsStringSync())
          as Map<String, dynamic>,
    );
    final layer = File(
      '$dir/${manifest.tracks.single.lanes.single.layers.single.file}',
    );

    layer.writeAsBytesSync(layer.readAsBytesSync().sublist(0, 50));
    await expectLater(
      repoFor(engine).open(dir),
      throwsA(
        isA<SessionAudioDamaged>().having(
          (e) => e.recordings,
          'recordings',
          hasLength(1),
        ),
      ),
    );

    layer.deleteSync();
    await expectLater(
      repoFor(engine).open(dir),
      throwsA(
        isA<SessionAudioDamaged>().having(
          (e) => e.recordings,
          'recordings',
          hasLength(1),
        ),
      ),
    );
  });

  test('open without tracks reads the setup alone, at any device rate and '
      'with its recordings missing (SEG-309)', () async {
    final source = FakeSessionEngine(sampleRate: 44100)
      ..tempoBpm = 136.5
      ..tempoSource = le.TempoSource.manual
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
    final dir = '${tempDir.path}/song';
    await repoFor(source).save(
      dir,
      name: 'Azizam',
      settings: const SessionSettings(
        tempoSource: TempoSource.manual,
        overdubDecay: 40,
      ),
    );
    for (final file in Directory(dir).listSync(recursive: true)) {
      if (file.path.endsWith('.wav')) file.deleteSync();
    }

    final (:bundle, :conversion) = await repoFor(FakeSessionEngine())
        .open(dir, withoutTracks: true);

    expect(conversion, isNull);
    expect(bundle.session.name, 'Azizam');
    expect(bundle.session.tempoBpm, 136.5);
    expect(bundle.session.overdubDecay, 40);
    expect(bundle.session.tracks, isEmpty);
    expect(bundle.laneStems, isEmpty);
  });

  test('read throws when the bundle is missing', () async {
    final engine = FakeSessionEngine();
    await expectLater(
      repoFor(engine).read('${tempDir.path}/does_not_exist'),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('read refuses a session saved at a different sample rate', () async {
    final source = FakeSessionEngine(sampleRate: 44100)
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
    final dir = '${tempDir.path}/sr';
    await repoFor(source).save(dir, settings: const SessionSettings());

    final target = FakeSessionEngine(); // 48000 Hz
    await expectLater(
      repoFor(target).read(dir),
      throwsA(isA<SessionSampleRateMismatch>()),
    );
  });

  test('save then read round-trips a single mono stem exactly', () async {
    final source = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([0.1, -0.2, 0.3, -0.4]));
    final dir = '${tempDir.path}/mono';
    await repoFor(source).save(dir, settings: const SessionSettings());

    final bundle = await repoFor(FakeSessionEngine()).read(dir);

    expect((await stemsOf(bundle.laneStems))[(0, 0)], [
      Float32List.fromList([0.1, -0.2, 0.3, -0.4]),
    ]);
  });

  group('save guard (#1198)', () {
    SessionRepository guardedRepo(AudioEngine engine, GuardRegistry guards) =>
        SessionRepository(
          engine: engine,
          clearPollInterval: Duration.zero,
          clearPollAttempts: 4,
          guards: guards,
          syncDirectory: (_) {},
        );

    test('a save is refused at its commit once a shutdown has begun, and '
        'leaves the bundle untouched', () async {
      final guards = GuardRegistry()
        ..enter(
          GuardKind.restart,
          const GuardScope.internal(),
          purpose: 'power off',
        );
      final engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final dir = '${tempDir.path}/refused';
      await expectLater(
        guardedRepo(
          engine,
          guards,
        ).save(dir, settings: const SessionSettings()),
        throwsA(
          isA<GuardRefused>().having(
            (e) => e.blockers.single.kind,
            'blocker',
            GuardKind.restart,
          ),
        ),
      );
      expect(Directory(dir).existsSync(), isFalse);
    });

    test('a save holds the guard on its bundle while it writes and releases '
        'it after', () async {
      final guards = GuardRegistry();
      final engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final repo = guardedRepo(engine, guards);
      final dir = '${tempDir.path}/held';
      final saving = repo.save(dir, settings: const SessionSettings());
      while (guards.active.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      final held = guards.active.single;
      expect(held.kind, GuardKind.sessionWrite);
      expect(held.scope, GuardScope.internal(item: dir));
      expect(held.purpose, SessionRepository.writePurpose);
      // The same bundle is refused; another bundle is not.
      expect(
        guards.blockers(GuardKind.sessionWrite, GuardScope.internal(item: dir)),
        [held],
      );
      expect(
        guards.blockers(
          GuardKind.sessionWrite,
          GuardScope.internal(item: '${tempDir.path}/other'),
        ),
        isEmpty,
      );
      await saving;
      expect(guards.active, isEmpty);
      expect(File('$dir/${Session.manifestName}').existsSync(), isTrue);
    });

    test('a failed write still releases the guard', () async {
      final guards = GuardRegistry();
      final engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      // A file where the bundle directory should be makes the write throw.
      final dir = '${tempDir.path}/blocked';
      File(dir).writeAsStringSync('x');
      await expectLater(
        guardedRepo(
          engine,
          guards,
        ).save(dir, settings: const SessionSettings()),
        throwsA(isA<FileSystemException>()),
      );
      expect(guards.active, isEmpty);
    });
  });
}

class _CommandSettlementEngine extends FakeSessionEngine {
  bool pendingCommands = false;
  bool reportsRunning = true;
  int reportedLoopBars = 0;
  int commandChecks = 0;
  int exports = 0;
  final List<double> snapshotTempos = [];

  @override
  bool get commandsSettled {
    commandChecks++;
    return !pendingCommands;
  }

  @override
  EngineSnapshot snapshot() {
    final source = super.snapshot();
    snapshotTempos.add(source.tempoBpm);
    return EngineSnapshot(
      isRunning: reportsRunning,
      sampleRate: source.sampleRate,
      bufferFrames: source.bufferFrames,
      framesProcessed: source.framesProcessed,
      xrunCount: source.xrunCount,
      inputRms: source.inputRms,
      inputPeak: source.inputPeak,
      outputRms: source.outputRms,
      latencyState: source.latencyState,
      measuredLatencyMs: source.measuredLatencyMs,
      masterLengthFrames: source.masterLengthFrames,
      tracks: source.tracks,
      tempoBpm: source.tempoBpm,
      tempoSource: source.tempoSource,
      tsNum: source.tsNum,
      tsDen: source.tsDen,
      loopBars: reportedLoopBars,
      looperMode: source.looperMode,
      primaryTrack: source.primaryTrack,
    );
  }

  @override
  Float32List exportLayer(int channel, int lane, int ordinal) {
    exports++;
    return super.exportLayer(channel, lane, ordinal);
  }
}

class _LayerAtSettlementEngine extends FakeSessionEngine {
  int commandChecks = 0;
  bool capturedInFlight = false;
  bool _lastLayerInFlight = false;

  @override
  bool get commandsSettled {
    commandChecks++;
    if (commandChecks == 1) layerInFlightPolls = 1;
    return true;
  }

  @override
  EngineSnapshot snapshot() {
    final value = super.snapshot();
    _lastLayerInFlight = value.tracks.first.layerInFlight;
    return value;
  }

  @override
  Float32List exportLayer(int channel, int lane, int ordinal) {
    capturedInFlight |= _lastLayerInFlight;
    return super.exportLayer(channel, lane, ordinal);
  }
}
