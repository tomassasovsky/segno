import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart';

void main() {
  group('draining tails (#1733)', () {
    test('the native masks read by owner, channel and lane', () {
      final snap = calloc<le_snapshot>();
      addTearDown(() => calloc.free(snap));
      snap.ref.fx_draining_monitor[2] = 5;
      snap.ref.fx_draining_lane[1][3] = 1 << 63;
      snap.ref.fx_draining_track[7] = 2;
      snap.ref.fx_draining_all_tracks = 8;
      snap.ref.fx_draining_output[15] = 16;
      final draining = EngineSnapshot.fromNative(snap.ref, const []).fxDraining;
      expect(draining.mask(FxOwner.monitor, channel: 2), 5);
      expect(draining.mask(FxOwner.lane, channel: 1, lane: 3), 1 << 63);
      expect(draining.mask(FxOwner.lane, channel: 1), 0);
      expect(draining.mask(FxOwner.track, channel: 7), 2);
      expect(draining.mask(FxOwner.allTracks), 8);
      expect(draining.mask(FxOwner.output, channel: 15), 16);
      expect(draining.mask(FxOwner.monitor), 0);
    });

    test('a snapshot with nothing draining reads none, and equal masks are '
        'equal', () {
      final snap = calloc<le_snapshot>();
      addTearDown(() => calloc.free(snap));
      expect(
        EngineSnapshot.fromNative(snap.ref, const []).fxDraining,
        FxDraining.none,
      );
      final a = FxDraining(const {(FxOwner.track, 0, 0): 1});
      final b = FxDraining(const {
        (FxOwner.track, 0, 0): 1,
        (FxOwner.output, 0, 0): 0,
      });
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(FxDraining.none));
      expect(
        const EngineSnapshot.initial().copyWith(fxDraining: a).fxDraining,
        a,
      );
    });
  });

  test('lifecycle copy keeps confirmed mix meters and capture arm facts', () {
    final original = const EngineSnapshot.initial().copyWith(
      mixRevision: 73,
      inputPeaks: [.1],
      monitorPeaks: [.2],
      outputPeaks: [.3, .4],
      perfOutputLevel: .6,
      perfOutputMuted: true,
      perfCaptureMask: 12,
      perfOutputEnabledMask: 28,
    );
    final copy = original.copyWith(isRunning: true, devicePresent: true);
    expect(copy.mixRevision, 73);
    expect(copy.inputPeaks, [.1]);
    expect(copy.monitorPeaks, [.2]);
    expect(copy.outputPeaks, [.3, .4]);
    expect(copy.perfOutputLevel, .6);
    expect(copy.perfOutputMuted, isTrue);
    expect(copy.perfCaptureMask, 12);
    expect(copy.perfOutputEnabledMask, 28);
    expect(copy.copyWith(isRunning: false, devicePresent: false), original);
  });

  group('LatencyState.fromCode', () {
    test('maps each known code', () {
      expect(LatencyState.fromCode(0), LatencyState.idle);
      expect(LatencyState.fromCode(1), LatencyState.measuring);
      expect(LatencyState.fromCode(2), LatencyState.done);
      expect(LatencyState.fromCode(3), LatencyState.timeout);
    });

    test('falls back to idle for unknown codes', () {
      expect(LatencyState.fromCode(99), LatencyState.idle);
      expect(LatencyState.fromCode(-7), LatencyState.idle);
    });
  });

  group('EngineSnapshot.initial', () {
    test('represents a never-started engine', () {
      const snapshot = EngineSnapshot.initial();
      expect(snapshot.isRunning, isFalse);
      expect(snapshot.devicePresent, isFalse);
      expect(snapshot.sampleRate, 0);
      expect(snapshot.framesProcessed, 0);
      expect(snapshot.latencyState, LatencyState.idle);
      expect(snapshot.measuredLatencyMs, -1);
      expect(snapshot.masterGain, 1);
      expect(snapshot.latencyRequest, 0);
      expect(snapshot.isPerfArmed, isFalse);
      expect(snapshot.perfFrames, 0);
      expect(snapshot.perfOverruns, 0);
      expect(snapshot.perfZeroFilledFrames, 0);
      // Input clip (S2) default: nothing HOT.
      expect(snapshot.inputClipMask, 0);
      // Tempo grid + click/count-in (A1/A2) grid-off defaults.
      expect(snapshot.tempoBpm, 0);
      expect(snapshot.tempoSource, TempoSource.none);
      expect(snapshot.tsNum, 4);
      expect(snapshot.tsDen, 4);
      expect(snapshot.syncTempo, isTrue);
      expect(snapshot.quantizeDiv, GridDivision.off);
      expect(snapshot.loopBars, 0);
      expect(snapshot.currentBeat, 0);
      expect(snapshot.clickMode, ClickMode.off);
      expect(snapshot.clickMask, 0);
      expect(snapshot.clickVolume, 1);
      // The per-channel meter lists (slice 3) hold one entry per channel the
      // device has, so with no device open they are empty.
      expect(snapshot.inputPeaks, isEmpty);
      expect(snapshot.monitorPeaks, isEmpty);
      expect(snapshot.outputPeaks, isEmpty);
      expect(snapshot.countInBars, 0);
      expect(snapshot.countingIn, isFalse);
      expect(snapshot.countInBeatsLeft, 0);
      // Looper mode (B2a) default.
      expect(snapshot.looperMode, LooperMode.multi);
    });
  });

  group('channel constants', () {
    test('kMaxChannels mirrors the native ceiling', () {
      expect(kMaxChannels, LE_MAX_CHANNELS);
    });

    test('every openable input and instrument can be monitored', () {
      expect(kMaxMonitoredInputs, LE_MAX_MONITORED_INPUTS);
      expect(kMaxMonitoredInputs, kMaxChannels + LE_MAX_INSTRUMENTS);
    });
  });

  group('TempoSource.fromCode', () {
    test('maps each known code', () {
      expect(TempoSource.fromCode(0), TempoSource.none);
      expect(TempoSource.fromCode(1), TempoSource.manual);
      expect(TempoSource.fromCode(2), TempoSource.tapped);
      expect(TempoSource.fromCode(3), TempoSource.derived);
      expect(TempoSource.fromCode(4), TempoSource.external);
    });

    test('falls back to none for unknown codes', () {
      expect(TempoSource.fromCode(99), TempoSource.none);
      expect(TempoSource.fromCode(-1), TempoSource.none);
    });
  });

  group('LaneSource', () {
    test('maps the native source codes (#1713)', () {
      expect(LaneSource.fromCode(0), LaneSource.heard);
      expect(LaneSource.fromCode(1), LaneSource.clean);
      expect(LaneSource.heard.code, 0);
      expect(LaneSource.clean.code, 1);
    });

    test('reads an unknown code as the default, heard', () {
      expect(LaneSource.fromCode(7), LaneSource.heard);
    });
  });

  group('GridDivision', () {
    test('fromCode maps each known code', () {
      expect(GridDivision.fromCode(0), GridDivision.off);
      expect(GridDivision.fromCode(1), GridDivision.bar);
      expect(GridDivision.fromCode(2), GridDivision.half);
      expect(GridDivision.fromCode(3), GridDivision.quarter);
      expect(GridDivision.fromCode(4), GridDivision.eighth);
      expect(GridDivision.fromCode(5), GridDivision.sixteenth);
    });

    test('falls back to off for unknown codes', () {
      expect(GridDivision.fromCode(99), GridDivision.off);
      expect(GridDivision.fromCode(-1), GridDivision.off);
    });

    test('code round-trips through fromCode for every value', () {
      for (final div in GridDivision.values) {
        expect(GridDivision.fromCode(div.code), div);
      }
    });

    test('code matches the native le_grid_div integer values', () {
      expect(GridDivision.off.code, 0);
      expect(GridDivision.bar.code, 1);
      expect(GridDivision.half.code, 2);
      expect(GridDivision.quarter.code, 3);
      expect(GridDivision.eighth.code, 4);
      expect(GridDivision.sixteenth.code, 5);
    });
  });

  group('RecordTiming', () {
    test('maps the persisted choice to its gate and musical division', () {
      const choices = [
        (0, 'immediately', RecordTiming.immediately, false, GridDivision.off),
        (1, 'loopStart', RecordTiming.loopStart, true, GridDivision.off),
        (2, 'bar', RecordTiming.bar, true, GridDivision.bar),
        (3, 'half', RecordTiming.half, true, GridDivision.half),
        (4, 'quarter', RecordTiming.quarter, true, GridDivision.quarter),
        (5, 'eighth', RecordTiming.eighth, true, GridDivision.eighth),
        (6, 'sixteenth', RecordTiming.sixteenth, true, GridDivision.sixteenth),
      ];
      for (final (code, name, timing, gate, division) in choices) {
        expect(RecordTiming.fromCode(code), timing);
        expect(RecordTiming.fromName(name), timing);
        expect(timing.code, code);
        expect(timing.quantize, gate);
        expect(timing.division, division);
        expect(RecordTiming.of(quantize: gate, division: division), timing);
      }
      expect(
        RecordTiming.of(quantize: false, division: GridDivision.bar),
        RecordTiming.immediately,
      );
    });

    test('unknown or absent persisted choices have no override', () {
      for (final code in [null, -1, 7, 999]) {
        expect(RecordTiming.fromCode(code), isNull);
      }
      for (final name in [null, '', 'unknown']) {
        expect(RecordTiming.fromName(name), isNull);
      }
    });
  });

  group('ClickMode', () {
    test('fromCode maps each known code', () {
      expect(ClickMode.fromCode(0), ClickMode.off);
      expect(ClickMode.fromCode(1), ClickMode.rec);
      expect(ClickMode.fromCode(2), ClickMode.recFirst);
      expect(ClickMode.fromCode(3), ClickMode.playRec);
    });

    test('falls back to off for unknown codes', () {
      expect(ClickMode.fromCode(99), ClickMode.off);
      expect(ClickMode.fromCode(-1), ClickMode.off);
    });

    test('code round-trips through fromCode for every value', () {
      for (final mode in ClickMode.values) {
        expect(ClickMode.fromCode(mode.code), mode);
      }
    });

    test('code matches the native le_click_mode integer values', () {
      expect(ClickMode.off.code, 0);
      expect(ClickMode.rec.code, 1);
      expect(ClickMode.recFirst.code, 2);
      expect(ClickMode.playRec.code, 3);
    });
  });

  group('LooperMode', () {
    test('fromCode maps each known code', () {
      expect(LooperMode.fromCode(0), LooperMode.multi);
      expect(LooperMode.fromCode(1), LooperMode.sync);
      expect(LooperMode.fromCode(2), LooperMode.song);
      expect(LooperMode.fromCode(3), LooperMode.band);
      expect(LooperMode.fromCode(4), LooperMode.free);
    });

    test('falls back to multi for unknown codes', () {
      expect(LooperMode.fromCode(99), LooperMode.multi);
      expect(LooperMode.fromCode(-1), LooperMode.multi);
    });

    test('code round-trips through fromCode for every value', () {
      for (final mode in LooperMode.values) {
        expect(LooperMode.fromCode(mode.code), mode);
      }
    });

    test('code matches the native le_looper_mode integer values', () {
      expect(LooperMode.multi.code, 0);
      expect(LooperMode.sync.code, 1);
      expect(LooperMode.song.code, 2);
      expect(LooperMode.band.code, 3);
      expect(LooperMode.free.code, 4);
    });
  });

  group('record settings snapshots', () {
    test(
      'track native sentinels differ from explicit false, off, and zero',
      () {
        final ptr = calloc<le_track_snapshot>();
        addTearDown(() => calloc.free(ptr));
        ptr.ref
          ..quantize_override = -1
          ..quantize_div_override = -1
          ..overdub_feedback_override = -1;
        final inherited = TrackSnapshot.fromNative(ptr.ref);
        expect(inherited.quantizeOverride, isNull);
        expect(inherited.quantizeDivOverride, isNull);
        expect(inherited.overdubFeedbackOverride, isNull);
        expect(const TrackSnapshot.empty().quantizeOverride, isNull);
        expect(const TrackSnapshot.empty().quantizeDivOverride, isNull);
        expect(const TrackSnapshot.empty().overdubFeedbackOverride, isNull);

        ptr.ref.quantize_override = 0;
        final gate = TrackSnapshot.fromNative(ptr.ref);
        expect(gate.quantizeOverride, isFalse);
        expect(gate, isNot(inherited));
        ptr.ref.quantize_override = -1;
        ptr.ref.quantize_div_override = 0;
        final division = TrackSnapshot.fromNative(ptr.ref);
        expect(division.quantizeDivOverride, GridDivision.off);
        expect(division, isNot(inherited));
        ptr.ref.quantize_div_override = -1;
        ptr.ref.overdub_feedback_override = 0;
        final feedback = TrackSnapshot.fromNative(ptr.ref);
        expect(feedback.overdubFeedbackOverride, 0);
        expect(feedback, isNot(inherited));
        expect(feedback, TrackSnapshot.fromNative(ptr.ref));
        expect(feedback.hashCode, TrackSnapshot.fromNative(ptr.ref).hashCode);
      },
    );

    test('a waiting start or stop is projected and compared', () {
      final ptr = calloc<le_track_snapshot>();
      addTearDown(() => calloc.free(ptr));
      expect(TrackSnapshot.fromNative(ptr.ref).wait, isNull);
      expect(const TrackSnapshot.empty().wait, isNull);
      for (final (code, wait) in [
        (1, TrackWait.start),
        (2, TrackWait.end),
        (3, TrackWait.fade),
      ]) {
        ptr.ref.transport_wait = code;
        ptr.ref.transport_wait_progress = 0.25;
        final snapshot = TrackSnapshot.fromNative(ptr.ref);
        expect(snapshot.wait, wait);
        expect(snapshot.waitProgress, 0.25);
        ptr.ref.transport_wait_progress = 0.5;
        expect(TrackSnapshot.fromNative(ptr.ref), isNot(snapshot));
        ptr.ref
          ..transport_wait_progress = 0.25
          ..transport_wait_frames = 40;
        expect(TrackSnapshot.fromNative(ptr.ref).waitFrames, 40);
        expect(TrackSnapshot.fromNative(ptr.ref), isNot(snapshot));
        ptr.ref.transport_wait_frames = 0;
      }
    });

    test('peel depth is projected from the native field and compared', () {
      final ptr = calloc<le_track_snapshot>();
      addTearDown(() => calloc.free(ptr));
      ptr.ref
        ..quantize_override = -1
        ..quantize_div_override = -1
        ..overdub_feedback_override = -1
        ..undo_depth = 3
        ..peel_depth = 2;
      final peelable = TrackSnapshot.fromNative(ptr.ref);
      expect(peelable.undoDepth, 3);
      expect(peelable.peelDepth, 2);
      expect(const TrackSnapshot.empty().peelDepth, 0);
      ptr.ref.peel_depth = 0;
      final peeled = TrackSnapshot.fromNative(ptr.ref);
      expect(peeled.peelDepth, 0);
      expect(peeled, isNot(peelable));
      expect(peeled.hashCode, isNot(peelable.hashCode));
    });

    test(
      'speed and head rate are projected from the native fields (#1179)',
      () {
        final snap = calloc<le_snapshot>();
        final track = calloc<le_track_snapshot>();
        addTearDown(
          () => calloc
            ..free(snap)
            ..free(track),
        );
        expect(const EngineSnapshot.initial().speed, SpeedFactor.normal);
        expect(const TrackSnapshot.empty().headRate, 1);
        final unconfigured = EngineSnapshot.fromNative(snap.ref, const []);
        expect(unconfigured.speed, SpeedFactor.normal); // 0/0 before configure
        for (final factor in SpeedFactor.values) {
          snap.ref
            ..speed_numer = factor.numer
            ..speed_denom = factor.denom;
          final projected = EngineSnapshot.fromNative(snap.ref, const []);
          expect(projected.speed, factor);
          expect(projected == unconfigured, factor == SpeedFactor.normal);
          expect(projected.copyWith().speed, factor);
        }
        expect(SpeedFactor.fromRatio(0, 0), SpeedFactor.normal);
        expect(() => SpeedFactor.fromRatio(3, 1), throwsArgumentError);
        expect(() => SpeedFactor.fromRatio(1, 0), throwsArgumentError);
        track.ref
          ..quantize_override = -1
          ..quantize_div_override = -1
          ..overdub_feedback_override = -1
          ..head_rate_milli = 500;
        final half = TrackSnapshot.fromNative(track.ref);
        expect(half.headRate, 0.5);
        track.ref.head_rate_milli = 8000;
        final eight = TrackSnapshot.fromNative(track.ref);
        expect(eight.headRate, 8);
        expect(eight, isNot(half));
        expect(eight.hashCode, isNot(half.hashCode));
      },
    );

    test('transpose and its bypass are projected from the native fields '
        '(#1179)', () {
      final snap = calloc<le_snapshot>();
      final track = calloc<le_track_snapshot>();
      addTearDown(
        () => calloc
          ..free(snap)
          ..free(track),
      );
      expect(const EngineSnapshot.initial().transposeBypass, isFalse);
      expect(const TrackSnapshot.empty().transpose, (stored: 0, effective: 0));
      final live = EngineSnapshot.fromNative(snap.ref, const []);
      snap.ref.transpose_bypass = 1;
      final bypassed = EngineSnapshot.fromNative(snap.ref, const []);
      expect(live.transposeBypass, isFalse);
      expect(bypassed.transposeBypass, isTrue);
      expect(bypassed, isNot(live));
      expect(bypassed.hashCode, isNot(live.hashCode));
      expect(live.copyWith(transposeBypass: true), bypassed);
      expect(bypassed.copyWith().transposeBypass, isTrue);
      track.ref
        ..quantize_override = -1
        ..quantize_div_override = -1
        ..overdub_feedback_override = -1
        ..transpose_st = 7;
      // Stored but not sounding yet: the render is pending.
      final pending = TrackSnapshot.fromNative(track.ref);
      expect(pending.transpose, (stored: 7, effective: 0));
      track.ref.transpose_effective_st = 7;
      final landed = TrackSnapshot.fromNative(track.ref);
      expect(landed.transpose, (stored: 7, effective: 7));
      expect(landed, isNot(pending));
      expect(landed.hashCode, isNot(pending.hashCode));
      track.ref.transpose_st = -12;
      track.ref.transpose_effective_st = -12;
      expect(TrackSnapshot.fromNative(track.ref).transpose, (
        stored: -12,
        effective: -12,
      ));
    });

    test('sync divisor is projected from the native field and compared', () {
      final ptr = calloc<le_track_snapshot>();
      addTearDown(() => calloc.free(ptr));
      ptr.ref
        ..quantize_override = -1
        ..quantize_div_override = -1
        ..overdub_feedback_override = -1
        ..multiple = 1
        ..sync_divisor = 4;
      final division = TrackSnapshot.fromNative(ptr.ref);
      expect(division.syncDivisor, 4);
      expect(const TrackSnapshot.empty().syncDivisor, 0);
      ptr.ref.sync_divisor = 0;
      final whole = TrackSnapshot.fromNative(ptr.ref);
      expect(whole.syncDivisor, 0);
      expect(whole, isNot(division));
      expect(whole.hashCode, isNot(division.hashCode));
    });

    test('the Song queue is projected from the native fields (#1077)', () {
      final snap = calloc<le_snapshot>();
      addTearDown(() => calloc.free(snap));
      const initial = EngineSnapshot.initial();
      expect(initial.songQueuedTrack, -1);
      expect(initial.songQueueProgress, 0);
      snap.ref
        ..song_queued_track = -1
        ..song_queue_progress = 0;
      final none = EngineSnapshot.fromNative(snap.ref, const []);
      expect(none.songQueuedTrack, -1);
      expect(none.songQueueProgress, 0);
      snap.ref
        ..song_queued_track = 5
        ..song_queue_progress = 0.25;
      final queued = EngineSnapshot.fromNative(snap.ref, const []);
      expect(queued.songQueuedTrack, 5);
      expect(queued.songQueueProgress, 0.25);
      expect(queued, isNot(none));
      expect(queued.hashCode, isNot(none.hashCode));
      expect(
        none.copyWith(songQueuedTrack: 5, songQueueProgress: 0.25),
        queued,
      );
      expect(queued.copyWith(songQueueProgress: 0.5), isNot(queued));
      expect(initial.songLastSection, -1);
      snap.ref.song_last_section = 3;
      final last = EngineSnapshot.fromNative(snap.ref, const []);
      expect(last.songLastSection, 3);
      expect(last, isNot(queued));
      expect(queued.copyWith(songLastSection: 3), last);
      // A waiting Record (#1323).
      expect(initial.songQueueRecord, isFalse);
      expect(last.songQueueRecord, isFalse);
      snap.ref.song_queue_record = 1;
      final record = EngineSnapshot.fromNative(snap.ref, const []);
      expect(record.songQueueRecord, isTrue);
      expect(record, isNot(last));
      expect(record.hashCode, isNot(last.hashCode));
      expect(last.copyWith(songQueueRecord: true), record);
    });

    test('tempo follow and pitch are projected from the native fields '
        '(#1179)', () {
      final snap = calloc<le_snapshot>();
      final track = calloc<le_track_snapshot>();
      addTearDown(
        () => calloc
          ..free(snap)
          ..free(track),
      );
      const initial = EngineSnapshot.initial();
      expect(initial.followTempo, isFalse);
      expect(initial.tempoFollow, TempoFollowState.free);
      expect(initial.pitchMode, PitchMode.unchanged);
      expect(initial.recordedTempoBpm, 0);
      final base = EngineSnapshot.fromNative(snap.ref, const []);
      snap.ref
        ..recorded_tempo_bpm = 120
        ..recorded_length_frames = 16000
        ..follow_tempo = 1
        ..tempo_follow = 1
        ..pitch_follows_speed = 1;
      final set = EngineSnapshot.fromNative(snap.ref, const []);
      expect(set.recordedTempoBpm, 120);
      expect(set.recordedLengthFrames, 16000);
      expect(set.followTempo, isTrue);
      expect(set.tempoFollow, TempoFollowState.retimes);
      expect(set.pitchMode, PitchMode.followsSpeed);
      expect(set, isNot(base));
      expect(set.hashCode, isNot(base.hashCode));
      expect(
        base.copyWith(pitchMode: PitchMode.followsSpeed).pitchMode,
        PitchMode.followsSpeed,
      );
      expect(base.copyWith(recordedLengthFrames: 8000), isNot(base));
      for (final (code, state) in [
        (0, TempoFollowState.free),
        (2, TempoFollowState.noGrid),
        (3, TempoFollowState.noFollower),
        (4, TempoFollowState.busy),
        (99, TempoFollowState.busy),
      ]) {
        expect(TempoFollowState.fromCode(code), state);
      }
      track.ref
        ..quantize_override = -1
        ..quantize_div_override = -1
        ..overdub_feedback_override = -1
        ..follow_override = -1
        ..pitch_override = -1;
      final inherit = TrackSnapshot.fromNative(track.ref);
      expect(inherit.followTempoOverride, isNull);
      expect(inherit.pitchModeOverride, isNull);
      track.ref
        ..follow_override = 0
        ..pitch_override = 1
        ..pitch_effective_cents = -498
        ..span_frames = 21333;
      final own = TrackSnapshot.fromNative(track.ref);
      expect(own.spanFrames, 21333);
      expect(own.followTempoOverride, isFalse);
      expect(own.pitchModeOverride, PitchMode.followsSpeed);
      expect(own.pitchEffectiveCents, -498);
      expect(own, isNot(inherit));
      expect(own.hashCode, isNot(inherit.hashCode));
      track.ref
        ..follow_override = 1
        ..pitch_override = 0;
      final other = TrackSnapshot.fromNative(track.ref);
      expect(other.followTempoOverride, isTrue);
      expect(other.pitchModeOverride, PitchMode.unchanged);
    });

    test('global native record settings each participate in equality', () {
      final ptr = calloc<le_snapshot>();
      addTearDown(() => calloc.free(ptr));
      ptr.ref.overdub_feedback = 1;
      final baseline = EngineSnapshot.fromNative(ptr.ref, const []);
      expect(baseline.quantize, isFalse);
      expect(baseline.autoRecord, isFalse);
      expect(baseline.overdubFeedback, 1);
      expect(const EngineSnapshot.initial().quantize, isFalse);
      expect(const EngineSnapshot.initial().autoRecord, isFalse);
      expect(const EngineSnapshot.initial().overdubFeedback, 1);
      ptr.ref.quantize = 1;
      final quantize = EngineSnapshot.fromNative(ptr.ref, const []);
      expect(quantize.quantize, isTrue);
      expect(quantize, isNot(baseline));
      ptr.ref.quantize = 0;
      ptr.ref.auto_record = 1;
      final autoRecord = EngineSnapshot.fromNative(ptr.ref, const []);
      expect(autoRecord.autoRecord, isTrue);
      expect(autoRecord, isNot(baseline));
      ptr.ref.auto_record = 0;
      ptr.ref.overdub_feedback = 0.25;
      final feedback = EngineSnapshot.fromNative(ptr.ref, const []);
      expect(feedback.overdubFeedback, 0.25);
      expect(feedback, isNot(baseline));
      expect(feedback, EngineSnapshot.fromNative(ptr.ref, const []));
      expect(
        feedback.hashCode,
        EngineSnapshot.fromNative(ptr.ref, const []).hashCode,
      );
    });
  });

  group('TrackSnapshot.fromNative', () {
    test('projects every native track field', () {
      final ptr = calloc<le_track_snapshot>();
      try {
        ptr.ref
          ..state = 3
          ..volume = 0.75
          ..muted = 1
          ..length_frames = 96000
          ..multiple = 2
          ..undo_depth = 1
          ..redo_depth = 2
          ..rms = 0.4
          ..peak = 0.6
          ..input_mask = 0x2
          ..output_mask = 0x5
          ..length_preset_bars = 8
          ..settled_take_id = 4
          ..position_frames = 24000
          ..capture_frames = 3000
          ..capture_target_frames = 8000
          ..pending = 1
          ..pending_trigger = 2
          ..quantize_override = 1
          ..quantize_div_override = 4
          ..overdub_feedback_override = 0.625
          ..solo = 1
          ..peak_l = 0.7
          ..peak_r = 0.35;

        final track = TrackSnapshot.fromNative(ptr.ref);
        expect(track.state, TrackState.playing);
        expect(track.volume, closeTo(0.75, 1e-6));
        expect(track.muted, isTrue);
        expect(track.lengthFrames, 96000);
        expect(track.multiple, 2);
        expect(track.undoDepth, 1);
        expect(track.redoDepth, 2);
        expect(track.rms, closeTo(0.4, 1e-6));
        expect(track.peak, closeTo(0.6, 1e-6));
        expect(track.inputMask, 0x2);
        expect(track.outputMask, 0x5);
        expect(track.lengthPresetBars, 8);
        expect(track.settledTakeId, 4);
        expect(track.positionFrames, 24000);
        expect(track.captureFrames, 3000);
        expect(track.captureTargetFrames, 8000);
        expect(track.pending, isTrue);
        expect(track.pendingTrigger, 2);
        expect(track.quantizeOverride, isTrue);
        expect(track.quantizeDivOverride, GridDivision.eighth);
        expect(track.overdubFeedbackOverride, 0.625);
        // Mixer facts (slice 3) trailing fields.
        expect(track.solo, isTrue);
        expect(track.peakL, closeTo(0.7, 1e-6));
        expect(track.peakR, closeTo(0.35, 1e-6));
        // No lanes supplied => empty list, so the derived count is 0.
        expect(track.lanes, isEmpty);
        expect(track.laneCount, 0);
      } finally {
        calloc.free(ptr);
      }
    });

    test('retains the unarmed native trigger sentinel', () {
      final ptr = calloc<le_track_snapshot>();
      try {
        ptr.ref.pending_trigger = -1;
        final track = TrackSnapshot.fromNative(ptr.ref);
        expect(track.pending, isFalse);
        expect(track.pendingTrigger, -1);
      } finally {
        calloc.free(ptr);
      }
    });

    test('carries the lanes passed alongside the native struct', () {
      final ptr = calloc<le_track_snapshot>();
      try {
        const lanes = [
          LaneSnapshot(
            inputChannel: 0,
            outputMask: 0x3,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            rms: 0.2,
            peak: 0.3,
          ),
          LaneSnapshot(
            inputChannel: 1,
            outputMask: 0x1,
            volume: 0.5,
            muted: true,
            lengthFrames: 48000,
            rms: 0,
            peak: 0,
          ),
        ];

        final track = TrackSnapshot.fromNative(ptr.ref, lanes);
        expect(track.lanes, lanes);
        expect(track.lanes.first.inputChannel, 0);
        expect(track.lanes[1].muted, isTrue);
        // laneCount derives from the supplied lanes.
        expect(track.laneCount, 2);
      } finally {
        calloc.free(ptr);
      }
    });

    test('maps every TrackState code', () {
      expect(TrackState.fromCode(0), TrackState.empty);
      expect(TrackState.fromCode(1), TrackState.recording);
      expect(TrackState.fromCode(2), TrackState.overdubbing);
      expect(TrackState.fromCode(3), TrackState.playing);
      expect(TrackState.fromCode(4), TrackState.stopped);
      expect(TrackState.fromCode(99), TrackState.empty);
    });
  });

  group('TrackSnapshot value semantics', () {
    TrackSnapshot build({
      int inputMask = 0x1,
      int outputMask = 0x3,
      int positionFrames = 0,
      bool pending = false,
      int pendingTrigger = -1,
      bool solo = false,
      double peakL = 0,
      double peakR = 0,
    }) => TrackSnapshot(
      state: TrackState.playing,
      volume: 0.5,
      muted: false,
      lengthFrames: 100,
      undoDepth: 0,
      rms: 0.1,
      peak: 0.2,
      inputMask: inputMask,
      outputMask: outputMask,
      positionFrames: positionFrames,
      pending: pending,
      pendingTrigger: pendingTrigger,
      solo: solo,
      peakL: peakL,
      peakR: peakR,
    );

    test('equal tracks are equal and share a hashCode', () {
      expect(build(), equals(build()));
      expect(build().hashCode, build().hashCode);
    });

    test('empty track is not soloed and sends nothing', () {
      const track = TrackSnapshot.empty();
      expect(track.solo, isFalse);
      expect(track.peakL, 0);
      expect(track.peakR, 0);
    });

    test('solo and the post-fader peaks break equality', () {
      expect(build(), isNot(equals(build(solo: true))));
      expect(build(), isNot(equals(build(peakL: 0.5))));
      expect(build(), isNot(equals(build(peakR: 0.5))));
    });

    test('a differing input or output mask breaks equality', () {
      expect(build(), isNot(equals(build(inputMask: 0x2))));
      expect(build(), isNot(equals(build(outputMask: 0x1))));
    });

    test('a playhead-only change breaks equality', () {
      final earlier = build(positionFrames: 25);
      final same = build(positionFrames: 25);
      expect(earlier, same);
      expect(earlier.hashCode, same.hashCode);
      expect(earlier, isNot(build(positionFrames: 75)));
    });

    test("a take's capture breaks equality (#1936)", () {
      const capturing = TrackSnapshot(
        state: TrackState.recording,
        volume: 0.5,
        muted: false,
        lengthFrames: 100,
        undoDepth: 0,
        rms: 0.1,
        peak: 0.2,
        captureFrames: 100,
        captureTargetFrames: 800,
      );
      const later = TrackSnapshot(
        state: TrackState.recording,
        volume: 0.5,
        muted: false,
        lengthFrames: 100,
        undoDepth: 0,
        rms: 0.1,
        peak: 0.2,
        captureFrames: 164,
        captureTargetFrames: 800,
      );
      expect(capturing, isNot(later));
      expect(capturing.hashCode, isNot(later.hashCode));
    });

    test('an arm-trigger-only change breaks equality', () {
      final grid = build(pending: true, pendingTrigger: 0);
      final same = build(pending: true, pendingTrigger: 0);
      expect(grid, same);
      expect(grid.hashCode, same.hashCode);
      expect(grid, isNot(build(pending: true, pendingTrigger: 1)));
      expect(grid, isNot(build(pending: true, pendingTrigger: 2)));
    });

    test('a differing length preset breaks equality', () {
      final a = build();
      const b = TrackSnapshot(
        state: TrackState.playing,
        volume: 0.5,
        muted: false,
        lengthFrames: 100,
        undoDepth: 0,
        rms: 0.1,
        peak: 0.2,
        lengthPresetBars: 4,
      );
      expect(a, isNot(equals(b)));
      expect(a.hashCode, isNot(b.hashCode));
    });

    test('a differing settled take id breaks equality (#819)', () {
      const a = TrackSnapshot(
        state: TrackState.playing,
        volume: 0.5,
        muted: false,
        lengthFrames: 100,
        undoDepth: 0,
        rms: 0.1,
        peak: 0.2,
      );
      const b = TrackSnapshot(
        state: TrackState.playing,
        volume: 0.5,
        muted: false,
        lengthFrames: 100,
        undoDepth: 0,
        rms: 0.1,
        peak: 0.2,
        settledTakeId: 2,
      );
      expect(a.settledTakeId, 0);
      expect(a, isNot(equals(b)));
      expect(a.hashCode, isNot(b.hashCode));
    });

    TrackSnapshot withLanes(List<LaneSnapshot> lanes) => TrackSnapshot(
      state: TrackState.playing,
      volume: 0.5,
      muted: false,
      lengthFrames: 100,
      undoDepth: 0,
      rms: 0.1,
      peak: 0.2,
      lanes: lanes,
    );

    test('a differing lane count breaks equality', () {
      expect(build(), isNot(equals(withLanes(const [LaneSnapshot.empty()]))));
    });

    test('same-length lanes with differing content break equality', () {
      final a = withLanes(const [LaneSnapshot.empty()]);
      final b = withLanes(const [
        LaneSnapshot(
          inputChannel: 1,
          outputMask: 0x1,
          volume: 1,
          muted: false,
          lengthFrames: 0,
          rms: 0,
          peak: 0,
        ),
      ]);
      expect(a, isNot(equals(b)));
    });
  });

  group('LaneSnapshot', () {
    test('fromNative projects every native lane field', () {
      final ptr = calloc<le_lane_snapshot>();
      try {
        ptr.ref
          ..input_channel = 1
          ..output_mask = 0x5
          ..volume = 0.6
          ..muted = 1
          ..length_frames = 48000
          ..rms = 0.3
          ..peak = 0.45
          ..recoverable = 1
          ..pan = -0.25;

        final lane = LaneSnapshot.fromNative(ptr.ref);
        expect(lane.inputChannel, 1);
        expect(lane.outputMask, 0x5);
        expect(lane.volume, closeTo(0.6, 1e-6));
        expect(lane.muted, isTrue);
        expect(lane.lengthFrames, 48000);
        expect(lane.rms, closeTo(0.3, 1e-6));
        expect(lane.peak, closeTo(0.45, 1e-6));
        expect(lane.recoverable, isTrue);
        expect(lane.pan, closeTo(-0.25, 1e-6));
      } finally {
        calloc.free(ptr);
      }
    });

    test('empty lane records no input and holds nothing recoverable', () {
      const lane = LaneSnapshot.empty();
      expect(lane.inputChannel, -1);
      expect(lane.lengthFrames, 0);
      expect(lane.muted, isFalse);
      expect(lane.recoverable, isFalse);
      expect(lane.pan, 0);
    });

    LaneSnapshot build({
      int inputChannel = 0,
      int outputMask = 0x3,
      double volume = 1,
      bool muted = false,
      double peak = 0.2,
      bool recoverable = false,
      double pan = 0,
    }) => LaneSnapshot(
      inputChannel: inputChannel,
      outputMask: outputMask,
      volume: volume,
      muted: muted,
      lengthFrames: 100,
      rms: 0.1,
      peak: peak,
      recoverable: recoverable,
      pan: pan,
    );

    test('equal lanes are equal and share a hashCode', () {
      expect(build(), equals(build()));
      expect(build().hashCode, build().hashCode);
    });

    test('any differing field breaks equality', () {
      expect(build(), isNot(equals(build(inputChannel: 1))));
      expect(build(), isNot(equals(build(outputMask: 0x1))));
      expect(build(), isNot(equals(build(volume: 0.5))));
      expect(build(), isNot(equals(build(muted: true))));
      expect(build(), isNot(equals(build(peak: 0.9))));
      expect(build(), isNot(equals(build(recoverable: true))));
      expect(build(), isNot(equals(build(pan: 0.5))));
    });
  });

  group('EngineSnapshot.fromNative', () {
    test('projects scalar fields and the supplied tracks', () {
      final ptr = calloc<le_snapshot>();
      try {
        ptr.ref
          ..running = 1
          ..device_present = 1
          ..sample_rate = 48000
          ..buffer_frames = 128
          ..input_channels = 2
          ..output_channels = 4
          ..excluded_input_mask = 0x4
          ..input_clip_mask = 0x3
          ..frames_processed = 123456
          ..xrun_count = 3
          ..input_rms = 0.25
          ..input_peak = 0.5
          ..output_rms = 0.125
          ..output_peak = 0.75
          ..latency_state = 2
          ..measured_latency_ms = 7.5
          ..master_length_frames = 96000
          ..master_position_frames = 1200
          ..record_offset_frames = 480
          ..fx_added_latency_frames = 1024
          ..master_gain = 0.5
          ..latency_request = 7
          ..perf_armed = 1
          ..perf_frames = 96000
          ..perf_overruns = 7
          ..track_count = 2
          ..tempo_bpm = 128.5
          ..ts_num = 7
          ..ts_den = 8
          ..sync_tempo = 1
          ..quantize_div = 3
          ..tempo_source = 2
          ..loop_bars = 4
          ..tempo_settling = 1
          ..tempo_estimate_bpm = 92.5
          ..tempo_estimate_confidence = 0.5
          ..current_beat = 3
          ..click_mode = 1
          ..click_mask = 0x5
          ..click_volume = 0.8
          ..count_in_bars = 2
          ..counting_in = 1
          ..count_in_beats_left = 5
          ..looper_mode = 3
          ..quantize = 1
          ..auto_record = 1
          ..overdub_feedback = 0.375;
        // Per-channel meters (slice 3): one distinct entry each so a swapped
        // array or a misread index shows up, plus one past the device's
        // channel count that must NOT be read.
        ptr.ref.input_peaks[1] = 0.5;
        ptr.ref.input_peaks[2] = 0.9;
        ptr.ref.monitor_peaks[0] = 0.25;
        ptr.ref.output_peaks[3] = 0.75;
        ptr.ref.output_peaks[4] = 0.9;
        // Output buses (slice 3b): the C publishes one per stereo pair (two
        // for four outputs); distinct facts per bus, one past the device
        // that must NOT be read, and the two scalars.
        ptr.ref.output_bus_count = 2;
        ptr.ref.output_level[1] = 0.5;
        ptr.ref.output_muted[1] = 1;
        ptr.ref.output_mono[0] = 1;
        ptr.ref.output_balance[1] = -0.25;
        ptr.ref.output_level[2] = 0.1;
        ptr.ref.output_fault_count[1] = 3;
        ptr.ref.output_fault_count[2] = 9;
        ptr.ref.tail_reset_rev = 7;
        ptr.ref.tap_tempo_refusals = 5;
        ptr.ref.perf_follow_output = 1;
        ptr.ref.perf_capture_bus = 1;

        const tracks = [
          TrackSnapshot(
            state: TrackState.playing,
            volume: 0.75,
            muted: true,
            lengthFrames: 96000,
            undoDepth: 1,
            rms: 0.4,
            peak: 0.6,
          ),
          TrackSnapshot.empty(),
        ];
        final snapshot = EngineSnapshot.fromNative(ptr.ref, tracks);

        expect(snapshot.isRunning, isTrue);
        expect(snapshot.devicePresent, isTrue);
        expect(snapshot.sampleRate, 48000);
        expect(snapshot.inputChannels, 2);
        expect(snapshot.outputChannels, 4);
        expect(snapshot.excludedInputMask, 0x4);
        expect(snapshot.inputClipMask, 0x3);
        expect(snapshot.framesProcessed, 123456);
        expect(snapshot.outputPeak, closeTo(0.75, 1e-6));
        expect(snapshot.latencyState, LatencyState.done);
        expect(snapshot.measuredLatencyMs, closeTo(7.5, 1e-9));
        expect(snapshot.masterLengthFrames, 96000);
        expect(snapshot.recordOffsetFrames, 480);
        expect(snapshot.fxAddedLatencyFrames, 1024);
        // 1024 frames at 48 kHz ~= 21.3 ms.
        expect(snapshot.fxAddedLatencyMs, closeTo(1024 * 1000 / 48000, 1e-9));
        expect(snapshot.masterGain, closeTo(0.5, 1e-6));
        expect(snapshot.latencyRequest, 7);
        expect(snapshot.isPerfArmed, isTrue);
        expect(snapshot.perfFrames, 96000);
        expect(snapshot.perfOverruns, 7);
        expect(snapshot.trackCount, 2);
        // Back-compat single-track accessors read track 0.
        expect(snapshot.trackState, TrackState.playing);
        expect(snapshot.trackVolume, closeTo(0.75, 1e-6));
        expect(snapshot.trackMuted, isTrue);
        expect(snapshot.tracks, tracks);
        // Tempo grid + click/count-in (A1/A2) trailing fields.
        expect(snapshot.tempoBpm, closeTo(128.5, 1e-4));
        expect(snapshot.tsNum, 7);
        expect(snapshot.tsDen, 8);
        expect(snapshot.syncTempo, isTrue);
        expect(snapshot.quantizeDiv, GridDivision.quarter);
        expect(snapshot.tempoSource, TempoSource.tapped);
        expect(snapshot.loopBars, 4);
        expect(snapshot.tempoSettling, isTrue);
        expect(snapshot.tempoEstimateBpm, 92.5);
        expect(snapshot.tempoConfidence, 0.5);
        expect(snapshot.currentBeat, 3);
        expect(snapshot.clickMode, ClickMode.rec);
        expect(snapshot.clickMask, 0x5);
        expect(snapshot.clickVolume, closeTo(0.8, 1e-6));
        expect(snapshot.countInBars, 2);
        expect(snapshot.countingIn, isTrue);
        expect(snapshot.countInBeatsLeft, 5);
        // Looper mode (B2a) trailing field.
        expect(snapshot.looperMode, LooperMode.band);
        expect(snapshot.quantize, isTrue);
        expect(snapshot.autoRecord, isTrue);
        expect(snapshot.overdubFeedback, 0.375);
        // Per-channel meters (slice 3) trailing arrays: one entry per
        // negotiated channel (2 in / 4 out), read in order; the native
        // arrays' entries past the device are not projected.
        expect(snapshot.inputPeaks, hasLength(2));
        expect(snapshot.inputPeaks[0], 0);
        expect(snapshot.inputPeaks[1], closeTo(0.5, 1e-6));
        expect(snapshot.monitorPeaks, hasLength(2));
        expect(snapshot.monitorPeaks[0], closeTo(0.25, 1e-6));
        expect(snapshot.outputPeaks, hasLength(4));
        expect(snapshot.outputPeaks[3], closeTo(0.75, 1e-6));
        expect(snapshot.outputBusCount, 2);
        expect(snapshot.outputLevels, hasLength(2));
        expect(snapshot.outputLevels[0], 0);
        expect(snapshot.outputLevels[1], closeTo(0.5, 1e-6));
        expect(snapshot.outputMuted, [false, true]);
        expect(snapshot.outputMono, [true, false]);
        expect(snapshot.outputBalances[1], closeTo(-0.25, 1e-6));
        expect(snapshot.outputFaultCounts, [0, 3]);
        expect(snapshot.tailResetRev, 7);
        expect(snapshot.tapTempoRefusals, 5);
        expect(snapshot.perfFollowOutput, isTrue);
        expect(snapshot.perfCaptureBus, 1);
      } finally {
        calloc.free(ptr);
      }
    });

    test(
      'sizes the output bus lists to output_bus_count, clamped to the C',
      () {
        final ptr = calloc<le_snapshot>();
        try {
          ptr.ref.output_bus_count = LE_MAX_OUTPUT_BUSES + 3;
          final over = EngineSnapshot.fromNative(ptr.ref, const []);
          expect(over.outputBusCount, LE_MAX_OUTPUT_BUSES);
          expect(over.outputLevels, hasLength(LE_MAX_OUTPUT_BUSES));
          expect(over.outputBalances, hasLength(LE_MAX_OUTPUT_BUSES));

          ptr.ref.output_bus_count = -1;
          final none = EngineSnapshot.fromNative(ptr.ref, const []);
          expect(none.outputBusCount, 0);
          expect(none.outputLevels, isEmpty);
          expect(none.outputMuted, isEmpty);
          expect(none.outputMono, isEmpty);
          expect(none.outputBalances, isEmpty);
          expect(none.perfFollowOutput, isFalse);
        } finally {
          calloc.free(ptr);
        }
      },
    );

    test('sizes the meter lists to the channel counts, clamped to the C', () {
      final ptr = calloc<le_snapshot>();
      try {
        // A count past the native ceiling must not index off the end of the
        // fixed arrays; a negative one (a garbage struct) must not throw.
        ptr.ref
          ..input_channels = LE_MAX_CHANNELS + 7
          ..output_channels = -1;
        final over = EngineSnapshot.fromNative(ptr.ref, const []);
        expect(over.inputPeaks, hasLength(LE_MAX_CHANNELS));
        expect(over.monitorPeaks, hasLength(LE_MAX_CHANNELS));
        expect(over.outputPeaks, isEmpty);

        ptr.ref
          ..input_channels = 0
          ..output_channels = 0;
        final none = EngineSnapshot.fromNative(ptr.ref, const []);
        expect(none.inputPeaks, isEmpty);
        expect(none.monitorPeaks, isEmpty);
        expect(none.outputPeaks, isEmpty);
      } finally {
        calloc.free(ptr);
      }
    });

    test('sync_tempo == 0 maps to syncTempo false', () {
      final ptr = calloc<le_snapshot>();
      try {
        ptr.ref.sync_tempo = 0;
        expect(EngineSnapshot.fromNative(ptr.ref, const []).syncTempo, isFalse);
      } finally {
        calloc.free(ptr);
      }
    });

    test('counting_in == 0 maps to countingIn false', () {
      final ptr = calloc<le_snapshot>();
      try {
        ptr.ref.counting_in = 0;
        expect(
          EngineSnapshot.fromNative(ptr.ref, const []).countingIn,
          isFalse,
        );
      } finally {
        calloc.free(ptr);
      }
    });

    test('maps running == 0 to isRunning false', () {
      final ptr = calloc<le_snapshot>();
      try {
        ptr.ref.running = 0;
        expect(EngineSnapshot.fromNative(ptr.ref, const []).isRunning, isFalse);
      } finally {
        calloc.free(ptr);
      }
    });

    test('latency_state 4 is cancelled, with its request', () {
      final ptr = calloc<le_snapshot>();
      try {
        ptr.ref
          ..latency_state = 4
          ..latency_request = 9;
        final snapshot = EngineSnapshot.fromNative(ptr.ref, const []);
        expect(snapshot.latencyState, LatencyState.cancelled);
        expect(snapshot.latencyRequest, 9);
      } finally {
        calloc.free(ptr);
      }
    });

    // short-circuited by `identical`, exercising every field comparison.
    /// The channel count the [build] meter lists are sized to.
    const channels = 4;

    EngineSnapshot build({
      bool devicePresent = true,
      int latencyRequest = 0,
      double masterGain = 1,
      double outputPeak = 0,
      int fxAddedLatencyFrames = 0,
      int outputEnabledMask = 0xFFFFFFFF,
      bool isPerfArmed = false,
      bool isPerfSaving = false,
      int perfFrames = 0,
      int perfOverruns = 0,
      int perfZeroFilledFrames = 0,
      double tempoBpm = 0,
      TempoSource tempoSource = TempoSource.none,
      int tsNum = 4,
      int tsDen = 4,
      bool syncTempo = true,
      GridDivision quantizeDiv = GridDivision.off,
      int loopBars = 0,
      int currentBeat = 0,
      ClickMode clickMode = ClickMode.off,
      int clickModeRevision = 0,
      int clickModeResult = 0,
      int clickMask = 0,
      double clickVolume = 1,
      int countInBars = 0,
      bool countingIn = false,
      int countInBeatsLeft = 0,
      LooperMode looperMode = LooperMode.multi,
      int inputClipMask = 0,
      List<double>? inputPeaks,
      List<double>? monitorPeaks,
      List<double>? outputPeaks,
      int outputBusCount = 2,
      List<double>? outputLevels,
      List<bool>? outputMuted,
      List<bool>? outputMono,
      List<double>? outputBalances,
      List<int>? outputFaultCounts,
      int tailResetRev = 0,
      bool perfFollowOutput = false,
      int perfCaptureBus = -1,
    }) => EngineSnapshot(
      isRunning: true,
      devicePresent: devicePresent,
      sampleRate: 48000,
      bufferFrames: 128,
      framesProcessed: 10,
      xrunCount: 0,
      inputRms: 0,
      inputPeak: 0,
      outputRms: 0,
      outputPeak: outputPeak,
      latencyState: LatencyState.idle,
      measuredLatencyMs: -1,
      masterGain: masterGain,
      fxAddedLatencyFrames: fxAddedLatencyFrames,
      latencyRequest: latencyRequest,
      outputEnabledMask: outputEnabledMask,
      isPerfArmed: isPerfArmed,
      isPerfSaving: isPerfSaving,
      perfFrames: perfFrames,
      perfOverruns: perfOverruns,
      perfZeroFilledFrames: perfZeroFilledFrames,
      tempoBpm: tempoBpm,
      tempoSource: tempoSource,
      tsNum: tsNum,
      tsDen: tsDen,
      syncTempo: syncTempo,
      quantizeDiv: quantizeDiv,
      loopBars: loopBars,
      currentBeat: currentBeat,
      clickMode: clickMode,
      clickModeRevision: clickModeRevision,
      clickModeResult: clickModeResult,
      clickMask: clickMask,
      clickVolume: clickVolume,
      countInBars: countInBars,
      countingIn: countingIn,
      countInBeatsLeft: countInBeatsLeft,
      looperMode: looperMode,
      inputClipMask: inputClipMask,
      // Fresh (non-const) lists so equality has to compare contents, not
      // identity.
      inputPeaks: inputPeaks ?? List<double>.filled(channels, 0),
      monitorPeaks: monitorPeaks ?? List<double>.filled(channels, 0),
      outputPeaks: outputPeaks ?? List<double>.filled(channels, 0),
      outputBusCount: outputBusCount,
      outputLevels: outputLevels ?? List<double>.filled(2, 1),
      outputMuted: outputMuted ?? List<bool>.filled(2, false),
      outputMono: outputMono ?? List<bool>.filled(2, false),
      outputBalances: outputBalances ?? List<double>.filled(2, 0),
      outputFaultCounts: outputFaultCounts ?? List<int>.filled(2, 0),
      tailResetRev: tailResetRev,
      perfFollowOutput: perfFollowOutput,
      perfCaptureBus: perfCaptureBus,
    );

    /// [channels] zeros with [value] at [index].
    List<double> perChannel(int index, double value) =>
        List<double>.filled(channels, 0)..[index] = value;

    test('distinct equal snapshots compare equal and share a hashCode', () {
      expect(build(), equals(build()));
      expect(build().hashCode, build().hashCode);
    });

    test('devicePresent participates in equality', () {
      expect(build(), isNot(equals(build(devicePresent: false))));
    });

    test('the output bus facts (slice 3b) participate in equality', () {
      expect(build(), isNot(equals(build(outputBusCount: 1))));
      expect(build(), isNot(equals(build(outputLevels: [1, 0.5]))));
      expect(build(), isNot(equals(build(outputMuted: [true, false]))));
      expect(build(), isNot(equals(build(outputMono: [false, true]))));
      expect(build(), isNot(equals(build(outputBalances: [0, -1]))));
      expect(build(), isNot(equals(build(outputFaultCounts: [0, 1]))));
      expect(build(), isNot(equals(build(tailResetRev: 1))));
      expect(build(), isNot(equals(build(perfFollowOutput: true))));
      expect(build(), isNot(equals(build(perfCaptureBus: 0))));
    });

    test('copyWith replaces only the named facts and carries every other '
        'one through', () {
      final original = build(
        outputLevels: [1, 0.5],
        tailResetRev: 4,
        perfCaptureBus: 1,
      );
      final copy = original.copyWith(isRunning: false, sampleRate: 96000);
      expect(copy.isRunning, isFalse);
      expect(copy.sampleRate, 96000);
      expect(copy.outputLevels, [1, 0.5]);
      expect(copy.tailResetRev, 4);
      expect(copy.perfCaptureBus, 1);
      // A named fact that round-trips back to its original value restores
      // the original snapshot: this catches a MIS-WIRED parameter (one
      // assigning the wrong field). A MISSING one is caught by the golden
      // below, which is the guard that matters — this test cannot see it,
      // because a field neither `build()` nor `copyWith` knows about sits
      // at its default on both sides.
      expect(
        copy.copyWith(isRunning: true, sampleRate: original.sampleRate),
        original,
      );
    });

    test('copyWith names every declared field', () {
      // The constructor's parameters are almost all optional with a
      // default, so a field added later WITHOUT a copyWith parameter still
      // compiles: copyWith would silently pass the default instead of the
      // instance's value, and every decorator built on it (the pumped test
      // engine) would report that default to its callers. Nothing else
      // fails then — not the analyzer, not the field-set golden below,
      // which asks a different question and is satisfied by adding one
      // string to a set. So the parameter list is pinned to the field list
      // at the source level, which is the only place the two can be
      // compared.
      final fields = _declaredFinalFields(
        'lib/src/engine_snapshot.dart',
        'EngineSnapshot',
      );
      final source = _packageFile('lib/src/engine_snapshot.dart')
          .readAsStringSync();
      final start = source.indexOf('  EngineSnapshot copyWith({');
      expect(start, isNot(-1), reason: 'copyWith not found');
      final end = source.indexOf('  }) => EngineSnapshot(', start);
      expect(end, isNot(-1), reason: 'copyWith has no parameter list end');
      final body = source.substring(start, end);
      final named = RegExp(
        r'^    (?:[^;=\n]+?\s)?(\w+),$',
        multiLine: true,
      ).allMatches(body).map((m) => m.group(1)!).toSet();
      expect(
        named,
        fields,
        reason:
            'EngineSnapshot.copyWith must name every field. A field it does '
            'not name is silently replaced by its constructor default '
            'whenever copyWith runs.',
      );

      // ...and each parameter must feed its OWN field. The round-trip test
      // above only exercises two of them, so a cross-wired line
      // (`outputMono: outputMuted ?? this.outputMuted`) would pass it and
      // the set comparison alone.
      final callStart = source.indexOf('  }) => EngineSnapshot(', start);
      final call = source.substring(
        callStart,
        source.indexOf('\n  );', callStart),
      );
      final assigned = RegExp(
        r'^    (\w+): (\w+) \?\? this\.(\w+),$',
        multiLine: true,
      ).allMatches(call);
      expect(assigned, hasLength(fields.length));
      for (final m in assigned) {
        expect(
          [m.group(2), m.group(3)],
          [m.group(1), m.group(1)],
          reason: 'copyWith cross-wires ${m.group(1)}',
        );
      }
    });

    test('latencyRequest participates in equality', () {
      expect(build(), isNot(equals(build(latencyRequest: 3))));
    });

    test('masterGain participates in equality', () {
      expect(build(), isNot(equals(build(masterGain: 0.5))));
    });

    test('an output-peak-only change breaks equality', () {
      final quiet = build(outputPeak: 0.25);
      final same = build(outputPeak: 0.25);
      expect(quiet, same);
      expect(quiet.hashCode, same.hashCode);
      expect(quiet, isNot(build(outputPeak: 0.75)));
    });

    test('fxAddedLatencyFrames participates in equality', () {
      expect(build(), isNot(equals(build(fxAddedLatencyFrames: 1024))));
    });

    test('outputEnabledMask participates in equality', () {
      expect(build(), isNot(equals(build(outputEnabledMask: 0x1))));
    });

    test('isPerfSaving participates in equality', () {
      expect(build(), isNot(equals(build(isPerfSaving: true))));
    });

    test('isPerfArmed participates in equality', () {
      expect(build(), isNot(equals(build(isPerfArmed: true))));
    });

    test('perfFrames participates in equality', () {
      expect(build(), isNot(equals(build(perfFrames: 48000))));
    });

    test('perfOverruns participates in equality', () {
      expect(build(), isNot(equals(build(perfOverruns: 3))));
    });

    test('perfZeroFilledFrames participates in equality', () {
      expect(build(), isNot(equals(build(perfZeroFilledFrames: 128))));
    });

    test('perfRingSeconds participates in equality', () {
      const base = EngineSnapshot.initial();
      expect(base, isNot(equals(base.copyWith(perfRingSeconds: 8))));
    });

    test('perfStopReason and perfOvers participate in equality', () {
      const base = EngineSnapshot.initial();
      expect(
        base,
        isNot(
          equals(base.copyWith(perfStopReason: PerfStopReason.slowStorage)),
        ),
      );
      expect(base, isNot(equals(base.copyWith(perfOvers: 2))));
      expect(base, isNot(equals(base.copyWith(perfCaptureStreams: 2))));
      expect(base, isNot(equals(base.copyWith(perfCaptureFrameBytes: 16))));
      expect(base, isNot(equals(base.copyWith(perfFailedCheckpoints: 1))));
    });

    test('an unknown native stop reason reads as none', () {
      expect(PerfStopReason.fromNative(4), PerfStopReason.reserveReached);
      expect(PerfStopReason.fromNative(99), PerfStopReason.none);
      expect(PerfStopReason.fromNative(-1), PerfStopReason.none);
    });

    test('tempoBpm participates in equality', () {
      expect(build(), isNot(equals(build(tempoBpm: 120))));
    });

    test('tempoSource participates in equality', () {
      expect(build(), isNot(equals(build(tempoSource: TempoSource.manual))));
    });

    test('tsNum participates in equality', () {
      expect(build(), isNot(equals(build(tsNum: 3))));
    });

    test('tsDen participates in equality', () {
      expect(build(), isNot(equals(build(tsDen: 8))));
    });

    test('syncTempo participates in equality', () {
      expect(build(), isNot(equals(build(syncTempo: false))));
    });

    test('quantizeDiv participates in equality', () {
      expect(build(), isNot(equals(build(quantizeDiv: GridDivision.bar))));
    });

    test('loopBars participates in equality', () {
      expect(build(), isNot(equals(build(loopBars: 4))));
    });

    test('currentBeat participates in equality', () {
      expect(build(), isNot(equals(build(currentBeat: 2))));
    });

    test('clickMode participates in equality', () {
      expect(build(), isNot(equals(build(clickMode: ClickMode.rec))));
    });

    test('click receipt participates in equality and copyWith', () {
      final changed = build(clickModeRevision: 3, clickModeResult: -1);
      expect(build(), isNot(equals(changed)));
      expect(build(), isNot(equals(build(clickModeRevision: 3))));
      expect(build(), isNot(equals(build(clickModeResult: -1))));
      expect(
        build().copyWith(clickModeRevision: 3, clickModeResult: -1),
        changed,
      );
      expect(changed.copyWith(), changed);
    });

    test('clickMask participates in equality', () {
      expect(build(), isNot(equals(build(clickMask: 0x3))));
    });

    test('clickVolume participates in equality', () {
      expect(build(), isNot(equals(build(clickVolume: 0.5))));
    });

    test('countInBars participates in equality', () {
      expect(build(), isNot(equals(build(countInBars: 2))));
    });

    test('countingIn participates in equality', () {
      expect(build(), isNot(equals(build(countingIn: true))));
    });

    test('countInBeatsLeft participates in equality', () {
      expect(build(), isNot(equals(build(countInBeatsLeft: 3))));
    });

    test('looperMode participates in equality', () {
      expect(build(), isNot(equals(build(looperMode: LooperMode.sync))));
    });

    test('inputClipMask participates in equality', () {
      expect(build(), isNot(equals(build(inputClipMask: 0x1))));
    });

    test('inputPeaks participates in equality by content', () {
      expect(
        build(inputPeaks: perChannel(2, 0.5)),
        equals(build(inputPeaks: perChannel(2, 0.5))),
      );
      expect(build(), isNot(equals(build(inputPeaks: perChannel(2, 0.5)))));
    });

    test('monitorPeaks participates in equality', () {
      expect(build(), isNot(equals(build(monitorPeaks: perChannel(0, 0.5)))));
    });

    test('outputPeaks participates in equality', () {
      expect(build(), isNot(equals(build(outputPeaks: perChannel(1, 0.5)))));
    });

    test('a meter list of another length is not equal', () {
      expect(
        build(),
        isNot(equals(build(inputPeaks: List<double>.filled(channels + 1, 0)))),
      );
    });

    test('fxAddedLatencyMs is 0 when the sample rate is unknown', () {
      // The initial snapshot has sampleRate 0; the ms getter must not divide by
      // zero (and is informational only, so 0 is the right "unknown" value).
      expect(const EngineSnapshot.initial().fxAddedLatencyMs, 0);
    });

    test('differing snapshots are not equal', () {
      const a = EngineSnapshot.initial();
      const b = EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: LatencyState.idle,
        measuredLatencyMs: -1,
      );
      expect(a, isNot(equals(b)));
    });

    test('toString surfaces key fields', () {
      const snapshot = EngineSnapshot.initial();
      expect(snapshot.toString(), contains('running: false'));
      expect(snapshot.toString(), contains('latencyRequest: 0'));
    });
  });

  group('CallbackWindowStats', () {
    test('empty reads as an unmeasured window', () {
      const stats = CallbackWindowStats.empty;
      expect(stats.calls, 0);
      expect(stats.periods, 0);
      expect(stats.latePeriods, 0);
      expect(stats.gapEvents, 0);
      expect(stats.maxUs, 0);
      expect(stats.meanUs, 0);
      expect(stats.maxGapUs, 0);
      expect(stats.buckets, hasLength(LE_CB_BUCKETS));
      expect(stats.xruns, hasLength(LE_XRUN_KINDS));
      expect(stats.xrunTotal, 0);
      expect(stats.hasTrouble, isFalse);
    });

    test('xrunsOf reads each kind by its native ordinal', () {
      const stats = CallbackWindowStats(xruns: [1, 2, 3, 4]);
      expect(stats.xrunsOf(XrunKind.playbackUnderrun), 1);
      expect(stats.xrunsOf(XrunKind.captureOverrun), 2);
      expect(stats.xrunsOf(XrunKind.playbackResync), 3);
      expect(stats.xrunsOf(XrunKind.backendOverload), 4);
      expect(stats.xrunTotal, 10);
      expect(stats.hasTrouble, isTrue);
    });

    test('xrunsOf tolerates a short list rather than throwing', () {
      // Defensive: a hand-built stub (a fake engine in another package's
      // tests) must not blow up the readers.
      const stats = CallbackWindowStats(xruns: [5]);
      expect(stats.xrunsOf(XrunKind.playbackUnderrun), 5);
      expect(stats.xrunsOf(XrunKind.backendOverload), 0);
    });

    test('hasTrouble catches a missed deadline and a starved device', () {
      // A healthy window has callbacks and periods and nothing judged against
      // it — that combination must read as fine.
      expect(
        const CallbackWindowStats(calls: 400, periods: 100).hasTrouble,
        isFalse,
      );
      expect(
        const CallbackWindowStats(periods: 100, latePeriods: 1).hasTrouble,
        isTrue,
      );
      expect(
        const CallbackWindowStats(periods: 100, gapEvents: 1).hasTrouble,
        isTrue,
      );
    });

    test('equality covers every counter, including the arrays', () {
      const base = CallbackWindowStats(
        calls: 40,
        periods: 10,
        latePeriods: 1,
        gapEvents: 2,
        maxUs: 900,
        meanUs: 120,
        maxGapUs: 2000,
        buckets: [1, 2, 3, 4, 5, 6, 7, 8],
        xruns: [1, 0, 0, 0],
      );
      expect(base, equals(base));
      expect(base.hashCode, base.hashCode);
      expect(
        base,
        isNot(equals(const CallbackWindowStats(calls: 41, periods: 10))),
      );
      expect(
        base,
        isNot(equals(const CallbackWindowStats(calls: 40, periods: 11))),
      );
      expect(
        const CallbackWindowStats(buckets: [1, 0, 0, 0, 0, 0, 0, 0]),
        isNot(equals(CallbackWindowStats.empty)),
      );
      expect(
        const CallbackWindowStats(xruns: [0, 1, 0, 0]),
        isNot(equals(CallbackWindowStats.empty)),
      );
      expect(base.toString(), contains('late: 1'));
      expect(base.toString(), contains('periods: 10'));
    });
  });

  group('CallbackTelemetry (#722)', () {
    test('projects both windows and the budget off the native struct', () {
      final ptr = calloc<le_callback_telemetry>();
      try {
        ptr.ref.budget_us = 666;
        ptr.ref.session
          ..calls = 200000
          ..periods = 90000
          ..late_periods = 12
          ..gap_events = 3
          ..max_us = 1900
          ..mean_us = 140
          ..max_gap_us = 4100;
        for (var i = 0; i < LE_CB_BUCKETS; i++) {
          ptr.ref.session.buckets[i] = i + 1;
        }
        for (var i = 0; i < LE_XRUN_KINDS; i++) {
          ptr.ref.session.xruns[i] = i;
        }
        ptr.ref.armed
          ..calls = 70000
          ..periods = 30000
          ..late_periods = 11
          ..gap_events = 3
          ..max_us = 1900
          ..mean_us = 210
          ..max_gap_us = 4100;
        ptr.ref.armed.xruns[XrunKind.playbackUnderrun.index] = 9;

        final telemetry = CallbackTelemetry.fromNative(ptr.ref);

        expect(telemetry.budgetUs, 666);
        expect(telemetry.session.calls, 200000);
        expect(telemetry.session.periods, 90000);
        expect(telemetry.session.latePeriods, 12);
        expect(telemetry.session.gapEvents, 3);
        expect(telemetry.session.maxUs, 1900);
        expect(telemetry.session.meanUs, 140);
        expect(telemetry.session.maxGapUs, 4100);
        expect(telemetry.session.buckets, [1, 2, 3, 4, 5, 6, 7, 8]);
        expect(telemetry.session.xruns, [0, 1, 2, 3]);

        // The armed window is the suspect; the session window is its control.
        expect(telemetry.armed.periods, 30000);
        expect(telemetry.armed.latePeriods, 11);
        expect(telemetry.armed.xrunsOf(XrunKind.playbackUnderrun), 9);
        // "Unarmed" is the difference of the counts: 60000 periods, 1 of them
        // late — the comparison the whole instrument exists for.
        expect(telemetry.session.periods - telemetry.armed.periods, 60000);
        expect(telemetry.session.latePeriods - telemetry.armed.latePeriods, 1);
      } finally {
        calloc.free(ptr);
      }
    });

    test('an engine that never opened a device reports nothing measured', () {
      final ptr = calloc<le_callback_telemetry>();
      try {
        expect(CallbackTelemetry.fromNative(ptr.ref), CallbackTelemetry.empty);
      } finally {
        calloc.free(ptr);
      }
    });

    test('counts survive past a 32-bit bucket', () {
      // A month of uptime at ~1500 callbacks/s overflows a uint32 bucket; the
      // ABI is 64-bit throughout so a long-running appliance does not report a
      // histogram that silently restarted.
      final ptr = calloc<le_callback_telemetry>();
      try {
        const beyond32 = 0x1_0000_0000 + 7;
        ptr.ref.session.buckets[3] = beyond32;
        ptr.ref.session.xruns[XrunKind.captureOverrun.index] = beyond32;
        final telemetry = CallbackTelemetry.fromNative(ptr.ref);
        expect(telemetry.session.buckets[3], beyond32);
        expect(telemetry.session.xrunsOf(XrunKind.captureOverrun), beyond32);
      } finally {
        calloc.free(ptr);
      }
    });

    test('value semantics', () {
      const base = CallbackTelemetry(
        budgetUs: 666,
        session: CallbackWindowStats(calls: 10, periods: 10),
        armed: CallbackWindowStats(calls: 4, periods: 4),
      );
      expect(base, equals(base));
      expect(base.hashCode, base.hashCode);
      expect(base, isNot(equals(CallbackTelemetry.empty)));
      expect(
        base,
        isNot(
          equals(
            const CallbackTelemetry(
              budgetUs: 667,
              session: CallbackWindowStats(calls: 10, periods: 10),
              armed: CallbackWindowStats(calls: 4, periods: 4),
            ),
          ),
        ),
      );
      expect(base.toString(), contains('budget: 666us'));
    });

    test('is not reachable from le_snapshot at all', () {
      // The regression this guards: a counter that ticks on every audio
      // callback riding the render-rate snapshot would make every projected
      // state unequal to the last, defeating LooperRepository's `next ==
      // _last` dedupe and rebuilding an IDLE rig continuously — CPU pressure
      // invented by the instrument that exists to find CPU pressure. The
      // defence is structural: `EngineSnapshot` has no field that could carry
      // per-callback telemetry, so the leak is impossible rather than avoided.
      //
      // Asserting that by reading one unchanging pointer twice proves nothing
      // (two reads of the same bytes are equal whatever the fields are), so
      // this is a GOLDEN over the field set instead: it fails loudly the day
      // someone adds a field, and the reviewer then has to decide in the diff
      // whether the new field ticks at callback rate. Adding a field is fine —
      // adding one silently is not. Update the list below deliberately.
      const expectedFields = <String>{
        'isRunning',
        'devicePresent',
        'sampleRate',
        'bufferFrames',
        'inputChannels',
        'outputChannels',
        'excludedInputMask',
        'inputClipMask',
        'framesProcessed',
        'xrunCount',
        'tunerHz',
        'tunerConfidence',
        'tunerInput',
        'tunerMuteMask',
        'inputRms',
        'inputPeak',
        'outputRms',
        // A block peak like outputRms: written once per block, read at render
        // rate — not a per-callback counter.
        'outputPeak',
        'latencyState',
        'measuredLatencyMs',
        'masterLengthFrames',
        'masterPositionFrames',
        'recordOffsetFrames',
        'fxAddedLatencyFrames',
        'masterGain',
        'latencyRequest',
        'outputEnabledMask',
        'isPerfArmed',
        'isPerfSaving',
        'perfFrames',
        'perfOverruns',
        'perfZeroFilledFrames',
        'perfStopped',
        'perfRingSeconds',
        'perfStopReason',
        'perfOvers',
        'perfCaptureStreams',
        'perfCaptureFrameBytes',
        'perfFailedCheckpoints',
        'tempoBpm',
        'tempoSource',
        'tsNum',
        'tsDen',
        'syncTempo',
        'quantizeDiv',
        'loopBars',
        'tempoSettling',
        'tempoEstimateBpm',
        'tempoConfidence',
        'tempoEstimateTrack',
        'loopBeats',
        'currentBeat',
        'clickMode',
        'clickModeRevision',
        'clickModeResult',
        'recordStartRevision',
        'recordStartResult',
        'clickMask',
        'clickVolume',
        'countInBars',
        'countingIn',
        'countInBeatsLeft',
        'looperMode',
        'primaryTrack',
        'rhythmMask',
        'speed', // a request outcome, not a callback-rate counter (#1179)
        'transposeBypass', // likewise a request outcome (#1179)
        // Audio & tempo follow (#1179): settings, a latched tempo and a state
        // that moves with content, not per callback.
        'recordedTempoBpm',
        'recordedLengthFrames',
        // The Song queue (#1077): the progress moves with the playhead while a
        // section waits, like masterPositionFrames, and is still once per
        // block, not per callback.
        'songQueuedTrack',
        'songQueueProgress',
        'songLastSection', // moves when a section starts, not per callback
        'songQueueRecord', // moves with the request, not per callback
        'fxDraining', // moves when a tail starts or ends, not per callback
        'followTempo',
        'tempoFollow',
        'tapTempoRefusals', // moves with a refused tap, not per callback
        'pitchMode',
        // Quantize (SEG-306): settings, not callback-rate counters.
        'loopQuantize',
        'loopQuantizeBypass',
        'quantize',
        'autoRecord',
        'overdubFeedback',
        // Changes on accepted human-paced mix publications, never per block.
        'mixRevision',
        // Timing receipts advance only for accepted human-paced commands.
        'recordTimingRevision',
        'recordTimingResult',
        // Per-channel block peaks (slice 3), like outputPeak: written once per
        // block, read at render rate — not per-callback counters. One entry
        // per channel the device has; the C's fixed-width `input_trim` array
        // is deliberately NOT projected (the repository keeps its own dB
        // intent), so adding it back is a review question, not a golden fix.
        'inputPeaks',
        'monitorPeaks',
        'outputPeaks',
        'outputBusCount',
        'outputLevels',
        'outputMuted',
        'outputMono',
        'outputBalances',
        'outputFaultCounts',
        'tailResetRev',
        'perfFollowOutput',
        'perfCaptureBus',
        'perfOutputLevel',
        'perfOutputMuted',
        'perfCaptureMask',
        'perfOutputEnabledMask',
        'tracks',
        // #1197: slot patches, voices and peaks change with playing, like the
        // meters; MIDI input carries only binding edges and losses, never the
        // per-message totals (a MIDI clock would tick those 48 times a second).
        'instruments',
        'midiInput',
        'clockSync',
      };

      final actual = _declaredFinalFields(
        'lib/src/engine_snapshot.dart',
        'EngineSnapshot',
      );
      expect(
        actual,
        expectedFields,
        reason:
            'EngineSnapshot gained or lost a field. If the new one moves '
            'at audio-callback rate it must NOT live here — put it on '
            'le_callback_telemetry, which has its own FFI pull. If it moves '
            'at human pace, add it to the golden above.',
      );

      // `xrunCount` is the one dropout number that legitimately rides the
      // snapshot: a dropout is an event at human pace, not a per-callback
      // tick. Named here so the golden's intent is unambiguous.
      expect(actual, contains('xrunCount'));
      // ...and nothing else here is telemetry-shaped.
      expect(
        actual.where(
          (f) =>
              f.contains('latePeriod') ||
              f.contains('gapEvent') ||
              f.contains('callbackTelemetry') ||
              f.contains('bucket'),
        ),
        isEmpty,
      );
    });
  });
}

/// The instance fields `class [className]` declares in the library at
/// [relativePath] (relative to this package's root), read from source.
///
/// Source-level rather than reflective because `dart:mirrors` does not exist
/// under `flutter test` and `Isolate.resolvePackageUri` throws there, while the
/// property being guarded is a property of the DECLARATION, not of any
/// instance — no runtime value can reveal a field that is simply absent.
Set<String> _declaredFinalFields(String relativePath, String className) {
  final file = _packageFile(relativePath);
  final source = file.readAsStringSync();

  final start = source.indexOf('\nclass $className {');
  expect(start, isNot(-1), reason: '$className not found in ${file.path}');
  final end = source.indexOf('\n}\n', start);
  expect(end, isNot(-1), reason: '$className has no closing brace');

  final body = source.substring(start, end);
  // `final <type> name;` and `final <type> name = <init>;`, where `<type>` may
  // be absent (inferred), prefixed (`ffi.Pointer<Int32>`), a function type
  // (`void Function(int)`) or a record (`(int, String)`).
  //
  // The type is "anything up to the name that is not `;`, `=` or a newline"
  // rather than an identifier character class, and the initializer arm is
  // optional, because both narrower forms leave the guard with a HOLE: a class
  // of `[\w<>,?\s]` silently skips any field whose type contains `.`, `(` or
  // `)`, and a pattern with no `=` arm silently skips every field carrying a
  // declaration initializer — `final int x = 0;` on EngineSnapshot used to
  // leave this golden green. A field the golden cannot see is a field it
  // cannot guard, and a golden with a hole is worse than none because it is
  // trusted.
  return RegExp(
    r'^  final\s+(?:[^;=\n]+?\s)?(\w+)\s*(?:=[^;]*)?;',
    multiLine: true,
  ).allMatches(body).map((m) => m.group(1)!).toSet();
}

/// Locates [relativePath] whether the suite was started from this package's
/// root (what `flutter test` and CI do) or from an ancestor of it.
File _packageFile(String relativePath) {
  for (var dir = Directory.current; ; dir = dir.parent) {
    for (final prefix in const ['', 'packages/segno_engine/']) {
      final candidate = File('${dir.path}/$prefix$relativePath');
      if (candidate.existsSync()) return candidate;
    }
    if (dir.path == dir.parent.path) {
      fail('could not locate $relativePath from ${Directory.current.path}');
    }
  }
}
