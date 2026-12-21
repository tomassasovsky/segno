import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno_engine/segno_engine.dart' hide EngineResult;
import 'package:segno_engine/segno_engine.dart' as le;

/// A mock engine whose release lane refuses the next few releases.
class _FullLaneEngine extends MockAudioEngine {
  int refuseReleases = 0;
  bool refuseStarts = false;

  @override
  le.EngineResult instrumentNoteOn({
    required int slot,
    required int origin,
    required int note,
    required int velocity,
  }) => refuseStarts
      ? le.EngineResult.capacity
      : super.instrumentNoteOn(
          slot: slot,
          origin: origin,
          note: note,
          velocity: velocity,
        );

  @override
  le.EngineResult instrumentRelease(int origin) {
    if (refuseReleases > 0) {
      refuseReleases--;
      return le.EngineResult.capacity;
    }
    return super.instrumentRelease(origin);
  }

  @override
  le.EngineResult instrumentSustain({
    required int slot,
    required int origin,
    required bool on,
  }) {
    if (on && refuseStarts) return le.EngineResult.capacity;
    if (!on && refuseReleases > 0) {
      refuseReleases--;
      return le.EngineResult.capacity;
    }
    return super.instrumentSustain(slot: slot, origin: origin, on: on);
  }
}

void main() {
  const pad = 6;
  const keys = 1;

  late _FullLaneEngine engine;
  late List<Instrument> instruments;
  late NoteDispatcher notes;

  Instrument instrument(String id, int slot, {ComputerKeys? computer}) =>
      Instrument(
        id: id,
        slot: slot,
        name: id,
        sound: const PatchSound(id: 'pad', params: [0, 0, 0]),
        keys: computer ?? const ComputerKeys(),
      );

  setUp(() {
    engine = _FullLaneEngine()
      ..start(MockAudioEngine().defaultConfig)
      ..setInstrument(slot: 0, patch: pad)
      ..setInstrument(slot: 1, patch: keys);
    instruments = [
      instrument('a', 0, computer: const ComputerKeys(enabled: true)),
      instrument(
        'b',
        1,
        computer: const ComputerKeys(
          enabled: true,
          mappings: [
            KeyMapping(key: 'a', notes: [48, 52, 55]),
          ],
        ),
      ),
    ];
    notes = NoteDispatcher(engine: engine, instruments: () => instruments);
  });

  List<int> voices() => engine.snapshot().instruments.voices;

  test('a press is one token; a chord sounds whole and ends together', () {
    final single = notes.press('a', const [60])!;
    final chord = notes.press('b', const [60, 64, 67, 71])!;
    expect(single, isNot(chord));
    expect(voices().take(2), [1, 4]);
    notes.release(chord);
    expect(voices().take(2), [1, 0]);
    expect(notes.press('nobody', const [60]), isNull);
  });

  test(
    'a computer key plays every instrument that maps it, repeats ignored',
    () {
      notes
        ..keyDown('A')
        ..keyDown('a'); // the repeat of a held key
      expect(voices().take(2), [1, 3]);
      expect(notes.keysDown, ['A']);
      notes.keyUp('a');
      expect(voices().take(2), [0, 0]);
      expect(notes.keyOwner('A')!.id, 'a');
      expect(notes.keyOwner('Q'), isNull);
    },
  );

  test('a key-up ends its notes even after the keys were turned off', () {
    notes.keyDown('A');
    instruments = [
      for (final i in instruments) i.copyWith(keys: const ComputerKeys()),
    ];
    notes
      ..keyDown('S') // nothing claims it now
      ..keyUp('A');
    expect(voices().take(2), [0, 0]);
  });

  test('losing focus lets go of every held key', () {
    notes
      ..keyDown('A')
      ..keyDown('S');
    expect(voices()[0], 2);
    notes.releaseAllKeys();
    expect(voices().take(2), [0, 0]);
    expect(notes.keysDown, isEmpty);
  });

  test('a control holds notes under its key until it lets go', () {
    expect(notes.holdNotes('pad1', 'a', const [60]), isTrue);
    expect(notes.isHeld('pad1'), isTrue);
    expect(voices()[0], 1);
    expect(notes.holdNotes('pad1', 'a', const [64]), isTrue); // keeps 60
    expect(voices()[0], 1);
    notes
      ..letGo('pad1')
      ..letGo('pad1'); // nothing left to end
    expect(notes.isHeld('pad1'), isFalse);
    expect(voices()[0], 0);
  });

  test('a hold that cannot start is not held', () {
    expect(notes.holdNotes('pad', 'nobody', const [60]), isFalse);
    expect(notes.holdNotes('pad', 'a', const []), isFalse);
    expect(notes.holdSustain('pad', 'nobody'), isFalse);
    engine.refuseStarts = true;
    expect(notes.holdNotes('pad', 'a', const [60]), isFalse);
    expect(notes.holdSustain('pad', 'a'), isFalse);
    expect(notes.isHeld('pad'), isFalse);
  });

  test('letGoWhere ends only the holds it accepts', () {
    notes
      ..holdNotes('pad1', 'a', const [60])
      ..holdNotes('pad2', 'b', const [60, 64])
      ..letGoWhere((_, instrument) => instrument == 'a');
    expect(voices().take(2), [0, 2]);
    expect(notes.isHeld('pad2'), isTrue);
  });

  test('sustain holds a released note until its control lets go', () {
    expect(notes.holdSustain('pedal', 'a'), isTrue);
    expect(notes.sustainedSlots, {0});
    final t = notes.press('a', const [60])!;
    notes.release(t);
    expect(voices()[0], 1);
    expect(notes.holdSustain('pedal', 'a'), isTrue); // already held
    notes.letGo('pedal');
    expect(voices()[0], 0);
    expect(notes.sustainedSlots, isEmpty);
  });

  test('a release the lane cannot take is retried until accepted', () {
    final t = notes.press('a', const [60])!;
    notes.holdSustain('pedal', 'b');
    engine.refuseReleases = 3;
    notes
      ..release(t)
      ..letGo('pedal');
    expect(notes.owedReleases, 2);
    expect(voices()[0], 1);
    notes.retry(); // one more refusal, then both land
    expect(notes.owedReleases, 1);
    notes.retry();
    expect(notes.owedReleases, 0);
    expect(voices()[0], 0);
    expect(engine.simulatedSustain(1), isEmpty);
  });

  test('a reset drops held keys, holds and owed releases', () {
    notes
      ..keyDown('A')
      ..holdNotes('pad', 'a', const [62])
      ..holdSustain('pedal', 'a');
    engine.refuseReleases = 1;
    notes
      ..release(99)
      ..reset();
    expect(notes.keysDown, isEmpty);
    expect(notes.isHeld('pad'), isFalse);
    expect(notes.owedReleases, 0);
    notes.keyUp('A'); // nothing left to release
  });

  test('tokens wrap within 31 bits', () {
    final first = notes.press('a', const [60])!;
    expect(first, greaterThan(0));
    expect(first, lessThanOrEqualTo(0x7fffffff));
  });
}
