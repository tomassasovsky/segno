/// The pure projections from `(LooperState × ControlState)` to
/// everything the control surfaces render: the armed set, per-track LEDs, and
/// the pedal wire frame. NOTHING here is stored — a projection cannot go
/// stale, which retires the reconciliation bug class ("redo didn't relight
/// the LED") structurally.
///
/// Debug builds assert the control-surface invariant spec on every projected
/// frame ([projectFrame]); the sequence fuzzer checks the same spec against
/// the real engine.
library;

import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_led_map.dart';
import 'package:segno/control/binding/track_effects.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/invariants.dart';
import 'package:segno/control/model/foot_backing.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/control/model/foot_fade.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_length.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/control/model/foot_peel.dart';
import 'package:segno/control/model/foot_quantize.dart';
import 'package:segno/control/model/foot_reverse.dart';
import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/control/model/foot_speed.dart';
import 'package:segno/control/model/foot_tempo.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/control/model/foot_tuner.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:settings_repository/settings_repository.dart';

/// Whether the play transport is PARKED: content exists but none of it is
/// running or waiting to start. State-based and mute-ignored —
/// keyboard-muting every track does NOT park (mute silences; only Stop
/// freezes playheads).
bool isParked(LooperState looper) {
  var anyContent = false;
  for (final t in looper.tracks) {
    if (!t.hasContent) continue;
    anyContent = true;
    if (t.isRunning || t.waitsToStart) return false;
  }
  return anyContent;
}

/// Whether a Play for the whole rig would start it (`ControlCubit.resumeAll`):
/// a take exists and nothing runs. False while a count-in or a launch is on
/// its way, which a second Play would call off, and while Song records a
/// section, since a Play would then only queue another one behind it.
/// [takeLocked] is the app's own lock (the power dialog, a session change).
bool canResume(LooperState looper, {required bool takeLocked}) =>
    !takeLocked &&
    isParked(looper) &&
    !looper.transport.countingIn &&
    !looper.tracks.any(
      (track) =>
          track.pendingLaunch != null ||
          (track.isCapturing && looper.transport.looperMode == LooperMode.song),
    );

/// Whether [track] is actually sounding in the mix: unmuted recorded content
/// with a running playhead.
bool isSounding(Track track) =>
    track.hasContent && !track.muted && track.isRunning;

/// The mute-mode armed set, DERIVED on every read:
/// `parked ? parkedResume : sounding ∖ excluded`. A redo, an on-screen play,
/// or any future engine state is reflected the moment the snapshot changes —
/// there is no stored set to forget to update.
Set<int> armedTracks(LooperState looper, ControlState overlay) {
  if (isParked(looper)) return overlay.parkedResume;
  return {
    for (final t in looper.tracks)
      if (isSounding(t) && !overlay.excluded.contains(t.channel)) t.channel,
  };
}

/// The Song or Band section waiting for the sounding one's end, as the pedal
/// shows it (#1077, #1323): in Record mode, where track presses and Rec/Play
/// ask for sections, and in Band's Mute mode, where a press on a stopped
/// section joins it and so asks for it too; `null` otherwise (Song's Mute
/// mode only mutes). The engine owns the queue; this only decides whether
/// the pedal shows it.
int? queuedSongTrack(LooperState looper, ControlState overlay) {
  final queued = looper.songWaitingSection;
  if (!showsSectionQueue(looper, overlay.mode) ||
      queued == null ||
      queued >= PedalStateFrame.trackCount) {
    return null;
  }
  return queued;
}

/// Whether the pedal shows a waiting section in [mode] (#1323): Record mode,
/// and Mute mode in Band.
bool showsSectionQueue(LooperState looper, InteractionMode mode) =>
    mode == InteractionMode.record ||
    (mode == InteractionMode.mute &&
        looper.transport.looperMode == LooperMode.band);

/// Whether the pedal shows [channel] waiting to start (SEG-201): in Record
/// and Mute mode, green as a waiting section is, whatever its mute.
bool showsStartWait(LooperState looper, ControlState overlay, int channel) =>
    overlay.mode.isPlateState &&
    (looper.tracks.elementAtOrNull(channel)?.waitsToStart ?? false);

/// The footswitch that shows [queuedSongTrack], or with none the first track
/// on the plate that waits to start ([showsStartWait]; they all start
/// together), and how far its pill has filled, `0`..`254` of 255. No switch
/// for a track on the other bank: its pill is not on the plate.
({PedalButton? button, int progress}) queuedSongPill(
  LooperState looper,
  ControlState overlay,
) {
  final section = queuedSongTrack(looper, overlay);
  final queued =
      section ??
      looper.tracks
          .where(
            (track) =>
                overlay.bankContains(track.channel) &&
                showsStartWait(looper, overlay, track.channel),
          )
          .firstOrNull
          ?.channel;
  if (queued == null || !overlay.bankContains(queued)) {
    return (button: null, progress: 0);
  }
  final share = section == null
      ? looper.tracks[queued].waitProgress
      : looper.transport.songQueueProgress;
  final progress = (share * 255).floor().clamp(0, 254);
  return (
    button: PedalButton
        .values[PedalButton.track1.index + queued - overlay.bankBaseChannel],
    progress: progress,
  );
}

/// How far a clear-track hold has run after [elapsed] of its [threshold],
/// as the pedal draws it (#1534): `0`..`255`, where 255 is the moment the
/// red from both ends of the pill meets in the centre and the track clears.
int clearHoldProgress(Duration elapsed, Duration threshold) {
  if (threshold <= Duration.zero) return 255;
  return (elapsed.inMicroseconds * 255 ~/ threshold.inMicroseconds).clamp(
    0,
    255,
  );
}

/// The pedal-track LED for [channel] under the current mode.
///
/// [boundChains] carries the resolved `enabled` of every track button that
/// carries an FX binding, keyed by channel — absent means unbound, and a
/// present null means the binding no longer resolves. Handed in rather than
/// read here, because a binding meets the live rig in `FxBindingResolver` and
/// this function stays pure.
///
/// Mute mode: green = armed AND audible (a muted or excluded track reads
/// off; while parked, the parked-resume members show what Rec/Play brings
/// back). In Song a press only toggles a section's mute (#1323), so the LEDs
/// show each section with a take that is not muted. Record mode: the cursor
/// and any capturing track read red, except a Song or Band section waiting
/// to start ([queuedSongTrack]), which reads green for a waiting Play and
/// red for a waiting Record (its pill fills) even on the cursor. In both, a
/// track waiting to start reads green ([showsStartWait]). FX mode:
/// blue = the track's Track-stage chain is engaged. Custom mode: blue = the
/// pedal has a function, and one that can be off is on.
///
/// The FX-mode reading costs ZERO new wire bytes (R8): the same `trackLeds`
/// enum-index byte carries a different meaning per mode, so the firmware
/// renders it verbatim with no mode branch. An ENGAGED-BUT-EMPTY chain still
/// reads blue — the LED reports the flag the stomp toggles, so every stomp
/// gives immediate, unambiguous feedback; a lit LED promises "this chain is
/// in circuit", not "this chain has effects in it". A chain held off for room
/// is not in circuit and reads dark.
PedalTrackLed projectTrackLed(
  LooperState looper,
  ControlState overlay,
  int channel, {
  Map<int, bool?> boundChains = const {},
  Map<int, bool> customFunctions = const {},
}) {
  final track = channel >= 0 && channel < looper.tracks.length
      ? looper.tracks[channel]
      : null;
  if (showsStartWait(looper, overlay, channel)) return PedalTrackLed.green;
  switch (overlay.mode) {
    case InteractionMode.mute:
      if (looper.transport.looperMode == LooperMode.song) {
        return track != null && track.hasContent && !track.muted
            ? PedalTrackLed.green
            : PedalTrackLed.off;
      }
      // Band: a waiting section reads as what it will become, as in Record
      // mode, so its pill can fill.
      if (channel == queuedSongTrack(looper, overlay)) {
        return looper.transport.songQueueRecord
            ? PedalTrackLed.red
            : PedalTrackLed.green;
      }
      final armed = armedTracks(looper, overlay).contains(channel);
      return armed && !(track?.muted ?? false)
          ? PedalTrackLed.green
          : PedalTrackLed.off;
    case InteractionMode.record:
      // A waiting section reads as what it will become, so its pill can
      // fill: green to play, red to record. It is never capturing.
      if (channel == queuedSongTrack(looper, overlay)) {
        return looper.transport.songQueueRecord
            ? PedalTrackLed.red
            : PedalTrackLed.green;
      }
      if (channel == overlay.cursor) return PedalTrackLed.red;
      if (track?.isCapturing ?? false) return PedalTrackLed.red;
      return PedalTrackLed.off;
    case InteractionMode.mixer:
      return PedalTrackLed.off;
    case InteractionMode.fade:
      // Lit while fading or faded out; never a claim about audibility. Only
      // recorded tracks: Clear publishes EMPTY before its envelope reset.
      return (track != null && track.hasContent && track.fade.attenuated)
          ? PedalTrackLed.blue
          : PedalTrackLed.off;
    case InteractionMode.reverse:
      // Lit while the recorded track plays reversed. Clear publishes EMPTY
      // with the direction reset, so an empty track never reads reversed.
      return (track != null && track.hasContent && track.reversed)
          ? PedalTrackLed.blue
          : PedalTrackLed.off;
    case InteractionMode.peel:
      // Lit while a press would remove a layer, so "none remain" and a busy
      // track are visible by foot.
      return (track?.canPeel ?? false) ? PedalTrackLed.blue : PedalTrackLed.off;
    case InteractionMode.bounce:
      // The switch light alone, as in Speed: a source, or the destination.
      return PedalTrackLed.off;
    case InteractionMode.speed:
      // The track switches pick a factor here, not a track: their light is
      // the switch light alone (`projectPedalLights`).
      return PedalTrackLed.off;
    case InteractionMode.tempo:
      // The track switches set the tempo, not a track: their light is the
      // switch light alone.
      return PedalTrackLed.off;
    case InteractionMode.transpose:
      // Lit while the recorded track is in the selection Undo and Clear
      // move; an empty track is never selected.
      return (track != null &&
              track.hasContent &&
              overlay.footTranspose.channels.contains(channel))
          ? PedalTrackLed.blue
          : PedalTrackLed.off;
    case InteractionMode.quantize:
      // Lit while the track is in the selection Undo and Clear move.
      return (track != null &&
              (track.hasContent || track.isCapturing) &&
              overlay.footQuantize.channels.contains(channel))
          ? PedalTrackLed.blue
          : PedalTrackLed.off;
    case InteractionMode.backing:
      // The track switches pick files here (`FootBackingProjection.lights`).
      return PedalTrackLed.off;
    case InteractionMode.tuner:
      // The track switches pick inputs here, not tracks: their light is the
      // switch light alone (`tunerStates`).
      return PedalTrackLed.off;
    case InteractionMode.sessions:
      // The track switches pick sessions here: their light is the switch
      // light alone (`sessionStates`).
      return PedalTrackLed.off;
    case InteractionMode.multiply:
    case InteractionMode.divide:
      // Red on the selected recorded track, the one every edit acts on (the
      // Record-mode cursor convention); an empty track is never selected.
      return (channel == overlay.cursor && track != null && track.hasContent)
          ? PedalTrackLed.red
          : PedalTrackLed.off;
    case InteractionMode.custom:
      return customFunctions[channel] ?? false
          ? PedalTrackLed.blue
          : PedalTrackLed.off;
    case InteractionMode.fx:
      // A BOUND switch reports its own target, not this channel's track chain.
      // The two are different flags — a binding can name a chain on any stage
      // or a single slot inside one — so a switch bound to an input's reverb
      // used to light from track N's chain and stay lit when you stomped it
      // off. Present-but-null is a stale binding: R25 says it lights nothing,
      // which the old reading could not honour either.
      // In Inputs the track switches stand for inputs: their light is the
      // switch light alone.
      if (overlay.footFx.domain == FootMixerDomain.inputs) {
        return PedalTrackLed.off;
      }
      if (boundChains.containsKey(channel)) {
        return (boundChains[channel] ?? false)
            ? PedalTrackLed.blue
            : PedalTrackLed.off;
      }
      // A channel the engine does not expose reads dark — there is no chain
      // behind it to stomp.
      if (track == null) return PedalTrackLed.off;
      // Effects held off for room are silent, so they read dark.
      return trackEffectsOn(track, looper.fxHeld)
          ? PedalTrackLed.blue
          : PedalTrackLed.off;
  }
}

/// Projects the full pedal wire frame — LEDs, ring activity color, bank,
/// cursor, mode, loop length — from engine truth and the overlay. Pure; the
/// pedal cubit diff-pushes the result, the simulator renders it.
PedalStateFrame projectFrame(
  LooperState looper,
  ControlState overlay, {
  bool clearFadeActive = false,
  bool performanceArmed = false,
  double masterGain = 1.0,
  Map<int, bool?> boundChains = const {},
  Map<int, bool> customFunctions = const {},
  Map<PedalButton, bool> physicalCustomStates = const {},
  Map<PedalButton, bool> tunerStates = const {},
  Map<PedalButton, bool> sessionStates = const {},
  FootBackingProjection? backing,
  Set<PedalButton> sessionHeld = const {},
  ({PedalButton button, int progress})? openFill,
  Set<PedalButton> pressed = const {},
  Set<PedalButton> clearFilling = const {},
  FadeDurations? fadeDurations,
  TempoState tempoSettings = const TempoState(),
  bool overdubRed = false,
}) {
  // A hold to open belongs to the Sessions face alone (#1921).
  final onSessions = overlay.mode == InteractionMode.sessions;
  final opening = onSessions ? openFill : null;
  final leds = <PedalTrackLed>[
    for (var channel = 0; channel < PedalStateFrame.trackCount; channel++)
      projectTrackLed(
        looper,
        overlay,
        channel,
        boundChains: boundChains,
        customFunctions: customFunctions,
      ),
  ];
  // global_color carries the ring's activity color, in the track states'
  // code (SEG-229): red while a take records, amber while a loop overdubs,
  // green while a loop plays, off when idle. (The pedal's Rec/Mute
  // interaction mode is shown separately by the mode LED.)
  final anyRecording = looper.tracks.any(
    (t) => t.state == TrackState.recording,
  );
  final anyOverdub = looper.tracks.any(
    (t) => t.state == TrackState.overdubbing,
  );
  final anyPlaying = looper.tracks.any(
    (t) => t.state == TrackState.playing && !t.muted,
  );
  final global = anyRecording
      ? GlobalColor.red
      : anyOverdub
      // Setup › Appearance › Overdub colour › Red draws it as a take.
      ? (overdubRed ? GlobalColor.red : GlobalColor.amber)
      : anyPlaying
      ? GlobalColor.green
      : GlobalColor.off;
  final lights = projectPedalLights(
    looper,
    overlay,
    leds,
    global: global,
    physicalCustomStates: physicalCustomStates,
    tunerStates: tunerStates,
    sessionStates: sessionStates,
    backing: backing,
    fadeDurations: fadeDurations,
    sessionHeld: onSessions ? sessionHeld : const {},
    pressed: pressed,
    clearFilling: clearFilling,
  );
  final off = switchesOff(
    looper,
    overlay,
    physicalCustomStates: physicalCustomStates,
    backing: backing,
    tempoSettings: tempoSettings,
  );
  var activeButtonMask = 0;
  for (final button in PedalButton.values) {
    if (lights[button.index] != null || off.contains(button)) {
      activeButtonMask |= 1 << button.index;
    }
  }
  final sampleRate = looper.status.sampleRate;
  // The engine keeps the master grid alive after undo-to-empty (redo needs
  // it), but a pedal with no loops anywhere must not keep its ring lit —
  // render the length only while something holds or captures one.
  final anyLoop = looper.tracks.any((t) => t.hasContent || t.isCapturing);
  final lengthMicros = sampleRate > 0 && anyLoop
      ? (looper.transport.masterLengthFrames * 1000000 / sampleRate).round()
      : 0;
  final queued = queuedSongPill(looper, overlay);
  // The frame has one left-to-right fill. A waiting section is never shown
  // on the Sessions face ([showsSectionQueue]), so there the field is the
  // pending hold's: the board fills that switch in its own colour, and
  // lights it whole once a frame no longer names it.
  final fill = opening == null
      ? queued
      : (button: opening.button as PedalButton?, progress: opening.progress);
  final frame = PedalStateFrame(
    globalColor: global,
    trackLeds: leds,
    activeBank: overlay.activeBank,
    selectedTrack: overlay.cursor,
    // The wire frame still calls mute mode PLAY: PedalMode is the pedal
    // firmware's protocol enum (its mode LED predates the rename), so the
    // mapping — not the wire token — carries the new name. Each mode has one
    // current UART value; the codec and board require an exact protocol
    // version in HELLO.
    mode: switch (overlay.mode) {
      InteractionMode.record => PedalMode.rec,
      InteractionMode.mute => PedalMode.play,
      InteractionMode.fx => PedalMode.fx,
      InteractionMode.custom ||
      InteractionMode.mixer ||
      InteractionMode.fade ||
      InteractionMode.reverse ||
      InteractionMode.speed ||
      InteractionMode.transpose ||
      InteractionMode.quantize ||
      InteractionMode.tempo ||
      InteractionMode.bounce ||
      InteractionMode.backing ||
      InteractionMode.peel ||
      InteractionMode.tuner => PedalMode.custom,
      InteractionMode.multiply ||
      InteractionMode.divide ||
      InteractionMode.sessions => PedalMode.custom,
    },
    loopLengthMicros: lengthMicros.clamp(
      0,
      PedalStateFrame.maxLoopLengthMicros,
    ),
    clearFadeActive: clearFadeActive,
    performanceArmed: performanceArmed,
    masterGain: masterGain,
    pedalColors: [
      for (final button in PedalButton.values)
        if (lights[button.index] case final lit?)
          _colorOf(overlay, button, lit, overdubRed: overdubRed)
        else if (off.contains(button))
          _dimmed(_colorOf(overlay, button, PedalLedState.lit))
        else
          ledDark,
    ],
    activeButtonMask: activeButtonMask,
    queuedButton: fill.button,
    queuedProgress: fill.progress,
  );
  // The control-surface invariant spec runs on every projection in debug
  // builds — the same predicates the sequence fuzzer checks. assert() only:
  // zero release-mode cost.
  assert(
    debugControlInvariantsHold(
      ControlContext(
        looper: looper,
        overlay: overlay,
        frame: frame,
        boundChains: boundChains,
        customFunctions: customFunctions,
        physicalCustomStates: physicalCustomStates,
        pressed: pressed,
      ),
    ),
    'control-surface invariants must hold at projection time',
  );
  return frame;
}

/// What each footswitch is showing, indexed by [PedalButton.index]: the
/// state it is on for, or `null` when it is not on. A pedal with a job of the
/// mode's own ([modeJobs]) is on while it can do it. A pedal whose switch is
/// off ([switchesOff]) lights dimly, and any other is dark.
///
/// A held pedal reads [PedalLedState.pressed] whatever else it shows, MODE
/// included, unless it is in [clearFilling]: a clear hold's fill is running
/// on it, and the fill draws over its own state (#1534). [sessionHeld] are
/// the Sessions face's held switches that stand for a session: they read
/// [PedalLedState.selected], the colour a hold to open fills in and the one
/// the switch keeps once the hold has fired (#1921).
/// [pressed] is the cubit's set of held contacts, updated on the press event
/// itself and projected in the same call, so the light never waits for the
/// engine to answer.
List<PedalLedState?> projectPedalLights(
  LooperState looper,
  ControlState overlay,
  List<PedalTrackLed> trackLeds, {
  required GlobalColor global,
  Map<PedalButton, bool> physicalCustomStates = const {},
  Map<PedalButton, bool> tunerStates = const {},
  Map<PedalButton, bool> sessionStates = const {},
  FootBackingProjection? backing,
  FadeDurations? fadeDurations,
  Set<PedalButton> sessionHeld = const {},
  Set<PedalButton> pressed = const {},
  Set<PedalButton> clearFilling = const {},
}) {
  final mode = overlay.mode;
  // Rec/Play reports the loop: a take, or a loop there is to play, which
  // keeps its green while stopped or muted. Dark with nothing recorded.
  PedalLedState? loopState() => switch (global) {
    GlobalColor.red => PedalLedState.recording,
    GlobalColor.amber => PedalLedState.overdubbing,
    GlobalColor.green => PedalLedState.playing,
    GlobalColor.blue ||
    GlobalColor.off => looper.hasContent ? PedalLedState.playing : null,
  };
  PedalLedState? trackState(PedalButton button) {
    final channel =
        overlay.bankBaseChannel + button.index - PedalButton.track1.index;
    if (trackLeds[channel] == PedalTrackLed.off) return null;
    // A waiting section lights as what it is about to become, so its pill
    // fills in the playing or recording light (#1077, #1323).
    if (channel == queuedSongTrack(looper, overlay)) {
      return looper.transport.songQueueRecord
          ? PedalLedState.recording
          : PedalLedState.playing;
    }
    if (showsStartWait(looper, overlay, channel)) return PedalLedState.playing;
    return switch (mode) {
      // The armed track keeps its colour whatever it is doing; another one
      // lights only while it captures.
      InteractionMode.record when channel == overlay.cursor =>
        PedalLedState.selected,
      InteractionMode.record => switch (channel < looper.tracks.length
          ? looper.tracks[channel].state
          : null) {
        TrackState.recording => PedalLedState.recording,
        TrackState.overdubbing => PedalLedState.overdubbing,
        _ => PedalLedState.selected,
      },
      InteractionMode.mute => PedalLedState.playing,
      InteractionMode.fx => PedalLedState.engaged,
      InteractionMode.fade => PedalLedState.fading,
      InteractionMode.reverse => PedalLedState.reversed,
      InteractionMode.peel => PedalLedState.peelable,
      InteractionMode.speed ||
      InteractionMode.transpose ||
      InteractionMode.quantize ||
      InteractionMode.tempo ||
      InteractionMode.bounce ||
      InteractionMode.backing ||
      InteractionMode.multiply ||
      InteractionMode.divide ||
      InteractionMode.mixer ||
      InteractionMode.sessions => PedalLedState.selected,
      InteractionMode.tuner => PedalLedState.tuned,
      InteractionMode.custom => PedalLedState.lit,
    };
  }

  late final fxFace = projectFootFx(
    overlay,
    looper,
    chainAt: overlay.rig.chainEntriesAt,
  );

  // Record / Play shows the loop wherever Custom puts it, as in Tracks. Any
  // other pedal is on only while what it switches is.
  PedalLedState? customState(PedalButton button) {
    final loop =
        !overlay.pedalSetupUnavailable && _recordsInCustom(overlay, button)
        ? loopState()
        : null;
    return loop ??
        ((physicalCustomStates[button] ?? false) ? PedalLedState.lit : null);
  }

  final jobs = modeJobs(
    looper,
    overlay,
    backing: backing,
    fadeDurations: fadeDurations,
  );

  PedalLedState? shown(PedalButton button) => switch (button) {
    // Always lit, in the mode's own colour, as the pedal always was.
    PedalButton.mode => PedalLedState.current,
    // The Tuner face's own lights: the tuned input, Stop while muted, Bank
    // past the first page.
    _ when mode == InteractionMode.tuner =>
      (tunerStates[button] ?? false)
          ? switch (button) {
              PedalButton.stop => PedalLedState.muted,
              PedalButton.bank => PedalLedState.laterBank,
              _ => PedalLedState.tuned,
            }
          : null,
    // The Sessions face's own lights: the open session's switch, and Bank
    // past the first page. The rest light only while held.
    _ when mode == InteractionMode.sessions =>
      (sessionStates[button] ?? false)
          ? (button == PedalButton.bank
                ? PedalLedState.laterBank
                : PedalLedState.selected)
          : null,
    // The Speed face's own light: the pedal of the factor in force (pen
    // 15/01-03); Clear and Bank are inert. With nothing recorded no factor
    // can be set, so none is lit (15/04).
    _ when mode == InteractionMode.speed =>
      looper.tracks.any((track) => track.hasContent) &&
              FootSpeedProjection.pedalRoles[button]!.factor == looper.speed
          ? PedalLedState.selected
          : null,
    // The Tempo face's own lights: the click and the count-in while they are
    // on. The rest light only while held.
    _ when mode == InteractionMode.tempo =>
      projectFootTempo(looper, const TempoState()).isOn(button)
          ? PedalLedState.selected
          : null,
    // The Transpose face's own light on Rec/Play: Transpose is on (Penpot 11,
    // Transpose bypass). Undo, Clear and Stop light only while held.
    PedalButton.recPlay when mode == InteractionMode.transpose =>
      looper.transposeBypass ? null : PedalLedState.engaged,
    // The Bounce face's own lights: the sources, then the destination, Clear
    // while its option is on, and Bank on the second bank.
    _ when mode == InteractionMode.bounce =>
      projectFootBounce(
            overlay.footBounce,
            looper,
            bank: overlay.activeBank,
          ).lit(button)
          ? (button == PedalButton.bank
                ? PedalLedState.laterBank
                : PedalLedState.selected)
          : null,
    // The Backing face's own lights: Rec/Play and the file's switch while it
    // plays, the selected file's, and Bank past the first page.
    _ when mode == InteractionMode.backing => backing?.lights[button],
    _ when mode == InteractionMode.mixer =>
      FootMixerProjection.pedalRoles[button]!.slot != null &&
              overlay.footMixer.channel != null &&
              overlay.footMixer.channel ==
                  footMixerSlotChannel(
                    looper,
                    overlay.footMixer,
                    FootMixerProjection.pedalRoles[button]!.slot!,
                  )
          ? PedalLedState.selected
          : null,
    PedalButton.bank
        when mode == InteractionMode.fx &&
            overlay.footFx.domain == FootMixerDomain.inputs =>
      overlay.footFx.page > 0 ? PedalLedState.laterBank : null,
    PedalButton.bank =>
      overlay.activeBank == 1 ? PedalLedState.laterBank : null,
    // Slot-less pedals on the hold-less performance surfaces light only
    // while held.
    _ when _slotless(mode, button) => null,
    _ when mode == InteractionMode.custom => customState(button),
    // FX mode (#1229): Clear and the track pedals light for what they switch.
    // Rec/Play, Stop and Undo keep their looper jobs
    // (`PedalBindingKey.keepsItsJob`), so they fall through and light as in
    // Record mode: Rec/Play shows the loop state, Stop and Undo stay dark.
    PedalButton.clear ||
    PedalButton.track1 ||
    PedalButton.track2 ||
    PedalButton.track3 ||
    PedalButton.track4 when mode == InteractionMode.fx =>
      (fxFace[button].isOn ?? false) ? PedalLedState.engaged : null,
    PedalButton.track1 ||
    PedalButton.track2 ||
    PedalButton.track3 ||
    PedalButton.track4 => trackState(button),
    PedalButton.recPlay => loopState(),
    PedalButton.undo || PedalButton.stop || PedalButton.clear => null,
  };
  PedalLedState? own(PedalButton button) =>
      shown(button) ?? (jobs.contains(button) ? PedalLedState.lit : null);

  // A held pedal reads pressed, except under a running clear-hold fill
  // (#1534): there the fill draws over the pill's own state colour (playing
  // green, recording red), or pressed when that state is dark.
  PedalLedState? state(PedalButton button) {
    // A held switch over a session reads in the colour of the open
    // session's switch: a hold to open fills in it and ends in it (#1921).
    if (sessionHeld.contains(button)) return PedalLedState.selected;
    if (!pressed.contains(button)) return own(button);
    if (!clearFilling.contains(button)) return PedalLedState.pressed;
    return own(button) ?? PedalLedState.pressed;
  }

  return [for (final button in PedalButton.values) state(button)];
}

/// The colour [button] lights in for [lit]: MODE the mode's, a pedal showing
/// one of the Pedal lights that light's ([PedalLight.of]), and every other
/// pedal its own (Setup › Pedal colours).
PedalColor _colorOf(
  ControlState overlay,
  PedalButton button,
  PedalLedState lit, {
  bool overdubRed = false,
}) {
  if (lit == PedalLedState.current) return pedalModeColour(overlay.mode);
  // Overdub in red (Setup › Appearance) lights in the recording colour.
  final state = overdubRed && lit == PedalLedState.overdubbing
      ? PedalLedState.recording
      : lit;
  final setup = overlay.pedalSetup;
  final light = PedalLight.of(overlay.mode, state);
  if (light != null) return setup.leds.of(light);
  return setup.colours.of(button) ?? ledWhite;
}

/// Whether Clear all clears [track]: it holds a loop, is recording one, or
/// holds one undone to empty that Redo would bring back.
bool clearable(Track track) =>
    track.hasContent || track.isCapturing || track.canRedo;

/// Whether Custom puts Record / Play on [button]: its Press, or its Hold with
/// no Press assigned.
bool _recordsInCustom(ControlState overlay, PedalButton button) {
  final pair = overlay.pedalSetup.customFor(button, bank: overlay.activeBank);
  return (pair.press ?? pair.hold) ==
      const CommandAction(ControlCommand.recordPlay);
}

/// [colour] at half its value, about a fifth of the light once the board
/// applies its gamma.
PedalColor _dimmed(PedalColor colour) =>
    PedalColor(colour.r ~/ 2, colour.g ~/ 2, colour.b ~/ 2);

/// The pedals that do something of the mode's own and can do it now: they
/// light at full (SEG-297). A pedal doing what it does in Tracks (Rec/Play,
/// Stop, Undo, Clear all, the other bank) is not here, nor one that switches
/// something on and off or chooses a speed, an input, a session or a file
/// ([switchesOff]), nor one that chooses a track, which lights for the choice
/// alone. [fadeDurations] are the confirmed Fade times, null while the
/// settings need recovery.
Set<PedalButton> modeJobs(
  LooperState looper,
  ControlState overlay, {
  FootBackingProjection? backing,
  FadeDurations? fadeDurations,
}) {
  const undo = PedalButton.undo;
  const clear = PedalButton.clear;
  const bank = PedalButton.bank;
  switch (overlay.mode) {
    case InteractionMode.custom:
      return {
        bank,
        if (!overlay.pedalSetupUnavailable)
          for (final button in PedalButton.values)
            if (button != PedalButton.mode &&
                button != bank &&
                _customJob(overlay, button))
              button,
      };
    case InteractionMode.mixer:
      // The levels do not matter here, so no monitors.
      final face = projectFootMixer(
        looper,
        overlay.footMixer,
        monitors: const {},
      );
      return {
        for (final button in const [undo, clear, bank])
          if (face.usable(button)) button,
      };
    case InteractionMode.fx:
      // As in Mixer: the next page, and on Hold tracks or inputs.
      return const {bank};
    case InteractionMode.fade:
      final face = projectFootFade(
        looper,
        overlay.footFade,
        bank: overlay.activeBank,
        durations: fadeDurations,
      );
      return {
        for (final button in const [undo, clear])
          if (face.usable(button)) button,
      };
    case InteractionMode.tempo:
      final face = projectFootTempo(looper, const TempoState());
      return {
        for (final button in const [
          undo,
          clear,
          PedalButton.track1,
          PedalButton.track4,
        ])
          if (face.usable(button)) button,
      };
    case InteractionMode.transpose:
      final face = projectFootTranspose(
        looper,
        overlay.footTranspose,
        bank: overlay.activeBank,
      );
      return {
        for (final button in const [undo, clear])
          if (face.usable(button)) button,
      };
    case InteractionMode.quantize:
      final face = projectFootQuantize(
        looper,
        overlay.footQuantize,
        bank: overlay.activeBank,
      );
      return {
        for (final button in const [undo, clear])
          if (face.usable(button)) button,
      };
    case InteractionMode.multiply:
    case InteractionMode.divide:
      final face = projectFootLength(
        looper,
        bank: overlay.activeBank,
        cursor: overlay.cursor,
      );
      return {
        if (overlay.mode == InteractionMode.divide &&
            face.usable(undo, overlay.mode))
          undo,
        if (face.usable(clear, overlay.mode)) clear,
      };
    case InteractionMode.bounce:
      final face = projectFootBounce(
        overlay.footBounce,
        looper,
        bank: overlay.activeBank,
      );
      return {
        for (final button in const [PedalButton.recPlay, PedalButton.stop])
          if (face.enabled(button)) button,
      };
    case InteractionMode.tuner:
      final face = projectFootTuner(
        looper,
        overlay.footTuner,
        overlay.tunerPreferences,
      );
      return {
        for (final button in const [undo, clear, bank])
          if (face[button].available) button,
      };
    case InteractionMode.sessions:
      final face = projectFootSessions(
        overlay.sessionCatalogue,
        overlay.footSessions,
      );
      return {
        for (final button in const [undo, clear, bank])
          if (face[button].available) button,
      };
    case InteractionMode.backing:
      if (backing == null) return const {};
      return {
        for (final button in const [PedalButton.recPlay, undo, clear, bank])
          if (backing.pressable(button) || backing.holdable(button)) button,
      };
    // Every pedal here does its Tracks job, switches a track or an effect,
    // or chooses.
    case InteractionMode.record:
    case InteractionMode.mute:
    case InteractionMode.reverse:
    case InteractionMode.peel:
    case InteractionMode.speed:
      return const {};
  }
}

/// Whether [button] lights in Custom for what the performer put on it: its
/// Press, or its Hold with no Press assigned, acts once or opens a mode.
bool _customJob(ControlState overlay, PedalButton button) {
  final pair = overlay.pedalSetup.customFor(button, bank: overlay.activeBank);
  final action = pair.press ?? pair.hold;
  return action != null &&
      !pair.isUsualFor(button) &&
      overlay.rig.actionResolves(action) &&
      switch (action) {
        // A track chosen, as in Tracks.
        SelectTrackAction() => false,
        InstrumentAction(:final hold) => hold != InstrumentHold.latch,
        TrackOperationAction(:final operation) => !const {
          TrackOperation.mute,
          TrackOperation.solo,
          TrackOperation.fade,
          TrackOperation.reverse,
        }.contains(operation),
        // Record / Play shows the loop.
        CommandAction(
          command: ControlCommand.recordPlay ||
              ControlCommand.recordPerformance,
        ) =>
          false,
        _ => true,
      };
}

/// The pedals whose something is off now: they light dimly, unless they light
/// for a job ([modeJobs]). That is a switch that is off, and a speed, tuner
/// input, session or backing file a press would change to. A pedal that acts
/// once, one that chooses a track, one with nothing to switch, and a track
/// muted or out of the mix in Mute mode are not here. [physicalCustomStates]
/// are the Custom pedals with an on and an off, and [tempoSettings] says
/// whether the click and the count-in can change.
Set<PedalButton> switchesOff(
  LooperState looper,
  ControlState overlay, {
  Map<PedalButton, bool> physicalCustomStates = const {},
  FootBackingProjection? backing,
  TempoState tempoSettings = const TempoState(),
}) {
  final mode = overlay.mode;
  switch (mode) {
    case InteractionMode.fade:
      // A first take still going in has nothing to fade yet.
      return {
        for (final (slot, button) in kTrackSwitches.indexed)
          if (looper.tracks.elementAtOrNull(overlay.bankBaseChannel + slot)
              case final track?
              when track.hasContent &&
                  track.state != TrackState.recording &&
                  !track.fade.attenuated)
            button,
      };
    case InteractionMode.reverse:
      final face = projectFootReverse(looper, bank: overlay.activeBank);
      return {
        for (final (slot, button) in kTrackSwitches.indexed)
          if (face.trackAt(slot) case final track
              when track.usable && !track.reversed)
            button,
      };
    case InteractionMode.fx:
      final face = projectFootFx(
        overlay,
        looper,
        chainAt: overlay.rig.chainEntriesAt,
      );
      return {
        for (final button in PedalButton.values)
          if (face[button].isOn == false) button,
      };
    case InteractionMode.custom:
      return {
        for (final MapEntry(key: button, value: on)
            in physicalCustomStates.entries)
          if (!on) button,
      };
    case InteractionMode.tempo:
      final face = projectFootTempo(looper, tempoSettings);
      return {
        for (final button in const [PedalButton.track2, PedalButton.track3])
          if (!face.isOn(button) && face.usable(button)) button,
      };
    case InteractionMode.transpose:
      // Its Hold turns Transpose off and on.
      return {if (looper.transposeBypass) PedalButton.recPlay};
    case InteractionMode.bounce:
      // Clear switches the option of the step in view.
      final face = projectFootBounce(
        overlay.footBounce,
        looper,
        bank: overlay.activeBank,
      );
      return {
        if ((face.step == FootBounceStep.sources ||
                face.step == FootBounceStep.destination) &&
            !face.lit(PedalButton.clear))
          PedalButton.clear,
      };
    case InteractionMode.tuner:
      final face = projectFootTuner(
        looper,
        overlay.footTuner,
        overlay.tunerPreferences,
      );
      return {
        for (final button in const [PedalButton.stop, ...kTrackSwitches])
          if (face[button].available && !face[button].lit) button,
      };
    case InteractionMode.speed:
      final face = projectFootSpeed(looper);
      return {
        for (final MapEntry(key: button, value: pedal)
            in FootSpeedProjection.pedalRoles.entries)
          if (pedal.factor != null &&
              pedal.factor != face.speed &&
              face.usable(button))
            button,
      };
    case InteractionMode.sessions:
      final face = projectFootSessions(
        overlay.sessionCatalogue,
        overlay.footSessions,
      );
      return {
        for (final button in kTrackSwitches)
          if (face[button].available && !face[button].lit) button,
      };
    case InteractionMode.backing:
      if (backing == null) return const {};
      return {
        for (final button in kTrackSwitches)
          if (backing.pressable(button) && !backing.lights.containsKey(button))
            button,
      };
    // Nothing here is on or off: a pedal chooses a track, and a Peel press
    // takes one more layer off. A track not heard in Mute mode is dark.
    case InteractionMode.record:
    case InteractionMode.mute:
    case InteractionMode.mixer:
    case InteractionMode.quantize:
    case InteractionMode.peel:
    case InteractionMode.multiply:
    case InteractionMode.divide:
      return const {};
  }
}

/// Whether [button] is a slot-less pedal on a hold-less performance surface
/// (Fade, Reverse, Peel, Multiply / Divide).
bool _slotless(InteractionMode mode, PedalButton button) => switch (mode) {
  InteractionMode.fade => FootFadeProjection.pedalRoles[button]!.slot == null,
  InteractionMode.reverse =>
    FootReverseProjection.pedalRoles[button]!.slot == null,
  InteractionMode.peel => FootPeelProjection.pedalRoles[button]!.slot == null,
  InteractionMode.multiply || InteractionMode.divide =>
    FootLengthProjection.rolesFor(mode)[button]!.slot == null,
  _ => false,
};

/// A dark pedal's colour.
const PedalColor ledDark = PedalColor(0, 0, 0);
