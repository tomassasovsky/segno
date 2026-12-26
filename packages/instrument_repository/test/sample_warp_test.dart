import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/sample_warp.dart';
import 'package:segno_engine/segno_engine.dart';

import 'helpers/warped_zone.dart';

void main() {
  const group = 'SampleWarpProperties/';
  final sample = LiveSample(
    channels: 1,
    sampleRate: 44100,
    int16: Int16List(44100),
    onsets: const [0, 11025, 22050],
  );

  InstrumentSampleWarp? warp(Map<String, StoredValue> stored) => warpOf(
    SampleZone(place: 'Samples/A.wav', values: warpSettings(stored)!),
    sample,
  );

  test('a zone that is not warped has no warp', () {
    expect(warpSettings(const {}), isEmpty);
    final off = warpStored()..['${group}IsWarped'] = const StoredValue('false');
    expect(warpSettings(off), isEmpty);
    expect(warp(off), isNull);
  });

  test("Beats plays the sample's own onsets, on its markers' beats", () {
    final beats = warp(warpStored(envelope: 40.625))!;
    expect(beats.mode, SampleWarpMode.beats);
    expect(beats.repeat, SampleWarpRepeat.forward);
    expect(beats.grid, 0);
    expect(beats.envelope, 0.40625);
    expect(beats.frames, [0, 22050]);
    expect(beats.beats, [0, 1]);
    expect(beats.onsets, [0, 11025, 22050]);
    expect(warp(warpStored(repeat: 0))!.repeat, SampleWarpRepeat.off);
    expect(warp(warpStored(repeat: 2))!.repeat, SampleWarpRepeat.backAndForth);
  });

  test('onsets set by hand replace them, those within the sample', () {
    final beats = warp(warpStored(onsets: [0, 0.25, 0.25, 0.5, 2]))!;
    expect(beats.onsets, [0, 11025, 22050]);
    expect(warp(warpStored(onsets: [0.1]))!.onsets, [4410]);
  });

  test('a grid is a length of beats, a bar by the time signature', () {
    expect(
      [for (var i = 0; i < 7; i++) warp(warpStored(resolution: i))!.grid],
      [4, 2, 1, 0.5, 0.25, 0.125, 0],
    );
    final waltz = warpStored(resolution: 0, numerator: 6, denominator: 8);
    expect(warp(waltz)!.grid, 3);
  });

  test('Re-Pitch plays; the other modes do not', () {
    expect(warp(warpStored(mode: 3))!.mode, SampleWarpMode.rePitch);
    for (final mode in [1, 2, 4, 5, 6]) {
      expect(warpSettings(warpStored(mode: mode)), isNull);
    }
  });

  test('a warp stored in part, or with markers out of order, is not read', () {
    expect(
      warpSettings(warpStored()..remove('${group}TransientLoopMode')),
      isNull,
    );
    expect(
      warpSettings(
        warpStored()
          ..['${group}WarpMarkers/WarpMarker.1/BeatTime'] = const StoredValue(
            'x',
          ),
      ),
      isNull,
    );
    expect(
      warpSettings(
        warpStored()..remove('${group}WarpMarkers/WarpMarker.1/BeatTime'),
      ),
      isNull,
    );
    expect(
      warpSettings(
        warpStored()
          ..['${group}WarpMarkers/WarpMarker.1/BeatTime'] = const StoredValue(
            '0',
          ),
      ),
      isNull,
    );
  });
}
