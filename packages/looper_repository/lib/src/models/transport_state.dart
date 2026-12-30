import 'package:audio_values/audio_values.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/src/models/clock_sync.dart';

/// The master loop transport plus the tempo grid, click, and count-in state
/// (plan A1/A2; `2026-07-22-feat-tempo-aware-looper-modes-plan.md`).
///
/// With the grid at every default (no tempo ever set, click off, count-in
/// off) this mirrors the tempo-free transport exactly — the fields are
/// additive, direct projections of the engine snapshot's tempo-grid fields.
class TransportState extends Equatable {
  /// Creates a [TransportState].
  const new({
    this.deviceRunning = false,
    this.masterLengthFrames = 0,
    this.tempoBpm = 0,
    this.tempoSource = TempoSource.none,
    this.tsNum = 4,
    this.tsDen = 4,
    this.syncTempo = true,
    this.quantizeDiv = GridDivision.off,
    this.loopBars = 0,
    this.tempoSettling = false,
    this.loopBeats = 0,
    this.currentBeat = 0,
    this.clickMode = ClickMode.off,
    this.clickMask = 0,
    this.clickVolume = 1,
    this.countInBars = 0,
    this.countingIn = false,
    this.countInBeatsLeft = 0,
    this.looperMode = LooperMode.multi,
    this.primaryTrack = -1,
    this.primaryDesignation = -1,
    this.rhythmTracks = const {0},
    this.songQueuedTrack = -1,
    this.songQueueProgress = 0,
    this.songLastSection = -1,
    this.songQueueRecord = false,
    this.recDub = false,
    this.quantize = false,
    this.autoRecord = false,
    this.overdubDecay = 0,
    this.defaultOneShot = false,
    this.defaultLengthPresetBars = 0,
    this.recordTiming = RecordTiming.immediately,
    this.clock = const ClockStatus(),
  });

  /// Whether the audio device is open and processing.
  ///
  /// Not whether music is playing: the appliance opens the device at boot
  /// and keeps it open, so this holds for its whole uptime. For playing,
  /// read the tracks (`LooperState.isPlaying`).
  final bool deviceRunning;

  /// Master loop length in frames; `0` before the first loop is finalized.
  final int masterLengthFrames;

  /// Denominator-note beats per minute; `0` when [tempoSource] is
  /// [TempoSource.none] (no tempo ever set).
  final double tempoBpm;

  /// Where [tempoBpm] came from (D7 precedence).
  final TempoSource tempoSource;

  /// Time-signature numerator (default `4`).
  final int tsNum;

  /// Time-signature denominator, `4` or `8` (default `4`).
  final int tsDen;

  /// Whether loop↔grid sync is on (default `true`).
  final bool syncTempo;

  /// Musical quantization granularity (default [GridDivision.off]).
  final GridDivision quantizeDiv;

  /// Whole bars in the master loop, or `0` when no grid relationship exists
  /// or its beats do not make whole bars ([loopBeats]).
  final int loopBars;

  /// Whether the beat analysis is still deciding a free first take's bars
  /// (#1936), a few milliseconds after the take closes (a second at most).
  /// The tempo, [loopBars] and [loopBeats] read as none meanwhile: the
  /// length's provisional reading is not shown, so they never flip.
  final bool tempoSettling;

  /// Whole beats (denominator notes) in the master loop, the grid's own
  /// count, or `0` with no grid. A Divide of a sole 1- or 3-bar loop keeps
  /// the tempo and leaves 2 or 6 beats with [loopBars] `0` (#1168).
  final int loopBeats;

  /// Beat index (`0..tsNum-1`) within the bar; `0` when idle.
  final int currentBeat;

  /// Click audibility mode (default [ClickMode.off]).
  final ClickMode clickMode;

  /// Bitmask of hardware output channels the click sounds on. Default `0`.
  final int clickMask;

  /// Click volume in `0..LE_MAX_GAIN` (default `1`).
  final double clickVolume;

  /// Count-in length in measures; `0` = off (default). The repository's
  /// held value (slice 2b), which a Sound start clears (D9) and which reads
  /// right while the engine is stopped.
  final int countInBars;

  /// Whether a count-in is currently running.
  final bool countingIn;

  /// Beat countdown while counting in; `0` when idle.
  final int countInBeatsLeft;

  /// The five-mode axis (default [LooperMode.multi]). The Song queue is
  /// carried separately by [songQueuedTrack] and [songQueueProgress].
  final LooperMode looperMode;

  /// The crowned track every surface draws, or `-1` for an empty session.
  ///
  /// The first completed recording is crowned; a later, lower-numbered take
  /// or a selection never moves it, an explicit handoff does. Resolved from
  /// the engine's designation (`primaryTrack`) so it always
  /// names a track that holds a completed take — see
  /// `resolvedPrimaryTrack`.
  final int primaryTrack;

  /// The engine's own primary designation (`primaryTrack`),
  /// or `-1`. Unlike [primaryTrack] it can name an empty track: the
  /// designation survives the primary's clear while a sibling holds audio.
  final int primaryDesignation;

  /// Band's rhythm tracks (SEG-203): they play together, and every other
  /// track is a section, one at a time. Track 1 by default.
  final Set<int> rhythmTracks;

  /// The Song or Band section waiting for the sounding section's end
  /// (#1077, #1323), or `-1` with none (`songQueuedTrack`).
  final int songQueuedTrack;

  /// How much of that wait has played, `0`..`1`, straight from the audio
  /// engine; `0` with none.
  final double songQueueProgress;

  /// The Song section that sounded most recently, or `-1`
  /// (`songLastSection`). Song's Play All starts it again.
  final int songLastSection;

  /// Whether the waiting request is a Record rather than a Play (#1323,
  /// `songQueueRecord`).
  final bool songQueueRecord;

  /// The rec/dub second-press setting the repository holds and re-applies to
  /// the engine: with it on, a take's end lands the track OVERDUBBING rather
  /// than PLAYING — what a queued take-end will do.
  final bool recDub;

  /// The default record quantize gate the repository holds and re-applies:
  /// whether a record or overdub request over an existing loop waits for the
  /// grid at all. With [quantizeDiv] it names the default [recordTiming].
  final bool quantize;

  /// Whether recording starts on sound at the input (Sound start) rather
  /// than on the press. The repository's held value, which mirrors the
  /// engine's rule that a count-in clears it and it clears the count-in
  /// (D9), so this and [countInBars] never both read on.
  final bool autoRecord;

  /// The default overdub decay in percent (`0..100`): what each overdub pass
  /// removes from the existing layer before adding the new input; `0` keeps
  /// it all. Tracks inherit it unless they carry
  /// `Track.overdubDecayOverride`.
  final int overdubDecay;

  /// Shared playback choice for tracks without their own override.
  final bool defaultOneShot;

  /// Default length for future recordings: zero is Auto, otherwise bars.
  final int defaultLengthPresetBars;

  /// The default record timing the repository holds and re-applies
  /// (accepted design, Length & quantize): the one setting [quantize] and the
  /// division pair into. Held beside [quantizeDiv] (the engine's live
  /// division) rather than derived from it, so it reads right while the
  /// engine is stopped and has nothing to report.
  final RecordTiming recordTiming;

  /// What the MIDI clock follower holds.
  final ClockStatus clock;

  /// One beat (a denominator note) in frames: the master grid's own when it
  /// exists, else the nominal tempo's at [sampleRate]; null without either.
  /// A take that is still recording counts its bars on this grid (#1936).
  double? framesPerBeat(int sampleRate) {
    if (masterLengthFrames > 0 && loopBeats > 0) {
      return masterLengthFrames / loopBeats;
    }
    if (masterLengthFrames > 0 && loopBars > 0 && tsNum > 0) {
      return masterLengthFrames / (loopBars * tsNum);
    }
    if (sampleRate <= 0 ||
        tempoSource == TempoSource.none ||
        !tempoBpm.isFinite ||
        tempoBpm <= 0) {
      return null;
    }
    return sampleRate * 60 / tempoBpm;
  }

  /// One bar ([tsNum] beats) in frames, on [framesPerBeat]'s grid; null
  /// without one.
  double? framesPerBar(int sampleRate) {
    final perBeat = framesPerBeat(sampleRate);
    return perBeat == null || tsNum <= 0 ? null : perBeat * tsNum;
  }

  /// Whether a master loop length has been established.
  bool get hasLoop => masterLengthFrames > 0;

  @override
  List<Object?> get props => [
    deviceRunning,
    masterLengthFrames,
    tempoBpm,
    tempoSource,
    tsNum,
    tsDen,
    syncTempo,
    quantizeDiv,
    loopBars,
    tempoSettling,
    loopBeats,
    currentBeat,
    clickMode,
    clickMask,
    clickVolume,
    countInBars,
    countingIn,
    countInBeatsLeft,
    looperMode,
    primaryTrack,
    primaryDesignation,
    rhythmTracks,
    songQueuedTrack,
    songQueueProgress,
    songLastSection,
    songQueueRecord,
    recDub,
    quantize,
    autoRecord,
    overdubDecay,
    defaultOneShot,
    defaultLengthPresetBars,
    recordTiming,
    clock,
  ];
}
