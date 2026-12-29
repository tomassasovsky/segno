import 'package:audio_values/audio_values.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/src/models/engine_status.dart';
import 'package:looper_repository/src/models/fx_address.dart';
import 'package:looper_repository/src/models/fx_chain_envelope.dart';
import 'package:looper_repository/src/models/input_setup.dart';
import 'package:looper_repository/src/models/live_source.dart';
import 'package:looper_repository/src/models/looper_values.dart';
import 'package:looper_repository/src/models/output_setup.dart';
import 'package:looper_repository/src/models/track.dart';
import 'package:looper_repository/src/models/track_effect.dart';
import 'package:looper_repository/src/models/transport_state.dart';
import 'package:looper_repository/src/models/tuner_reading.dart';

/// The last clear that can still be undone as one edit (#1634, #1707).
enum UndoableClear {
  /// No clear can be undone as one edit.
  none,

  /// One track's clear.
  track,

  /// A Clear all.
  all,
}

/// The single source of looper truth: transport, the tracks, and engine status,
/// projected from one engine snapshot.
class LooperState extends Equatable {
  /// Creates a [LooperState].
  const new({
    this.transport = const TransportState(),
    this.tracks = const [],
    this.status = const EngineStatus(),
    this.mixGeneration = 0,
    this.outputEnabledMask = 0xFFFFFFFF,
    this.outputChains = const {},
    this.allTracksChain = const FxChainEnvelope(),
    this.tuner = const TunerReading(),
    this.inputSetup = const InputSetup.empty(),
    this.outputSetup = const OutputSetup(),
    this.outputBusCount = 0,
    this.tailResetRev = 0,
    this.laneInputs = const {},
    this.laneOutputs = const {},
    this.laneCounts = const {},
    this.recordingInputLocks = const {},
    this.speed = SpeedFactor.normal,
    this.transposeBypass = false,
    this.recordedTempoBpm = 0,
    this.tempoFollow = TempoFollowState.free,
    this.defaultFollowTempo = false,
    this.defaultPitchMode = PitchMode.unchanged,
    this.defaultLoopQuantize = LoopQuantize.off,
    this.loopQuantizeBypass = false,
    this.fxHeld = const {},
    this.fxHoldNotice = const [],
    this.undoableClear = UndoableClear.none,
    this.undoableClearTracks = const {},
    this.redoableClearAll = const {},
    this.undoableBounceTracks = const {},
    this.redoableBounceTracks = const {},
    this.editedSinceClear = const {},
    this.missingInputs = const [],
    this.missingOutputs = const [],
    this.liveSources = const [],
    this.armedTrack,
  });

  /// Master loop transport.
  final TransportState transport;

  /// The looper tracks, indexed by channel.
  final List<Track> tracks;

  /// Device + engine health.
  final EngineStatus status;

  /// Repository lifetime identity, including same-device reopen and session
  /// replacement. Changes even when the native snapshot otherwise matches.
  final int mixGeneration;

  /// Structural output gate: bit c set => hardware output c is enabled (a
  /// routing target). A cleared bit removes that output from the mix while its
  /// stored route masks are preserved (re-enabling restores them). All outputs
  /// are enabled by default; only bits in `[0, status.outputChannels)` matter.
  final int outputEnabledMask;

  /// Every configured output destination's post-sum chain, keyed by bus
  /// (slice 3f) — each with its entries and its chain-enabled flag (R15).
  /// A destination with no entry has no chain: bit-identical output.
  final Map<int, FxChainEnvelope> outputChains;

  /// The recorded-mix chain over the sum of the tracks.
  final FxChainEnvelope allTracksChain;

  /// The chains switched off because they did not fit the effects budget
  /// (#1515): a take's inherited chains at record, or chains the rig could
  /// not run when it came up. Each keeps its entries and its saved switch;
  /// it plays as off, uses no audio-thread time, and switching it on is
  /// refused until the rig has room for it.
  final Set<FxAddress> fxHeld;

  /// The chains the standing notice names, in the order they were switched
  /// off: those the rig switched off when it came up, plus any take's that
  /// joined while the notice stood. Empty when there is no notice (none
  /// held, or the player dismissed it).
  final List<FxAddress> fxHoldNotice;

  /// The inputs, in order, that the rig uses and the open device lacks: a
  /// track records one, it is always heard live, or it has effects. All of it
  /// is kept and works again on a device that has the input. Empty while no
  /// device is open, and for those the player dismissed the notice about
  /// since the device or the session opened.
  final List<int> missingInputs;

  /// The output destinations the rig uses and the open device lacks (#1421),
  /// as [missingInputs]: something plays through one, or it has effects.
  final List<int> missingOutputs;

  /// Every source a lane or a live monitor can name (#1197): the open
  /// device's channels, then the instrument slots that hold an instrument,
  /// with their names, then the removed instruments a lane still routes, as
  /// unavailable. Empty sources (an unused slot, a jack the device lacks) are
  /// not listed.
  final List<LiveSource> liveSources;

  /// The track that counts as armed for [MonitorThrough.armed] (SEG-125): the
  /// one selected in Record mode, and in Custom and FX reached from it. Null
  /// for none.
  final int? armedTrack;

  /// What the chromatic tuner hears on its armed input. Disarmed by default,
  /// and disarmed costs nothing — the engine gates detection on the arm.
  final TunerReading tuner;

  /// The per-input capture setup (trim, pan, pairs), the repository's own
  /// remembered intent (accepted design, Audio routing).
  final InputSetup inputSetup;

  /// The output setup (level, mute, Stereo/Mono, balance per destination),
  /// the repository's own remembered intent (accepted design, Output setup).
  final OutputSetup outputSetup;

  /// How many output destinations the open device has (one per stereo pair
  /// of its outputs; an odd count leaves a single-jack last one); `0` while
  /// no device is open.
  final int outputBusCount;

  /// Advances once per Cut all sound the engine applied.
  final int tailResetRev;

  /// Confirmed future source choices, including inactive slots.
  final Map<(int, int), int> laneInputs;

  /// Confirmed output routes, including missing destinations and future slots.
  final Map<(int, int), int> laneOutputs;

  /// Confirmed active lane counts for tracks with or without audio.
  final Map<int, int> laneCounts;

  /// Tracks fenced by accepted record requests or active capture.
  final Set<int> recordingInputLocks;

  /// The global Speed every recorded track plays at (#1179), as the engine
  /// published it. [SpeedFactor.normal] until a request lands.
  final SpeedFactor speed;

  /// Whether Transpose is bypassed globally (#1179): every track plays dry,
  /// its stored pitch kept in `Track.transpose`.
  final bool transposeBypass;

  /// The tempo the takes were recorded at (#1179), 0 with no material.
  final double recordedTempoBpm;

  /// What a song-tempo change does now, and why not when it is locked.
  final TempoFollowState tempoFollow;

  /// The Follow tempo default every track inherits (#1179): the
  /// repository's accepted setting, `Track.followTempoOverride` beside it.
  final bool defaultFollowTempo;

  /// The Pitch default every track inherits (#1179).
  final PitchMode defaultPitchMode;

  /// The Quantize setting every track inherits (SEG-306): the repository's
  /// accepted one, `Track.loopQuantizeOverride` beside it.
  final LoopQuantize defaultLoopQuantize;

  /// Whether every track plays as recorded, its Quantize setting kept.
  final bool loopQuantizeBypass;

  /// The last clear that can still be undone as one edit: one track's
  /// clear or a Clear all, while every track it cleared still holds its
  /// restore point. A later clear replaces it.
  final UndoableClear undoableClear;

  /// The tracks [undoableClear] cleared, which its Undo restores together.
  final Set<int> undoableClearTracks;

  /// The tracks an undone Clear all brought back, while a Redo on any of them
  /// clears them all again; empty otherwise.
  final Set<int> redoableClearAll;

  /// The tracks whose next Undo step is a Bounce that cleared its sources:
  /// the Undo changes the destination and every source.
  final Set<int> undoableBounceTracks;

  /// As [undoableBounceTracks], for the next Redo step.
  final Set<int> redoableBounceTracks;

  /// Whether the last undoable clear is a Clear all, which the cleared
  /// notice offers to undo.
  bool get clearAllUndoable => undoableClear == UndoableClear.all;

  /// The tracks with an edit of their own since the last undoable clear: a
  /// take, a layer, a peel, a length change, an undo or a redo. Empty while
  /// no clear can be undone.
  final Set<int> editedSinceClear;

  /// Whether an Undo on [channel] restores the last undoable clear (#1634,
  /// #1707): one can be undone, and the track has nothing newer of its own.
  /// It has no record arm or Count-in launch, and it is either empty or
  /// neither capturing nor edited since the clear. A cleared track
  /// qualifies, and so does the selected track wherever the clear left it:
  /// track 1 after Clear all, or another track after a track's hold-clear.
  /// The one rule `LooperRepository.undo` applies and every surface that
  /// shows Undo reads.
  bool undoRestoresClear(int channel) {
    if (undoableClear == UndoableClear.none ||
        channel < 0 ||
        channel >= tracks.length) {
      return false;
    }
    final track = tracks[channel];
    if (track.pending || track.pendingLaunch != null) return false;
    return track.state == TrackState.empty ||
        (!track.isCapturing && !editedSinceClear.contains(channel));
  }

  /// Whether an Undo on [channel] changes that track alone: not when it
  /// restores a Clear all, or another track's clear ([undoRestoresClear]),
  /// or takes back a Bounce with its sources ([undoableBounceTracks]).
  bool undoIsTrackOnly(int channel) =>
      !undoableBounceTracks.contains(channel) &&
      (undoableClearTracks.contains(channel)
          ? undoableClearTracks.length == 1
          : !undoRestoresClear(channel));

  /// Whether a Redo on [channel] changes that track alone: not when it
  /// repeats a Clear all or a Bounce that cleared its sources.
  bool redoIsTrackOnly(int channel) =>
      !redoableClearAll.contains(channel) &&
      !redoableBounceTracks.contains(channel);

  /// Whether an Undo on [channel] does anything: its own history
  /// ([Track.canUndo]) or the last undoable clear ([undoRestoresClear]).
  bool canUndo(int channel) =>
      undoRestoresClear(channel) ||
      (channel >= 0 && channel < tracks.length && tracks[channel].canUndo);

  /// Output destination [bus]'s configured entries.
  List<TrackEffect> outputEffects(int bus) =>
      outputChains[bus]?.entries ?? const [];

  /// Whether output destination [bus]'s chain is engaged.
  bool outputChainEnabled(int bus) => outputChains[bus]?.chainEnabled ?? true;

  /// Whether hardware output [output] is currently enabled (a routing target).
  bool isOutputEnabled(int output) =>
      output < 0 || (outputEnabledMask & (1 << output)) != 0;

  /// The first track (back-compat convenience for single-track callers).
  Track get track => tracks.isNotEmpty ? tracks.first : const Track();

  /// Whether an Auto live monitor on source [input] opens now: a lane fed
  /// by it sits on a track that is armed (`pending`) or capturing. One input
  /// can feed lanes on several tracks, so any of them opens it.
  bool autoMonitorArms(int input) {
    for (final track in tracks) {
      if (!track.pending && !track.isCapturing) continue;
      for (final lane in track.lanes) {
        if (lane.inputChannel == input) return true;
      }
    }
    return false;
  }

  /// Whether any track holds recorded audio.
  bool get hasContent => tracks.any((t) => t.hasContent);

  /// Whether music is moving: a track plays, records, overdubs or waits to
  /// start. The engine's loop clock advances exactly then and otherwise waits
  /// at the loop top. Not [TransportState.deviceRunning], which only says the
  /// audio device is open.
  bool get isPlaying => tracks.any((track) => track.isActive);

  /// Whether a track other than [channel] is in the mix ([Track.isHeard]).
  /// With none, stopping or muting [channel] leaves nothing to hear, and
  /// stops the rig. A section queued behind [channel] is not in the mix: it
  /// goes with the rig.
  bool othersHeard(int channel) =>
      tracks.any((track) => track.channel != channel && track.isHeard);

  /// Whether [channel] already plays or is about to, so that a Play would call
  /// something off instead: its own waiting start, its request to follow
  /// another section, or the request behind a section that sounds.
  bool playCallsOff(int channel) {
    final track = tracks[channel];
    return track.waitsToStart ||
        channel == songWaitingSection ||
        (isSection(channel) && track.isActive && track.wait == null);
  }

  /// The tempo the effects follow while a shared loop with a grid plays: the
  /// loop's own, in the signature's beats a minute. Null when they follow
  /// the song tempo instead: stopped, with no grid, or in Free and Song.
  ///
  /// A loop recorded freely against a set tempo keeps that tempo on screen,
  /// and its whole beats run a little faster or slower.
  double? get loopBpm {
    final rate = status.sampleRate;
    if (rate <= 0 ||
        !isPlaying ||
        transport.masterLengthFrames <= 0 ||
        transport.loopBeats <= 0 ||
        transport.looperMode == LooperMode.free ||
        transport.looperMode == LooperMode.song) {
      return null;
    }
    return 60.0 * rate * transport.loopBeats / transport.masterLengthFrames;
  }

  /// Whether [channel] is a section that plays one at a time (#1077, #1323):
  /// any Song track, or a Band track that is not a rhythm track (the
  /// engine's `le_section`).
  bool isSection(int channel) => switch (transport.looperMode) {
    LooperMode.song => true,
    LooperMode.band => !transport.rhythmTracks.contains(channel),
    LooperMode.multi || LooperMode.sync || LooperMode.free => false,
  };

  /// Whether a first take on [channel] over a running loop starts on the
  /// loop's top whatever Record timing says: any Band section, and a Sync or
  /// Band track fitted to the timing track (the engine's
  /// `le_take_starts_at_top`).
  bool takeStartsAtLoopTop(int channel) {
    final mode = transport.looperMode;
    if (mode != LooperMode.sync && mode != LooperMode.band) return false;
    if (mode == LooperMode.band && isSection(channel)) return true;
    final primary = transport.primaryTrack;
    return primary != channel &&
        tracks.any(
          (track) =>
              track.channel == primary &&
              track.lengthFrames > 0 &&
              track.lengthFrames == transport.masterLengthFrames,
        );
  }

  /// Whether a Record press that ends a take on [channel] beside a running
  /// loop goes on into overdub (the engine's `le_press_end_state`): under the
  /// rec/dub setting, unless the take's length is already set, as in Multi or
  /// on a primary recorded again (SEG-317).
  bool pressEndsInOverdub(int channel) =>
      transport.recDub &&
      switch (transport.looperMode) {
        LooperMode.multi => false,
        LooperMode.sync ||
        LooperMode.band => transport.primaryDesignation != channel,
        LooperMode.song || LooperMode.free => true,
      };

  /// The one section a "start everything" gesture keeps in Song or Band
  /// (#1077, #1323): a section recording its first take, which has no
  /// content yet but is the section that sounds; else, of [candidates], the
  /// one sounding now, else the one that waits to start, else the one that
  /// sounded last, else the first. A
  /// muted section counts only when every one is muted. Null with no
  /// candidates and no take.
  int? sectionToStart(Iterable<Track> candidates) {
    final taking = tracks
        .where(
          (track) =>
              isSection(track.channel) && track.state == TrackState.recording,
        )
        .firstOrNull;
    if (taking != null) return taking.channel;
    final content = candidates.where((track) => track.hasContent).toList();
    final last = transport.songLastSection;
    Track? pick(Iterable<Track> pool) =>
        pool.where((track) => track.isRunning).firstOrNull ??
        pool.where((track) => track.waitsToStart).firstOrNull ??
        pool.where((track) => track.channel == last).firstOrNull ??
        pool.firstOrNull;
    return (pick(content.where((track) => !track.muted)) ?? pick(content))
        ?.channel;
  }

  /// The Song or Band section waiting for the sounding one's end (#1077,
  /// #1323), or null: only in Song and Band, only on a track that is not
  /// capturing and holds a take, or is empty with a waiting Record. The one
  /// rule the pedal projection and the stage both read.
  int? get songWaitingSection {
    final queued = transport.songQueuedTrack;
    if ((transport.looperMode != LooperMode.song &&
            transport.looperMode != LooperMode.band) ||
        queued < 0 ||
        queued >= tracks.length) {
      return null;
    }
    final track = tracks[queued];
    if (track.isCapturing) return null;
    return track.hasContent || transport.songQueueRecord ? queued : null;
  }

  @override
  List<Object?> get props => [
    transport,
    tracks,
    status,
    mixGeneration,
    outputEnabledMask,
    outputChains,
    allTracksChain,
    tuner,
    inputSetup,
    outputSetup,
    outputBusCount,
    tailResetRev,
    laneInputs,
    laneOutputs,
    laneCounts,
    recordingInputLocks,
    speed,
    transposeBypass,
    recordedTempoBpm,
    tempoFollow,
    defaultFollowTempo,
    defaultPitchMode,
    defaultLoopQuantize,
    loopQuantizeBypass,
    fxHeld,
    fxHoldNotice,
    undoableClear,
    undoableClearTracks,
    redoableClearAll,
    undoableBounceTracks,
    redoableBounceTracks,
    editedSinceClear,
    missingInputs,
    missingOutputs,
    liveSources,
    armedTrack,
  ];
}
