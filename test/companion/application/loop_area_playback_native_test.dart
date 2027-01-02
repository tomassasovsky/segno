@Tags(['fuzz'])
library;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/companion/application/loop_area.dart';

import '../helpers/companion_rig.dart';
import '../helpers/full_disk.dart';

extension on CompanionRig {
  PlaybackInfo get playback => shown(StateKeys.playback);
}

const _done = CommandAnswer.ok();
const _half = LoopQuantize(LoopQuantizeNote.eighth, amount: 50);

/// One of each, other than how a console is that nobody set.
const _changes = <Command>[
  SetTrackStart(TrackStart.aligned),
  SetTrackStop(TrackStop.end),
  SetStopInTracks(StopInTracks.stop),
  SetPlaysOnce(once: true),
  SetPlaysOnce(channel: 1, once: false),
  SetFollowsTempo(follows: false),
  SetFollowsTempo(channel: 1, follows: true),
  SetPitchMode(pitch: PitchMode.followsSpeed),
  SetPitchMode(channel: 1, pitch: PitchMode.unchanged),
  SetQuantize(quantize: _half),
  SetQuantize(channel: 1, quantize: LoopQuantize.off),
];

const _unset = PlaybackInfo(
  start: TrackStart.immediate,
  stop: TrackStop.now,
  stopInTracks: StopInTracks.mute,
  once: false,
  ownOnce: {},
  follows: true,
  ownFollows: {},
  pitch: PitchMode.unchanged,
  ownPitches: {},
  quantize: LoopQuantize.off,
  ownQuantizes: {},
);

void main() {
  group('$LoopArea, how loops play, over the native engine', () {
    test('sets everything, for all tracks and for one, and it is the same '
        'after a restart', () async {
      final rig = await CompanionRig.boot();
      expect(rig.playback, _unset);

      for (final command in _changes) {
        expect(await rig.run(command), _done, reason: '$command');
      }

      const set = PlaybackInfo(
        start: TrackStart.aligned,
        stop: TrackStop.end,
        stopInTracks: StopInTracks.stop,
        once: true,
        ownOnce: {1: false},
        follows: false,
        ownFollows: {1: true},
        pitch: PitchMode.followsSpeed,
        ownPitches: {1: PitchMode.unchanged},
        quantize: _half,
        ownQuantizes: {1: LoopQuantize.off},
      );
      expect(rig.playback, set);
      await rig.close();

      final again = await CompanionRig.boot(
        store: rig.store,
        folder: rig.folder,
      );
      await again.until(() => again.playback == set, what: 'the settings');
    });

    test('takes what a track has of its own away', () async {
      final rig = await CompanionRig.boot();

      for (final command in const <Command>[
        SetPlaysOnce(channel: 1, once: true),
        SetFollowsTempo(channel: 1, follows: false),
        SetPitchMode(channel: 1, pitch: PitchMode.followsSpeed),
        SetQuantize(channel: 1, quantize: _half),
        SetPlaysOnce(channel: 1, once: null),
        SetFollowsTempo(channel: 1, follows: null),
        SetPitchMode(channel: 1, pitch: null),
        SetQuantize(channel: 1, quantize: null),
      ]) {
        expect(await rig.run(command), _done, reason: '$command');
      }

      expect(rig.playback, _unset);
    });

    test('a loop that plays once stops at its end', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0, length: const Duration(seconds: 1));
      bool plays() => rig.looper.state.tracks.first.state == TrackState.playing;
      await rig.until(plays, what: 'the loop');

      expect(await rig.run(const SetPlaysOnce(once: true)), _done);

      await rig.until(() => !plays(), what: 'the end of the loop');
    });

    test('says why there is no beat for the notes', () async {
      final rig = await CompanionRig.boot();

      for (final (mode, missing) in const [
        (LooperMode.song, MissingBeat.song),
        (LooperMode.free, MissingBeat.free),
        (LooperMode.band, null),
      ]) {
        final outcome = await rig.runtime.record.setLooperMode(mode);
        expect(outcome.isOk, isTrue);
        await rig.until(
          () => rig.playback.missingBeat == missing,
          what: 'the beat of ${mode.name}',
        );
      }
    });

    test('what cannot be saved stays as it was', () async {
      final disk = FullDisk();
      final rig = await CompanionRig.boot(store: disk);
      disk.full = true;

      for (final command in _changes) {
        expect(
          await rig.run(command),
          const CommandAnswer.failed(CommandReason.notSaved),
          reason: '$command',
        );
      }

      expect(rig.playback, _unset);
    });

    for (final (command, reason) in const <(Command, CommandReason)>[
      (SetPlaysOnce(once: null), .invalid),
      (SetPlaysOnce(channel: 8, once: true), .notFound),
      (SetFollowsTempo(follows: null), .invalid),
      (SetFollowsTempo(channel: -1, follows: true), .notFound),
      (SetPitchMode(pitch: null), .invalid),
      (SetPitchMode(channel: 8, pitch: null), .notFound),
      (SetQuantize(quantize: null), .invalid),
      (SetQuantize(channel: 8, quantize: _half), .notFound),
      (
        SetQuantize(
          quantize: LoopQuantize(LoopQuantizeNote.eighth, amount: 101),
        ),
        .invalid,
      ),
    ]) {
      test('refuses ${command.toJson()} as ${reason.name}', () async {
        final rig = await CompanionRig.boot();

        expect(await rig.run(command), CommandAnswer.refused(reason));

        expect(rig.playback, _unset);
      });
    }

    for (final (busy, reason, hold) in [
      (
        'a session loads',
        CommandReason.sessionBusy,
        (CompanionRig rig) {
          rig.runtime.fxPersistence.reserveSessionLoad();
          addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);
        },
      ),
      (
        'the console starts its audio',
        CommandReason.notReady,
        (CompanionRig rig) => rig.locked = true,
      ),
    ]) {
      test('changes nothing while $busy', () async {
        final rig = await CompanionRig.boot();
        hold(rig);

        for (final command in _changes) {
          expect(
            await rig.run(command),
            CommandAnswer.refused(reason),
            reason: '$command',
          );
        }

        expect(rig.playback, _unset);
      });
    }
  });
}
