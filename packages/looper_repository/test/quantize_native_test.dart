@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;

/// One 4/4 bar at 120 BPM.
const _rate = 48000;
const _bar = 96000;

/// Where the loop's notes were played, in quarter notes: a little early or
/// late.
const _played = [0.04, 0.97, 2.03, 2.96];

/// Four short decaying notes.
Float32List _loop() {
  final out = Float32List(_bar);
  for (final beat in _played) {
    final from = (beat * _bar / 4).round();
    for (var i = 0; i < _rate ~/ 8; i++) {
      out[from + i] =
          0.5 * math.exp(-i / 900) * math.sin(2 * math.pi * 440 * i / _rate);
    }
  }
  return out;
}

void main() {
  late PumpedNativeEngine engine;
  late LooperRepository repository;
  late StreamController<void> ticks;

  setUp(() {
    engine = PumpedNativeEngine();
    ticks = StreamController<void>.broadcast(sync: true);
    repository = LooperRepository(engine: engine, ticker: ticks.stream);
    expect(
      repository.startEngine(
        const EngineConfig(
          sampleRate: _rate,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 4 * _bar,
        ),
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    expect(engine.importTrack(0, _loop()), le.EngineResult.ok);
    expect(engine.commitSession(_bar, loopBeats: 4), le.EngineResult.ok);
    expect(
      engine.restoreTempo(bpm: 120, source: le.TempoSource.manual),
      le.EngineResult.ok,
    );
    expect(engine.play(), le.EngineResult.ok);
    engine.pump(frames: 0);
  });
  tearDown(() async {
    await repository.dispose();
    await ticks.close();
  });

  /// Pumps one block and polls, so receipts and renders are collected.
  Future<void> step() async {
    engine.pump(frames: 256);
    ticks.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }

  /// The notes once [ready] says they are the ones waited for.
  Future<List<LoopNote>> notes(
    bool Function(List<LoopNote> notes) ready,
  ) async {
    for (var i = 0; i < 3000; i++) {
      final read = repository.readLoopNotes(0);
      if (read != null && ready(read)) return read;
      await step();
    }
    fail('the notes never came');
  }

  test("a loop's notes are heard where they were played, and on the beat "
      'once Quantize has moved them (SEG-306)', () async {
    final subscription = repository.looperState.listen((_) {});
    addTearDown(subscription.cancel);
    await step();
    final before = await notes((_) => true);
    expect(before, hasLength(4));
    for (final (i, note) in before.indexed) {
      expect(note.played * 4, closeTo(_played[i], 0.01));
      expect(note.heard, note.played);
    }

    expect(
      repository.setLoopQuantizeSettings(
        defaultValue: const LoopQuantize(LoopQuantizeNote.quarter),
        trackOverrides: const {},
      ),
      EngineResult.ok,
    );
    final after = await notes((notes) => notes.any((n) => n.heard != n.played));
    for (final (i, note) in after.indexed) {
      expect(note.played, before[i].played);
      expect(note.heard * 4, closeTo(i, 0.001));
    }
  });
}
