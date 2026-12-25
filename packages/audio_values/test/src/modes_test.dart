import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group(ClickMode, () {
    test('codes are the persisted integers and read back', () {
      expect([for (final m in ClickMode.values) m.code], [0, 1, 2, 3]);
      for (final mode in ClickMode.values) {
        expect(ClickMode.fromCode(mode.code), mode);
      }
    });

    test('an unknown code reads as off', () {
      expect(ClickMode.fromCode(4), ClickMode.off);
    });
  });

  group(LooperMode, () {
    test('codes are the persisted integers and read back', () {
      expect([for (final m in LooperMode.values) m.code], [0, 1, 2, 3, 4]);
      for (final mode in LooperMode.values) {
        expect(LooperMode.fromCode(mode.code), mode);
      }
    });

    test('an unknown code reads as multi', () {
      expect(LooperMode.fromCode(5), LooperMode.multi);
    });
  });

  // These map to the engine's values by name, so a renamed value would no
  // longer reach the engine.
  // Settings and the session manifest save these by name.
  test('ClickMode names are the persisted ones', () {
    expect(
      [for (final v in ClickMode.values) v.name],
      ['off', 'rec', 'recFirst', 'playRec'],
    );
  });

  test('LooperMode names are the persisted ones', () {
    expect(
      [for (final v in LooperMode.values) v.name],
      ['multi', 'sync', 'song', 'band', 'free'],
    );
  });

  test('GridDivision names are the persisted ones', () {
    expect(
      [for (final v in GridDivision.values) v.name],
      ['off', 'bar', 'half', 'quarter', 'eighth', 'sixteenth'],
    );
  });

  test('RecordTiming names are the persisted ones', () {
    expect(
      [for (final v in RecordTiming.values) v.name],
      [
        'immediately',
        'loopStart',
        'bar',
        'half',
        'quarter',
        'eighth',
        'sixteenth',
      ],
    );
  });

  test('PitchMode names are the persisted ones', () {
    expect(
      [for (final v in PitchMode.values) v.name],
      ['unchanged', 'followsSpeed'],
    );
  });

  test('MonitorThrough names are the persisted ones', () {
    expect(
      [for (final v in MonitorThrough.values) v.name],
      ['off', 'selected', 'armed', 'recording'],
    );
  });

  test('SpeedFactor names are the persisted ones', () {
    expect(
      [for (final v in SpeedFactor.values) v.name],
      ['half', 'normal', 'twice', 'fourfold', 'eightfold'],
    );
  });

  test('HistoryKind names are the persisted ones', () {
    expect(
      [for (final v in HistoryKind.values) v.name],
      ['layer', 'clear', 'peel', 'length', 'bounce'],
    );
  });

  test('TempoSource names are the ones the engine shares', () {
    expect(
      [for (final v in TempoSource.values) v.name],
      ['none', 'manual', 'tapped', 'derived', 'external'],
    );
  });

  test('BackingEnd names are the ones the engine shares', () {
    expect(
      [for (final v in BackingEnd.values) v.name],
      ['stop', 'repeat', 'next'],
    );
  });

  test('TrackState names are the ones the engine shares', () {
    expect(
      [for (final v in TrackState.values) v.name],
      ['empty', 'recording', 'overdubbing', 'playing', 'stopped'],
    );
  });

  test('EngineResult.isOk holds for ok alone', () {
    for (final result in EngineResult.values) {
      expect(result.isOk, result == EngineResult.ok);
    }
  });
}
