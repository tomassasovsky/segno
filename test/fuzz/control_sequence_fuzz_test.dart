@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
// The effect models come from the looper_repository barrel (the domain types
// setLaneEffects expects); hide the engine-package originals to disambiguate.
import 'package:segno_engine/segno_engine.dart'
    hide
        BuiltInEffect,
        EngineConfig,
        EngineResult,
        PluginEffect,
        RecordStartEditKind,
        RecordTiming,
        TrackEffect,
        TrackEffectType,
        TrackState;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/fake_click_mode_control.dart';
import '../helpers/fake_click_volume_control.dart';
import '../helpers/fake_decay_control.dart';

import '../helpers/fake_one_shot_control.dart';
import '../helpers/fake_record_length_control.dart';
import '../helpers/fake_record_start_control.dart';
import '../helpers/fake_record_timing_control.dart';
import '../helpers/test_fade_settings.dart';
import '../helpers/test_log.dart';
import '../helpers/test_mix_settings.dart';

/// The control-sequence fuzzer: the REAL native engine (device-free pump) +
/// the real LooperRepository, LooperBloc, ControlOverlayCubit, ControlIntents
/// and PedalCubit, driven by seeded random event sequences across every
/// surface — pedal MIDI through the simulator transport (round-tripping the
/// real wire codec), bloc events, cursor moves, mode toggles, engine time
/// (including 0-frame pumps that hit the drain/queued-undo windows), and
/// explicit poll ticks so snapshot-lag races are reachable. After every step
/// the harness settles and checks the control-surface invariant spec
/// (lib/control/invariants.dart) — the single-state invariants AND the
/// transition rules, which predicate over the settled (pre, post) pair
/// around the step (e.g. `unpark-on-start`: a record/play from a held
/// transport must resume every content track).
///
/// On failure: the seed and a shrunk, replayable action list are printed —
/// paste the sequence into the corpus below as a permanent regression test.
///
///   flutter test --tags fuzz
void main() {
  group('shared Count-in through real pedal controls', () {
    void prepare(_Harness h, FakeAsync fa) {
      expect(h.repo.setTempo(120), EngineResult.ok);
      h.settle(fa);
      expect(
        h.repo.setRecordStartSettings(
          countInBars: 1,
          soundStart: false,
          editKind: RecordStartEditKind.restore,
        ),
        EngineResult.ok,
      );
      h.settle(fa);
      expect(h.repo.recordStartSettingsSettled, isTrue);
    }

    test('last queued capture starts only at the shared downbeat', () {
      _inHarness((h, fa) {
        prepare(h, fa);
        expect(h.repo.record(channel: 6), EngineResult.ok);
        expect(h.repo.record(channel: 1), EngineResult.ok);
        h.settle(fa);
        expect(h.looper.transport.countingIn, isTrue);
        // 48 kHz, 120 BPM, four beats: literal 96000-frame deadline.
        h.engine.pump(frames: 95999, input: 0.5);
        h.settle(fa);
        expect(h.looper.transport.countingIn, isTrue);
        expect(h.looper.tracks.every((t) => !t.isCapturing), isTrue);
        h.engine.pump(frames: 2, input: 0.5);
        h.settle(fa);
        expect(h.looper.transport.countingIn, isFalse);
        expect(h.looper.tracks[1].state, TrackState.recording);
        expect(h.looper.tracks[6].state, TrackState.empty);
        expect(h.looper.tracks[6].undoDepth, 0);
      });
    });

    for (final mode in [
      InteractionMode.fx,
      InteractionMode.record,
      InteractionMode.mute,
    ]) {
      test(
        '${mode.name} cancels unpublished count-in without acquiring audio',
        () {
          _inHarness((h, fa) {
            prepare(h, fa);
            if (mode == InteractionMode.mute) h.control.setMode(mode);
            expect(h.repo.record(channel: 6), EngineResult.ok);
            expect(h.repo.record(channel: 1), EngineResult.ok);
            // No callback or snapshot has published these admitted commands.
            expect(h.looper.transport.countingIn, isFalse);
            if (mode == InteractionMode.fx) {
              h.control.setMode(mode);
            } else {
              h.run(const [_Tap(PedalButton.stop)], fa);
            }
            h.settle(fa);
            h.engine.pump(frames: 96001, input: 0.5);
            h.settle(fa);
            expect(h.looper.transport.countingIn, isFalse);
            expect(
              h.looper.tracks.every((t) => t.state == TrackState.empty),
              isTrue,
            );
            expect(
              h.looper.tracks.every(
                (t) => t.lengthFrames == 0 && t.undoDepth == 0,
              ),
              isTrue,
            );
            expect(h.looper.transport.primaryTrack, -1);
          });
        },
      );
    }

    test(
      'Rec Stop after downbeat but before polling never reacquires the take',
      () {
        _inHarness((h, fa) {
          prepare(h, fa);
          h.control.selectTrack(1);
          expect(h.repo.record(channel: 1), EngineResult.ok);
          h.settle(fa);
          h.engine.pump(frames: 96001, input: 0.5);
          // UI still sees the countdown; Stop must resolve on callback truth.
          expect(h.bloc.state.transport.countingIn, isTrue);
          h
            ..run(const [_Tap(PedalButton.stop)], fa)
            ..settle(fa);
          h.engine.pump(frames: 96001, input: 0.5);
          h.settle(fa);
          expect(h.looper.transport.countingIn, isFalse);
          expect(h.looper.tracks[1].state, TrackState.empty);
          expect(h.looper.tracks[1].undoDepth, 0);
        });
      },
    );
  });

  group('Undo after a Track Hold clear (#1707)', () {
    /// Tracks 1, 2 and 3 hold a take each and play, Track Hold is Clear
    /// track, and [mode] is the interaction mode.
    void threeTakes(_Harness h, FakeAsync fa, InteractionMode mode) {
      for (var channel = 0; channel < 3; channel++) {
        h.control.selectTrack(channel);
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..run(const [_Pump(512, 0.5)], fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..run(const [_Pump(512, 0.5)], fa)
          ..settle(fa);
      }
      unawaited(
        h.control.setPedalSetup(
          h.control.state.pedalSetup.copyWith(trackHold: TrackHold.clearTrack),
        ),
      );
      fa.flushMicrotasks();
      h.control.setMode(mode);
      h.settle(fa);
      for (var channel = 0; channel < 3; channel++) {
        expect(h.looper.tracks[channel].hasContent, isTrue);
        expect(h.looper.tracks[channel].isCapturing, isFalse);
      }
    }

    /// Holds track 2's pedal through the pause and the fill, then lets go.
    void holdClearTrackTwo(_Harness h, FakeAsync fa) {
      h.run(const [_Hold(PedalButton.track2)], fa);
      fa
        ..elapse(const Duration(milliseconds: 1500))
        ..flushMicrotasks();
      h
        ..run(const [_Release(PedalButton.track2)], fa)
        ..settle(fa);
      expect(h.looper.tracks[1].state, TrackState.empty);
      expect(h.looper.tracks[1].clearRestore, isTrue);
    }

    test('in Mute, the Undo pedal brings the cleared track back while track '
        '3 stays selected', () {
      _inHarness((h, fa) {
        threeTakes(h, fa, InteractionMode.mute);
        h.control.selectTrack(2);
        final third = h.looper.tracks[2];
        holdClearTrackTwo(h, fa);
        expect(h.control.state.cursor, 2);
        h
          ..run(const [_Tap(PedalButton.undo)], fa)
          ..settle(fa);
        expect(h.looper.tracks[1].hasContent, isTrue);
        expect(h.looper.tracks[1].clearRestore, isFalse);
        // Track 3's own take is untouched.
        expect(h.looper.tracks[2].undoDepth, third.undoDepth);
        expect(h.looper.tracks[2].hasContent, isTrue);
      });
    });

    test('in Record, the Undo pedal brings it back after the selection '
        'moved on', () {
      _inHarness((h, fa) {
        threeTakes(h, fa, InteractionMode.record);
        holdClearTrackTwo(h, fa);
        // A tap on track 3 only selects it: nothing is capturing.
        h
          ..run(const [_Tap(PedalButton.track3)], fa)
          ..settle(fa);
        expect(h.control.state.cursor, 2);
        final third = h.looper.tracks[2];
        h
          ..run(const [_Tap(PedalButton.undo)], fa)
          ..settle(fa);
        expect(h.looper.tracks[1].hasContent, isTrue);
        expect(h.looper.tracks[2].undoDepth, third.undoDepth);
        expect(h.looper.tracks[2].hasContent, isTrue);
      });
    });

    test('an overdub on the selected track since the clear is what Undo '
        'takes back', () {
      _inHarness((h, fa) {
        threeTakes(h, fa, InteractionMode.mute);
        h.control.selectTrack(2);
        holdClearTrackTwo(h, fa);
        final before = h.looper.tracks[2].undoDepth;
        expect(h.repo.record(channel: 2), EngineResult.ok);
        h
          ..run(const [_Pump(512, 0.5)], fa)
          ..settle(fa);
        expect(h.repo.record(channel: 2), EngineResult.ok);
        h
          ..run(const [_Pump(512, 0.5)], fa)
          ..settle(fa);
        expect(h.looper.tracks[2].undoDepth, before + 1);
        h
          ..run(const [_Tap(PedalButton.undo)], fa)
          ..settle(fa);
        expect(h.looper.tracks[2].undoDepth, before);
        expect(h.looper.tracks[1].state, TrackState.empty);
        expect(h.looper.tracks[1].clearRestore, isTrue);
        // The overdub is taken back; the clear is the next newest edit.
        h
          ..run(const [_Tap(PedalButton.undo)], fa)
          ..settle(fa);
        expect(h.looper.tracks[1].hasContent, isTrue);
        expect(h.looper.tracks[2].undoDepth, before);
      });
    });

    test('a Peel on the selected track since the clear is what Undo takes '
        'back', () {
      _inHarness((h, fa) {
        threeTakes(h, fa, InteractionMode.mute);
        h.control.selectTrack(2);
        // A second layer on track 3, so it has one to peel.
        expect(h.repo.record(channel: 2), EngineResult.ok);
        h
          ..run(const [_Pump(512, 0.5)], fa)
          ..settle(fa);
        expect(h.repo.record(channel: 2), EngineResult.ok);
        h
          ..run(const [_Pump(512, 0.5)], fa)
          ..settle(fa);
        holdClearTrackTwo(h, fa);
        final depth = h.looper.tracks[2].undoDepth;
        final peelable = h.looper.tracks[2].peelDepth;
        expect(peelable, greaterThan(0));
        expect(h.repo.peel(channel: 2), EngineResult.ok);
        h.settle(fa);
        expect(h.looper.tracks[2].undoDepth, depth);
        h
          ..run(const [_Tap(PedalButton.undo)], fa)
          ..settle(fa);
        expect(h.looper.tracks[2].peelDepth, peelable);
        expect(h.looper.tracks[1].state, TrackState.empty);
      });
    });

    test('a later clear is what Undo takes back first', () {
      _inHarness((h, fa) {
        threeTakes(h, fa, InteractionMode.mute);
        h.control.selectTrack(2);
        holdClearTrackTwo(h, fa);
        h.run(const [_Hold(PedalButton.track1)], fa);
        fa
          ..elapse(const Duration(milliseconds: 1500))
          ..flushMicrotasks();
        h
          ..run(const [_Release(PedalButton.track1)], fa)
          ..settle(fa)
          ..run(const [_Tap(PedalButton.undo)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].hasContent, isTrue);
        expect(h.looper.tracks[1].state, TrackState.empty);
        expect(h.looper.tracks[1].clearRestore, isTrue);
      });
    });
  });

  group('corpus (found-bug regressions, replayed every run)', () {
    test('redo after undo-to-empty relights the LED (2026-07-04)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa) // record
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // finalize
          ..settle(fa)
          ..run(const [_Tap(PedalButton.mode)], fa) // -> mute, auto-arms
          ..settle(fa);
        expect(h.frame.trackLeds[0], PedalTrackLed.green);

        // Undo past the base layer: track empties, LED dark.
        h
          ..run(const [_Tap(PedalButton.undo)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.empty);
        expect(h.looper.tracks[0].redoDepth, greaterThan(0));
        expect(h.frame.trackLeds[0], PedalTrackLed.off);

        // Redo: the loop comes back sounding AND green ('sounding-armed-and-
        // green' — the original bug left it dark).
        h
          ..run(const [_LongPressUndo()], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
        expect(h.frame.trackLeds[0], PedalTrackLed.green);
      });
    });

    test('clear-all also wipes undone-to-empty (redo-able) tracks '
        '(2026-07-04)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa)
          ..run(const [_Tap(PedalButton.undo)], fa) // to empty, redo alive
          ..settle(fa);
        expect(h.looper.tracks[0].canRedo, isTrue);

        h
          ..run(const [_Tap(PedalButton.clear)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].canRedo, isFalse); // resurrect path wiped
        expect(h.looper.transport.masterLengthFrames, 0);
      });
    });

    test('redo-from-empty comes back unmuted and audible (2026-07-04)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa)
          ..run(const [_Tap(PedalButton.stop)], fa) // rec-mode stop mutes
          ..settle(fa);
        expect(h.looper.tracks[0].muted, isTrue);

        h
          ..run(const [_Tap(PedalButton.undo)], fa) // to empty (mute kept)
          ..settle(fa)
          ..run(const [_LongPressUndo()], fa) // redo resurrects
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
        expect(h.looper.tracks[0].muted, isFalse); // never silent-playing
      });
    });

    test('a fresh record after undo-to-empty redefines the ghost grid '
        '(2026-07-04)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa) // 256 frames
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa)
          ..run(const [_Tap(PedalButton.undo)], fa) // to empty; grid kept
          ..settle(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // fresh take
          ..run(const [_Pump(400, 0.5)], fa) // LONGER than the dead grid
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa);
        // The new session defines its own length instead of rounding to 256.
        expect(h.looper.transport.masterLengthFrames, 400);
      });
    });

    test('set then clear a lane chain keeps cache == engine (F6)', () {
      _inHarness((h, fa) {
        h
          ..run(const [
            _SetLaneChain(0, 0, [0, 3]),
          ], fa) // drive, reverb
          ..settle(fa);
        expect(h.fxFingerprintViolation(), isNull);

        h
          ..run(const [_SetLaneChain(0, 0, [])], fa) // clear
          ..settle(fa);
        expect(h.fxFingerprintViolation(), isNull);
        expect(h.repo.laneChainFingerprint(0, 0), FxFingerprint.offset);
      });
    });

    test('a staged lane chain survives a dry-monitor record with cache == '
        'engine (F4/F6)', () {
      _inHarness((h, fa) {
        // Stage a lane chain, then record a take through a CLEAN monitor: the
        // lane chain must survive (F4) and cache must still equal engine (F6).
        h
          ..run(const [
            _SetLaneChain(0, 0, [1]),
          ], fa) // filter
          ..settle(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // record from empty
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // finalize
          ..settle(fa);
        expect(h.looper.tracks[0].lanes[0].effects, hasLength(1));
        expect(h.fxFingerprintViolation(), isNull);
      });
    });

    test('recording through a monitor chain copies it onto the lane, cache == '
        'engine (F3/F6)', () {
      _inHarness((h, fa) {
        // A monitor chain on input 0 is snapshot-copied onto the take's lane on
        // record-from-empty; both the copy and the resulting chain must agree.
        h
          ..run(const [
            _SetMonitorChain(0, [2, 3]),
          ], fa) // delay, reverb
          ..settle(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].lanes[0].effects, hasLength(2));
        expect(h.fxFingerprintViolation(), isNull);
      });
    });

    test('clearing a take drops its FX chain so a later dry record does not '
        'inherit it, cache == engine (leftover-from-previous-config)', () {
      _inHarness((h, fa) {
        // Config A: monitor [reverb, delay], record a take onto the lane.
        h
          ..run(const [
            _SetMonitorChain(0, [3, 2]),
          ], fa) // reverb, delay
          ..settle(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].lanes[0].effects, hasLength(2));

        // Erase the take and go dry (a config change), then re-record from
        // empty: the fresh dry take must NOT resurrect A's chain.
        h
          ..run(const [_Tap(PedalButton.clear)], fa)
          ..run(const [_SetMonitorChain(0, [])], fa) // dry monitor
          ..settle(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].lanes[0].effects, isEmpty);
        expect(h.fxFingerprintViolation(), isNull);
      });
    });

    test('monitor FX set then record-from-empty in the SAME turn (no drain) '
        'still lands on the take, cache == engine (snapshot race)', () {
      _inHarness((h, fa) {
        // The regression: set a monitor chain and record from EMPTY with NO
        // ring drain between the two (the widest race window — the engine used
        // to self-snapshot a not-yet-published monitor count and print a dry
        // take). The repo owns the snapshot now, so the take carries the chain
        // and cache == engine holds after the settle.
        h
          ..run(const [
            _SetMonitorThenRecord(0, 0, [2, 3]),
          ], fa) // delay, reverb
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // finalize
          ..settle(fa);
        expect(h.looper.tracks[0].lanes[0].effects, hasLength(2));
        expect(h.fxFingerprintViolation(), isNull);
      });
    });
  });

  group('mute/unmute corpus (auto-unmute + unpark rules, 2026-07-16)', () {
    test('record onto a Stop-muted parked track auto-unmutes '
        '(capturing-never-muted)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa) // record
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // finalize
          ..settle(fa)
          ..run(const [_Tap(PedalButton.stop)], fa) // rec-stop: mute + park
          ..settle(fa);
        expect(h.looper.tracks[0].muted, isTrue);
        expect(h.looper.tracks[0].state, TrackState.stopped);

        // The gap this pins: a record on a muted STOPPED track used to punch
        // into a silent overdub.
        h
          ..run(const [_Bloc('record', 0)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.overdubbing);
        expect(h.looper.tracks[0].muted, isFalse);
      });
    });

    test('recording anything while parked unparks the entire loop '
        '(unpark-on-start)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa) // record t0
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // finalize t0
          ..settle(fa)
          ..run(const [_Bloc('record', 1)], fa) // record t1
          ..pumpLoop(fa)
          ..run(const [_Bloc('record', 1)], fa) // finalize t1
          ..settle(fa)
          ..run(const [_Tap(PedalButton.mode)], fa) // -> mute mode
          ..settle(fa)
          ..run(const [_Tap(PedalButton.stop)], fa) // parkAll
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.stopped);
        expect(h.looper.tracks[1].state, TrackState.stopped);

        // A punch-in on t0 must resume t1 with it — recording in time with
        // the loop requires the loop to be running.
        h
          ..run(const [_Bloc('record', 0)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.overdubbing);
        expect(h.looper.tracks[1].state, TrackState.playing);
      });
    });

    for (final (name, presses) in [
      ('before it', const [_Bloc('stop', 0), _Bloc('clear', 1)]),
      ('after it', const [_Bloc('clear', 1), _Bloc('stop', 0)]),
    ]) {
      test('Undo of a Clear leaves a track stopped that was stopped $name '
          '(nightly seed 113196435)', () {
        _inHarness((h, fa) {
          h
            ..run(const [_Tap(PedalButton.recPlay)], fa) // record t0
            ..pumpLoop(fa)
            ..run(const [_Tap(PedalButton.recPlay)], fa)
            ..settle(fa)
            ..run(const [_Bloc('record', 1)], fa)
            ..pumpLoop(fa)
            ..run(const [_Bloc('record', 1)], fa)
            ..settle(fa)
            ..run([presses.first], fa)
            ..settle(fa)
            ..run([presses.last], fa)
            ..settle(fa);
          final pre = h.looper;
          expect(pre.isPlaying, isFalse);

          h
            ..run(const [_Bloc('undo', 1)], fa)
            ..settle(fa);
          expect(h.looper.tracks[0].state, TrackState.stopped);
          expect(h.looper.tracks[1].state, TrackState.playing);
          final moved = LooperTransition(pre: pre, post: h.looper);
          for (final rule in controlTransitionRules) {
            expect(rule.check(moved), isNull, reason: rule.name);
          }
        });
      });
    }

    test('playing anything while parked unparks the loop with mutes '
        'preserved', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa)
          ..run(const [_Bloc('record', 1)], fa)
          ..pumpLoop(fa)
          ..run(const [_Bloc('record', 1)], fa)
          ..settle(fa)
          ..run(const [_Bloc('mute', 1)], fa) // t1 muted (still running)
          ..run(const [_Bloc('stop', 0), _Bloc('stop', 1)], fa) // park
          ..settle(fa);
        expect(h.looper.tracks[1].muted, isTrue);
        expect(h.looper.tracks[0].state, TrackState.stopped);
        expect(h.looper.tracks[1].state, TrackState.stopped);

        // Unparking un-freezes; it does not un-silence.
        h
          ..run(const [_Bloc('play', 0)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
        expect(h.looper.tracks[1].state, TrackState.playing);
        expect(h.looper.tracks[1].muted, isTrue);
        expect(h.looper.tracks[0].muted, isFalse);
      });
    });

    test('a deselected parked-resume member comes back muted, matching its '
        'dark preview (parked-preview-matches-resume)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa)
          ..run(const [_Bloc('record', 1)], fa)
          ..pumpLoop(fa)
          ..run(const [_Bloc('record', 1)], fa)
          ..settle(fa)
          ..run(const [_Tap(PedalButton.mode)], fa) // -> mute mode
          ..settle(fa)
          ..run(const [_Tap(PedalButton.stop)], fa) // parkAll, latch {0,1}
          ..settle(fa)
          ..run(const [_Tap(PedalButton.track2)], fa) // deselect t1
          ..settle(fa);
        expect(h.control.state.parkedResume, {0});
        expect(h.frame.trackLeds[1], PedalTrackLed.off); // the dark promise

        // Rec/Play resumes the member sounding; the engine unparks t1 too,
        // but muted — running in phase, silent, exactly as previewed.
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
        expect(h.looper.tracks[0].muted, isFalse);
        expect(h.looper.tracks[1].state, TrackState.playing);
        expect(h.looper.tracks[1].muted, isTrue);
        expect(h.frame.trackLeds[0], PedalTrackLed.green);
        expect(h.frame.trackLeds[1], PedalTrackLed.off);
      });
    });

    test('mute during an overdub punches out, then lands '
        '(capturing-never-muted)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // finalize -> playing
          ..settle(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // punch into overdub
          ..run(const [_Pump(64, 0.5)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.overdubbing);

        h
          ..run(const [_MuteTrack(0, muted: true)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing); // punched out
        expect(h.looper.tracks[0].muted, isTrue); // the mute landed
      });
    });

    test('mute during a defining recording rides the deferred seam-crossfade '
        'finalize and lands with it', () {
      _inHarness((h, fa) {
        // 1200 frames >= 2 * the 480-frame seam window, so this finalize
        // DEFERS (the track keeps RECORDING through the crossfade capture) —
        // the widest capturing-never-muted race window there is.
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..run(const [_Pump(1200, 0.5)], fa)
          ..run(const [_MuteTrack(0, muted: true)], fa) // punch-out + defer
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.recording); // deferring
        expect(h.looper.tracks[0].muted, isFalse); // pending, not applied

        h
          ..run(const [_Pump(600, 0.5)], fa) // completes the crossfade
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
        expect(h.looper.tracks[0].muted, isTrue);
        expect(h.looper.transport.masterLengthFrames, 1200);
      });
    });

    test('redo-from-empty while parked unparks the rest of the loop', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa)
          ..run(const [_Bloc('record', 1)], fa)
          ..pumpLoop(fa)
          ..run(const [_Bloc('record', 1)], fa)
          ..settle(fa)
          ..run(const [_Tap(PedalButton.mode)], fa) // -> mute mode
          ..settle(fa)
          ..run(const [_Tap(PedalButton.stop)], fa) // parkAll
          ..settle(fa)
          // The configured MODE Press returns from Mute to Record.
          ..run(const [_Tap(PedalButton.mode)], fa) // -> rec (cursor 0)
          ..settle(fa)
          ..run(const [_Tap(PedalButton.undo)], fa) // t0 -> empty, redo-able
          ..settle(fa);
        expect(h.control.state.mode, InteractionMode.record);
        expect(h.looper.tracks[0].state, TrackState.empty);
        expect(h.looper.tracks[1].state, TrackState.stopped);

        // The resurrect auto-plays — a start from a held transport, so t1
        // must come back with it.
        h
          ..run(const [_LongPressUndo()], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
        expect(h.looper.tracks[1].state, TrackState.playing);
      });
    });

    test('a live capture survives the Rec->Mute mode switch and keeps '
        'recording until Rec/Play finalizes it back in Rec mode '
        '(2026-07-16)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa) // start a fresh take
          ..run(const [_Pump(100, 0.5)], fa)
          ..settle(fa) // the cubit's polled snapshot sees the capture
          ..run(const [_Tap(PedalButton.mode)], fa) // -> mute mode
          ..settle(fa);
        // The mode toggle is a view change, not a transport action: the
        // take must still be recording (it used to be force-finalized).
        expect(h.looper.tracks[0].state, TrackState.recording);
        expect(h.control.state.mode, InteractionMode.mute);

        // It keeps accumulating through Mute. A second MODE tap returns to
        // Record under the configured Press action without ending the take.
        h
          ..run(const [_Pump(100, 0.5)], fa)
          ..run(const [_Tap(PedalButton.mode)], fa) // -> rec
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.recording);

        // ...and the user's own Rec/Play finalizes it at the FULL length:
        // both halves of the capture, either side of the round-trip.
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
        expect(h.looper.transport.masterLengthFrames, 200);
      });
    });

    test('an overdub survives the Rec->Mute mode switch (2026-07-16)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // loop plays
          ..settle(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // punch into overdub
          ..run(const [_Pump(64, 0.5)], fa)
          ..settle(fa) // the cubit's polled snapshot sees the overdub
          ..run(const [_Tap(PedalButton.mode)], fa) // -> mute mode
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.overdubbing);

        h
          ..run(const [_Tap(PedalButton.mode)], fa) // -> rec
          ..run(const [_Tap(PedalButton.recPlay)], fa) // punch out
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
      });
    });

    test('mute punch-out clears a pending quantized arm — no spurious '
        'overdub at the next loop top', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // 256 grid, t0 playing
          ..settle(fa)
          ..run(const [_SetQuantize(enabled: true)], fa)
          ..settle(fa) // confirm timing before acquiring a new recording
          ..run(const [_Bloc('record', 1)], fa) // arms a quantized START
          ..run(const [_Pump(256, 0.5)], fa) // fires: t1 recording
          ..run(const [_Pump(64, 0.5)], fa) // capture something real
          ..settle(fa);
        expect(h.looper.tracks[1].state, TrackState.recording);

        // Arm the quantized FINALIZE, then mute before the boundary: the
        // mute punches out now and must also clear the arm — a stale arm
        // would re-fire at the loop top and start an overdub whose
        // capture-start auto-unmute overrides this very mute.
        h
          ..run(const [_Bloc('record', 1)], fa) // arm finalize at loop top
          ..run(const [_MuteTrack(1, muted: true)], fa) // punch out + mute
          ..settle(fa)
          ..run(const [_Pump(256, 0.5)], fa) // cross the boundary
          ..settle(fa);
        expect(h.looper.tracks[1].state, TrackState.playing);
        expect(h.looper.tracks[1].muted, isTrue); // the mute stuck
      });
    });

    test('mute-mode Rec/Play resume leaves a live capture alone (does not '
        'punch it out as a deselected member)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa)
          ..run(const [_Bloc('record', 1)], fa)
          ..pumpLoop(fa)
          ..run(const [_Bloc('record', 1)], fa)
          ..settle(fa)
          ..run(const [_Tap(PedalButton.mode)], fa) // -> mute mode
          ..settle(fa)
          ..run(const [_Tap(PedalButton.stop)], fa) // park, latch {0,1}
          ..settle(fa)
          // A fresh take on empty t2 while parked: it records (unparking 0
          // and 1), then the user stops 0 and 1 again mid-take.
          ..run(const [_Bloc('record', 2)], fa)
          ..run(const [_Pump(64, 0.5)], fa)
          ..run(const [_Bloc('stop', 0), _Bloc('stop', 1)], fa)
          ..settle(fa);
        expect(h.looper.tracks[2].state, TrackState.recording);

        // Rec/Play resumes the latched members. Track 2 is NOT a deselected
        // member — it is a live take, and must keep recording unmuted.
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
        expect(h.looper.tracks[1].state, TrackState.playing);
        expect(h.looper.tracks[2].state, TrackState.recording);
        expect(h.looper.tracks[2].muted, isFalse);
      });
    });

    test('FX mode: track stomps carry chain state into the trackLeds, and '
        'Stop stops the loop without touching a chain (part 5b, #1229)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // t0 holds a loop
          ..settle(fa)
          ..run(const [_SetMode(InteractionMode.fx)], fa)
          ..settle(fa);
        // The frame round-trips the REAL codec here, bound to the on-screen
        // pedal — which always speaks the newest protocol, so FX arrives as
        // FX and the chain LEDs as blue (no B10 downgrade to undo).
        expect(h.frame.mode, PedalMode.fx);
        expect(h.frame.trackLeds[0], PedalTrackLed.blue);

        // A track stomp bypasses that track's chain: its LED goes dark.
        h
          ..run(const [_Tap(PedalButton.track1)], fa)
          ..settle(fa);
        expect(h.repo.trackChainEnabled(0), isFalse);
        expect(h.frame.trackLeds[0], PedalTrackLed.off);

        // Give tracks 1 and 2 real Track-stage chains; 3..7 stay chain-less.
        h.repo
          ..setTrackEffects(
            channel: 1,
            effects: [BuiltInEffect(type: TrackEffectType.drive)],
          )
          ..setTrackEffects(
            channel: 2,
            effects: [BuiltInEffect(type: TrackEffectType.reverb)],
          );
        // Stop keeps its job in FX mode (FxPedals): it stops the loop. It is
        // not the Track FX off command (#1229): no chain changes, no LED
        // goes dark.
        h
          ..settle(fa)
          ..run(const [_Tap(PedalButton.stop)], fa)
          ..settle(fa);
        for (final channel in [1, 2, 3, 4, 5, 6, 7]) {
          expect(h.repo.trackChainEnabled(channel), isTrue);
        }
        for (final channel in [1, 2]) {
          expect(h.frame.trackLeds[channel], PedalTrackLed.blue);
        }
        expect(h.looper.tracks[0].state, TrackState.stopped);
      });
    });

    test('FX mode: Clear is inert — a stray stomp cannot erase the set — and '
        'Rec/Play keeps its job (part 5b)', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa)
          ..run(const [_SetMode(InteractionMode.fx)], fa)
          ..settle(fa)
          ..run(const [_Tap(PedalButton.clear)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing); // still there
        expect(h.control.state.mode, InteractionMode.fx); // no home-and-reset
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.overdubbing);
        expect(h.control.state.mode, InteractionMode.fx);
      });
    });

    test('a quantized punch-in armed on a muted track auto-unmutes when the '
        'boundary fires it', () {
      _inHarness((h, fa) {
        h
          ..run(const [_Tap(PedalButton.recPlay)], fa)
          ..pumpLoop(fa)
          ..run(const [_Tap(PedalButton.recPlay)], fa) // 256-frame loop plays
          ..settle(fa)
          ..run(const [_SetQuantize(enabled: true)], fa)
          ..settle(fa) // confirm timing before acquiring a new overdub
          ..run(const [_Bloc('record', 0)], fa) // arms for the next loop top
          ..run(const [_MuteTrack(0, muted: true)], fa) // muted while armed
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.playing);
        expect(h.looper.tracks[0].muted, isTrue);

        // The boundary fires the punch-in: recording starts, so the user's
        // own rule applies — starting to record unmutes.
        h
          ..run(const [_Pump(256, 0.5)], fa)
          ..settle(fa);
        expect(h.looper.tracks[0].state, TrackState.overdubbing);
        expect(h.looper.tracks[0].muted, isFalse);
      });
    });
  });

  test('seeded random sequences hold every invariant', () {
    const seeds = int.fromEnvironment('SEGNO_FUZZ_SEEDS', defaultValue: 12);
    const steps = int.fromEnvironment('SEGNO_FUZZ_STEPS', defaultValue: 120);
    const baseSeed = int.fromEnvironment('SEGNO_FUZZ_BASE', defaultValue: 6407);

    // The sequence being played, for a run that crashes or hangs and so never
    // says it itself.
    const progress = String.fromEnvironment('SEGNO_FUZZ_PROGRESS');

    for (var i = 0; i < seeds; i++) {
      final seed = baseSeed + i * 7919;
      if (progress.isNotEmpty) File(progress).writeAsStringSync('$seed');
      final actions = _generate(seed, steps);
      final failure = _replay(actions);
      if (failure == null) continue;

      final shrunk = _shrink(actions);
      final repro = shrunk.map((a) => a.describe()).join(',\n  ');
      fail(
        'seed $seed violated the spec: $failure\n'
        'shrunk repro (${shrunk.length}/${actions.length} steps):\n'
        '[\n  $repro\n]',
      );
    }
  });
}

// ---------------------------------------------------------------------------
// Harness: the full real stack under FakeAsync-controlled time.
// ---------------------------------------------------------------------------

class _Harness {
  new(FakeAsync fa) {
    engine = PumpedNativeEngine();
    ticker = StreamController<void>.broadcast(sync: true);
    reconnectTicker = StreamController<void>.broadcast(sync: true);
    // A real temp dir rather than '.': `arm()`'s directory creation never
    // actually completes inside this FakeAsync zone today (real dart:io
    // async ops don't run there), so this is defense-in-depth, not a fix for
    // an observed leak — if a MODE long-press ever fires for real in a fuzz
    // sequence, or `arm()` picks up sync file I/O, this is what stands
    // between that and polluting the repo working directory.
    tempDir = Directory.systemTemp.createTempSync('segno_control_fuzz');
    repo = LooperRepository(
      engine: engine,
      ticker: ticker.stream,
      reconnectTicker: reconnectTicker.stream,
    );
    repo.startEngine(
      const EngineConfig(
        sampleRate: 48000,
        inputChannels: 1,
        outputChannels: 1,
        maxLoopFrames: 48000,
      ),
    );
    final settings = SettingsRepository(store: FakeKeyValueStore());
    final fxPersistence = FxChainPersistence(looper: repo);
    final mixSettings = testMixSettings(repo);
    bloc = LooperBloc(
      fxPersistence: fxPersistence,
      repository: repo,
      mixSettings: mixSettings,
    );
    sim = FakePedalLink();
    pedalRepo = PedalRepository(sim);
    sim.hello();
    _helloTimer = Timer.periodic(
      const Duration(milliseconds: PedalLinkCodec.helloIntervalMs),
      (_) => sim.hello(),
    );
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => tempDir.path,
    );
    final ownedFade = testFadeSettings();
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: fxPersistence,
      looper: repo,
      mixSettings: mixSettings,
      pedal: pedalRepo,
      settings: settings,
      performance: performance,
      fadeSettings: ownedFade,
      ownedValues: OwnedValuePort(
        looper: repo,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: ownedFade,
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    cubit = PedalCubit(pedal: pedalRepo); // LED frames round-trip the codec
    settle(fa);
  }

  late final Directory tempDir;
  late final PumpedNativeEngine engine;
  late final StreamController<void> ticker;
  late final StreamController<void> reconnectTicker;
  late final LooperRepository repo;
  late final LooperBloc bloc;
  late final FakePedalLink sim;
  late final PedalRepository pedalRepo;
  late final Timer _helloTimer;
  late final PerformanceRepository performance;
  late final ControlCubit control;
  late final PedalCubit cubit;

  /// The switches physically down, as the board last reported them: the
  /// oracle the held-pedal light is checked against.
  final Set<PedalButton> _held = {};

  LooperState get looper => repo.state;
  PedalStateFrame get frame => sim.lastFrame ?? PedalStateFrame.blank();

  ControlContext get context => ControlContext(
    looper: looper,
    overlay: control.state,
    frame: frame,
    pressed: _held,
  );

  /// The FX-state invariant, checked only while the engine is running (a
  /// stopped engine holds a stale published chain the cache legitimately
  /// leads): every lane / monitor's cached chain fingerprint must equal the
  /// published-chain fingerprint. Returns a violation message or null.
  ///
  /// This is the F6 safety net — it catches a wiped lane (F4) and any
  /// cache/engine drift the fuzz alphabet's FX actions (set/clear lane +
  /// monitor chains, record-over) can produce. Session-load leftovers (the F2 /
  /// F2c class) are out of the FakeAsync alphabet's reach — real file I/O can't
  /// run under FakeAsync — and are covered by the dedicated round-trip test
  /// (test/session/session_fx_roundtrip_test.dart), which asserts this same
  /// cache == engine equality after a save → clear → load.
  String? fxFingerprintViolation() {
    if (!looper.transport.deviceRunning) return null;
    for (var channel = 0; channel < looper.tracks.length; channel++) {
      final lanes = looper.tracks[channel].lanes.length;
      for (var lane = 0; lane < (lanes < 1 ? 1 : lanes); lane++) {
        final cache = repo.laneChainFingerprint(channel, lane);
        final engineFp = engine.laneFxFingerprint(channel: channel, lane: lane);
        if (cache != engineFp) {
          return 'lane ($channel,$lane) cache fp $cache != engine $engineFp';
        }
      }
    }
    for (var input = 0; input < kMaxMonitoredInputs; input++) {
      final cache = repo.monitorChainFingerprint(input);
      final engineFp = engine.monitorFxFingerprint(input: input);
      if (cache != engineFp) {
        return 'monitor $input cache fp $cache != engine $engineFp';
      }
    }
    return null;
  }

  /// One engine block + one snapshot poll + microtask flush, twice — the
  /// "settled" point the invariant spec is defined over.
  void settle(FakeAsync fa) {
    for (var i = 0; i < 2; i++) {
      engine.pump(frames: 0);
      ticker.add(null);
      fa.flushMicrotasks();
    }
  }

  /// Records one full base loop's worth of input (the corpus default).
  void pumpLoop(FakeAsync fa) => run(const [_Pump(256, 0.5)], fa);

  void run(List<_FuzzAction> actions, FakeAsync fa) {
    for (final action in actions) {
      action.apply(this, fa);
      fa.flushMicrotasks();
    }
  }

  void dispose(FakeAsync fa) {
    _helloTimer.cancel();
    unawaited(control.close());
    unawaited(cubit.close());
    unawaited(bloc.close());
    performance.dispose();
    fa.flushMicrotasks();
    unawaited(repo.dispose());
    fa.flushMicrotasks();
    unawaited(ticker.close());
    unawaited(reconnectTicker.close());
    fa.flushMicrotasks();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  }
}

void _inHarness(void Function(_Harness h, FakeAsync fa) body) {
  FakeAsync().run((fa) {
    final h = _Harness(fa);
    try {
      body(h, fa);
    } finally {
      h.dispose(fa);
    }
  });
}

// ---------------------------------------------------------------------------
// Actions: the fuzz alphabet. Every action is replayable and printable.
// ---------------------------------------------------------------------------

sealed class _FuzzAction {
  const new();
  void apply(_Harness h, FakeAsync fa);
  String describe();
}

class _Tap extends _FuzzAction {
  const new(this.button);
  final PedalButton button;
  @override
  void apply(_Harness h, FakeAsync fa) {
    // A tap ends with the switch up, even one a _Hold left down: the oracle
    // of what is physically held must say so, or a held light it expects
    // outlives the release the board already sent.
    h._held.remove(button);
    h.sim
      ..press(button, down: true)
      ..press(button, down: false);
  }

  @override
  String describe() => '_Tap(PedalButton.${button.name})';
}

class _Hold extends _FuzzAction {
  const new(this.button);
  final PedalButton button;
  @override
  void apply(_Harness h, FakeAsync fa) {
    if (h._held.add(button)) h.sim.press(button, down: true);
  }

  @override
  String describe() => '_Hold(PedalButton.${button.name})';
}

class _Release extends _FuzzAction {
  const new(this.button);
  final PedalButton button;
  @override
  void apply(_Harness h, FakeAsync fa) {
    if (h._held.remove(button)) h.sim.press(button, down: false);
  }

  @override
  String describe() => '_Release(PedalButton.${button.name})';
}

class _LongPressUndo extends _FuzzAction {
  const new();
  @override
  void apply(_Harness h, FakeAsync fa) {
    h._held.remove(PedalButton.undo);
    h.sim.press(PedalButton.undo, down: true);
    fa
      // Cross the accepted 800 ms default without deriving the oracle from
      // the production gesture helper.
      ..elapse(const Duration(milliseconds: 850))
      ..flushMicrotasks();
    h.sim.press(PedalButton.undo, down: false);
  }

  @override
  String describe() => '_LongPressUndo()';
}

class _Encoder extends _FuzzAction {
  const new(this.delta);
  final int delta;
  @override
  // A stage turn as EncoderNavigation routes it (#1276).
  void apply(_Harness h, FakeAsync fa) => h.control.encoderTurned(delta);
  @override
  String describe() => '_Encoder($delta)';
}

class _Bloc extends _FuzzAction {
  const new(this.kind, this.channel);
  final String kind;
  final int channel;
  @override
  void apply(_Harness h, FakeAsync fa) {
    switch (kind) {
      case 'record':
        h.bloc.add(LooperRecordPressed(channel));
      case 'stop':
        h.bloc.add(LooperStopPressed(channel));
      case 'play':
        h.bloc.add(LooperPlayPressed(channel));
      case 'clear':
        h.bloc.add(LooperClearPressed(channel));
      case 'undo':
        h.bloc.add(LooperUndoPressed(channel));
      case 'redo':
        h.bloc.add(LooperRedoPressed(channel));
      case 'mute':
        h.bloc.add(LooperMuteToggled(channel));
      case 'clearAll':
        // The on-screen clear-all path IS the unified intent now.
        h.control.clearAll();
    }
  }

  @override
  String describe() => "_Bloc('$kind', $channel)";
}

class _Select extends _FuzzAction {
  const new(this.channel);
  final int channel;
  @override
  void apply(_Harness h, FakeAsync fa) => h.control.selectTrack(channel);
  @override
  String describe() => '_Select($channel)';
}

class _ToggleMode extends _FuzzAction {
  const new();
  @override
  void apply(_Harness h, FakeAsync fa) => h.control.toggleMode();
  @override
  String describe() => '_ToggleMode()';
}

/// Jumps straight to one mode, skipping the cycle's intermediate stops — the
/// only way to reach Rec from Mute without passing through FX (whose entry
/// finalizes a live capture, A5).
class _SetMode extends _FuzzAction {
  const new(this.mode);
  final InteractionMode mode;
  @override
  void apply(_Harness h, FakeAsync fa) => h.control.setMode(mode);
  @override
  String describe() => '_SetMode(InteractionMode.${mode.name})';
}

class _Pump extends _FuzzAction {
  const new(this.frames, this.input);
  final int frames;
  final double input;
  @override
  void apply(_Harness h, FakeAsync fa) =>
      h.engine.pump(frames: frames, input: input);
  @override
  String describe() => '_Pump($frames, $input)';
}

class _Tick extends _FuzzAction {
  const new();
  @override
  void apply(_Harness h, FakeAsync fa) => h.ticker.add(null);
  @override
  String describe() => '_Tick()';
}

class _Elapse extends _FuzzAction {
  const new(this.ms);
  final int ms;
  @override
  void apply(_Harness h, FakeAsync fa) => fa.elapse(Duration(milliseconds: ms));
  @override
  String describe() => '_Elapse($ms)';
}

/// Direct repository-level track mute/unmute — unlike `_Bloc('mute', c)` (a
/// snapshot-read toggle) this sets an absolute value, so shrunk repros stay
/// deterministic and mute-during-capture windows are directly reachable.
class _MuteTrack extends _FuzzAction {
  const new(this.channel, {required this.muted});
  final int channel;
  final bool muted;
  @override
  void apply(_Harness h, FakeAsync fa) =>
      h.repo.setMute(muted: muted, channel: channel);
  @override
  String describe() => '_MuteTrack($channel, muted: $muted)';
}

/// Toggles global quantized recording, reaching the armed (deferred-fire)
/// record paths — and their interplay with mutes and parks — that the
/// immediate paths never exercise.
class _SetQuantize extends _FuzzAction {
  const new({required this.enabled});
  final bool enabled;
  @override
  void apply(_Harness h, FakeAsync fa) => h.repo.setRecordTiming(
    RecordTiming.of(
      quantize: enabled,
      division: h.repo.sessionTransport.quantizeDiv,
    ),
  );
  @override
  String describe() => '_SetQuantize(enabled: $enabled)';
}

/// A small palette of built-in types the FX actions draw from (index into
/// [TrackEffectType.values] skipping `none`, which is a bypass, not an entry).
const List<TrackEffectType> _fxPalette = [
  TrackEffectType.drive,
  TrackEffectType.filter,
  TrackEffectType.delay,
  TrackEffectType.reverb,
];

/// Sets lane [lane] of track [channel]'s chain to [types] (empty clears it),
/// straight through the repository — the same call the bloc makes.
class _SetLaneChain extends _FuzzAction {
  const new(this.channel, this.lane, this.types);
  final int channel;
  final int lane;
  final List<int> types; // indices into _fxPalette

  @override
  void apply(_Harness h, FakeAsync fa) => h.repo.setLaneEffects(
    channel: channel,
    lane: lane,
    effects: [for (final t in types) BuiltInEffect(type: _fxPalette[t])],
  );

  @override
  String describe() => '_SetLaneChain($channel, $lane, $types)';
}

/// Sets monitor input [input]'s chain to [types] (empty clears it).
class _SetMonitorChain extends _FuzzAction {
  const new(this.input, this.types);
  final int input;
  final List<int> types;

  @override
  void apply(_Harness h, FakeAsync fa) => h.repo.setMonitorEffects(
    input: input,
    effects: [for (final t in types) BuiltInEffect(type: _fxPalette[t])],
  );

  @override
  String describe() => '_SetMonitorChain($input, $types)';
}

/// Sets monitor input [input]'s chain to [types] AND records track [channel]
/// from empty in the SAME turn — no ring drain between the monitor push and the
/// record snapshot. This is the ordering that exposed the snapshot race: the
/// engine's self-snapshot read a not-yet-published monitor count and printed a
/// dry take. The repository owns the snapshot now, so the take must still carry
/// the chain and cache == engine must hold after the next settle.
class _SetMonitorThenRecord extends _FuzzAction {
  const new(this.input, this.channel, this.types);
  final int input;
  final int channel;
  final List<int> types;

  @override
  void apply(_Harness h, FakeAsync fa) {
    h.repo.setMonitorEffects(
      input: input,
      effects: [for (final t in types) BuiltInEffect(type: _fxPalette[t])],
    );
    h.bloc.add(LooperRecordPressed(channel));
  }

  @override
  String describe() => '_SetMonitorThenRecord($input, $channel, $types)';
}

// ---------------------------------------------------------------------------
// Generation, replay, shrinking.
// ---------------------------------------------------------------------------

/// Hand-rolled xorshift PRNG — deterministic across platforms and runs.
class _Rng {
  new(int seed) : _s = seed == 0 ? 0x9E3779B9 : seed;
  int _s;
  int next(int max) {
    var x = _s;
    x ^= (x << 13) & 0xFFFFFFFF;
    x ^= x >>> 17;
    x ^= (x << 5) & 0xFFFFFFFF;
    _s = x & 0xFFFFFFFF;
    return _s % max;
  }
}

List<_FuzzAction> _generate(int seed, int steps) {
  final rng = _Rng(seed);
  const buttons = PedalButton.values;
  final actions = <_FuzzAction>[];
  // A short random chain of palette indices (length 0..3; 0 = clear the chain).
  List<int> types() => [
    for (var k = 0, n = rng.next(4); k < n; k++) rng.next(_fxPalette.length),
  ];
  for (var i = 0; i < steps; i++) {
    final roll = rng.next(100);
    actions.add(switch (roll) {
      < 26 => _Tap(buttons[rng.next(buttons.length)]),
      < 32 => _Hold(buttons[rng.next(buttons.length)]),
      < 37 => _Release(buttons[rng.next(buttons.length)]),
      < 41 => const _LongPressUndo(),
      < 44 => _Encoder(rng.next(17) - 8),
      < 60 => _Bloc(
        const [
          'record',
          'stop',
          'play',
          'clear',
          'undo',
          'redo',
          'mute',
          'clearAll',
        ][rng.next(8)],
        rng.next(8),
      ),
      < 65 => _Select(rng.next(8)),
      < 68 => const _ToggleMode(),
      // NB: no `_SetMode` in the random alphabet. FX and custom are already
      // reachable here — `_Tap`/`_ToggleMode` walk the cycle — and giving one
      // its own band would have taken draws from `_Pump` (the only action that
      // feeds audio in, so the only way tracks gain content) and shifted every
      // subsequent draw, replacing the sequences the fixed seeds have explored
      // rather than adding to them. `_SetMode` stays a corpus-only action.
      < 78 => _Pump(const [0, 1, 17, 256, 300][rng.next(5)], 0.5),
      < 82 => const _Tick(),
      < 85 => _Elapse(const [5, 50, 850][rng.next(3)]),
      // FX actions (the F6 alphabet): set/clear a lane or monitor chain, or the
      // race ordering — monitor-then-record with no drain between. Input is
      // pinned to 0 (not randomized like _SetMonitorChain): a track's lane 0
      // records input 0 by default, so only a monitor on input 0 reaches the
      // recorded lane — the ordering under test.
      < 88 => _SetLaneChain(rng.next(4), rng.next(2), types()),
      < 90 => _SetMonitorChain(rng.next(4), types()),
      < 92 => _SetMonitorThenRecord(0, rng.next(4), types()),
      // The mute/unpark alphabet: absolute mutes reach mute-during-capture
      // windows the bloc toggle can only hit by luck, and quantize toggles
      // open the armed (deferred-fire) record paths and their interplay with
      // mutes and parks.
      < 98 => _MuteTrack(rng.next(8), muted: rng.next(2) == 0),
      _ => _SetQuantize(enabled: rng.next(2) == 0),
    });
  }
  return actions;
}

/// Replays [actions] on a fresh harness; returns the first violation message
/// (with its step index) or null when the whole sequence stays clean.
String? _replay(List<_FuzzAction> actions) {
  String? failure;
  FakeAsync().run((fa) {
    final h = _Harness(fa);
    try {
      for (var i = 0; i < actions.length; i++) {
        // The settled state BEFORE this step — the transition rules predicate
        // over (pre, post) pairs around one action.
        final pre = h.looper;
        try {
          actions[i].apply(h, fa);
          fa.flushMicrotasks();
          h.settle(fa);
        } on Object catch (e) {
          // The projection-time debug assert can throw mid-sequence: that IS
          // a spec violation, attributed to this step.
          failure = 'step $i (${actions[i].describe()}): $e';
          return;
        }
        final violations = checkControlInvariants(h.context)
          ..addAll(
            checkControlTransitionRules(
              LooperTransition(pre: pre, post: h.looper),
            ),
          );
        if (violations.isNotEmpty) {
          failure = 'step $i (${actions[i].describe()}): ${violations.first}';
          return;
        }
        final fx = h.fxFingerprintViolation();
        if (fx != null) {
          failure = 'step $i (${actions[i].describe()}): $fx';
          return;
        }
      }
    } finally {
      try {
        h.dispose(fa);
      } on Object {
        // Teardown after a violation can cascade; the original failure wins.
      }
    }
  });
  return failure;
}

/// Greedy one-pass delta shrink: drop each action once; keep the drop when
/// the sequence still fails. Bounded, simple, good enough for repro output.
List<_FuzzAction> _shrink(List<_FuzzAction> actions) {
  var current = List.of(actions);
  for (var i = current.length - 1; i >= 0; i--) {
    if (current.length <= 1) break;
    final candidate = List.of(current)..removeAt(i);
    if (_replay(candidate) != null) current = candidate;
  }
  return current;
}
