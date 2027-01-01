/// The control-surface invariant spec: segno's LED / armed-set / cursor truth
/// rules, written ONCE and enforced twice — the sequence fuzzer
/// (`test/fuzz/`) checks every predicate after each settled step against the
/// REAL engine, and debug builds assert them on every frame projection
/// (`control_projection.dart`). Documentation and enforcement are the same
/// artifact.
///
/// Predicates are over SETTLED states: engine truth is polled (~16 ms), so a
/// command's effect reaches the projections one poll later. Callers settle
/// (pump + poll + microtask flush) before checking; asserting mid-transition
/// is a caller bug, not a violation.
///
/// The rules deliberately RESTATE the derivation (sounding, parked, the armed
/// formula) rather than importing `control_projection.dart` — a spec that
/// called the implementation it checks would be tautological.
///
/// Alongside the single-state invariants there is a TRANSITION-rule section
/// ([controlTransitionRules]): predicates over a settled (pre, post) pair
/// around one action. These constrain what an action may do (e.g. a start
/// from a held transport must unpark the whole loop), which no single-state
/// predicate can express — a deliberate per-track stop is legal, the same
/// stopped track LEFT BEHIND by a start is not. Only the fuzzer owns a step
/// boundary, so these are fuzz-checked (not projection-asserted).
///
/// History: the pre-refactor spec carried `pin`/`fuzzOnly` tags for rules the
/// stored-armed-set architecture could not honour at projection time (a
/// deliberate disarm was indistinguishable from a stale set). With the
/// overlay's explicit `excluded` set, every rule is projection-safe; the
/// retired `cursor-mirrored` pin is now unrepresentable — there is one
/// cursor.
library;

import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/track_effects.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// Everything the spec predicates over: engine truth, the stored-intent
/// overlay, and the projected wire frame.
class ControlContext {
  /// Creates a [ControlContext].
  const new({
    required this.looper,
    required this.overlay,
    required this.frame,
    this.boundChains = const {},
    this.customFunctions = const {},
    this.physicalCustomStates = const {},
    this.pressed = const {},
  });

  /// Engine truth (the polled snapshot projection).
  final LooperState looper;

  /// The stored user intent (mode, cursor, bank, excluded, parkedResume).
  final ControlState overlay;

  /// The projected LED frame (what the hardware pedal renders).
  final PedalStateFrame frame;

  /// The resolved `enabled` of every track switch that carries an FX binding,
  /// by channel. Absent means unbound; a present null means the binding no
  /// longer resolves. See `projectTrackLed`.
  final Map<int, bool?> boundChains;

  /// Function-state facts for Custom's physical track switches, by LED slot.
  final Map<int, bool> customFunctions;

  /// Current function-state facts for all ten physical switches in Custom.
  final Map<PedalButton, bool> physicalCustomStates;

  /// The switches held right now. A held switch lights whatever its function
  /// state, so the press shows at once.
  final Set<PedalButton> pressed;
}

/// One named rule whose check returns `null` when satisfied, or a description
/// of the violation.
class ControlInvariant {
  /// Creates a [ControlInvariant].
  const new(this.name, this.check);

  /// Stable identifier, used in failure output and corpus annotations.
  final String name;

  /// Returns `null` when the rule holds for the context, else a violation
  /// message.
  final String? Function(ControlContext c) check;
}

Track? _trackAt(LooperState s, int channel) =>
    channel >= 0 && channel < s.tracks.length ? s.tracks[channel] : null;

bool _playable(Track t) => t.hasContent || t.isCapturing;

bool _sounding(Track t) =>
    t.hasContent &&
    !t.muted &&
    (t.state == TrackState.playing || t.state == TrackState.overdubbing);

/// Whether [t] waits to start and the pedal shows it (Record and Mute mode,
/// SEG-201).
bool _startWait(ControlContext c, Track t) =>
    t.wait == TrackWait.start &&
    t.channel < PedalStateFrame.trackCount &&
    (c.overlay.mode == InteractionMode.record ||
        c.overlay.mode == InteractionMode.mute);

/// The waiting Song or Band section the pedal shows (Record mode, and
/// Band's Mute mode): the model's own fact (`songWaitingSection`), gated by
/// mode and the wire.
int? _queuedSong(ControlContext c) {
  final queued = c.looper.songWaitingSection;
  final shown =
      c.overlay.mode == InteractionMode.record ||
      (c.overlay.mode == InteractionMode.mute &&
          c.looper.transport.looperMode == LooperMode.band);
  if (!shown || queued == null || queued >= PedalStateFrame.trackCount) {
    return null;
  }
  return queued;
}

bool _parked(LooperState s) =>
    s.tracks.any((t) => t.hasContent) &&
    !s.tracks.any(
      (t) =>
          t.hasContent &&
          (t.state == TrackState.playing ||
              t.state == TrackState.overdubbing ||
              t.wait == TrackWait.start),
    );

/// The control-surface invariants, most fundamental first.
final List<ControlInvariant> controlInvariants = [
  // The auto-unmute rule as a state predicate: a muted track unmutes the
  // moment it starts recording, and a mute issued mid-capture punches the
  // capture out (the mute itself lands with the capture end) — so a settled
  // state NEVER shows a capturing track muted. Recording into silence was
  // the original bug class (a Stop-muted parked track punched into a silent
  // overdub).
  ControlInvariant('capturing-never-muted', (c) {
    for (final t in c.looper.tracks) {
      if (t.isCapturing && t.muted) {
        return 'track ${t.channel} is ${t.state.name} while muted';
      }
    }
    return null;
  }),
  ControlInvariant('depths-sane', (c) {
    for (final t in c.looper.tracks) {
      if (t.undoDepth < 0 || t.redoDepth < 0) {
        return 'track ${t.channel} negative depth';
      }
      if (t.state == TrackState.empty &&
          (t.lengthFrames != 0 || t.undoDepth != 0)) {
        return 'EMPTY track ${t.channel} has length ${t.lengthFrames} / '
            'undoDepth ${t.undoDepth}';
      }
    }
    return null;
  }),
  ControlInvariant('cursor-and-bank-in-range', (c) {
    final cursor = c.overlay.cursor;
    if (cursor < 0 || cursor >= 8) return 'cursor $cursor out of range';
    final bank = c.overlay.activeBank;
    if (bank < 0 || bank >= ControlState.bankCount) {
      return 'bank $bank out of range';
    }
    return null;
  }),
  // Record and Mute show the tracks' own bank, and Custom its page: no
  // foot mode's paging leaks into either.
  ControlInvariant('bank-in-view-is-the-modes-own', (c) {
    final overlay = c.overlay;
    if (overlay.mode.isPlateState && overlay.activeBank != overlay.trackBank) {
      return '${overlay.mode.name} shows bank ${overlay.activeBank}, the '
          "tracks' bank is ${overlay.trackBank}";
    }
    if (overlay.mode == InteractionMode.custom &&
        overlay.activeBank != overlay.customBank) {
      return 'custom shows bank ${overlay.activeBank}, its own is '
          '${overlay.customBank}';
    }
    return null;
  }),
  ControlInvariant('frame-mirrors-overlay', (c) {
    if (c.frame.selectedTrack != c.overlay.cursor) {
      return 'frame cursor ${c.frame.selectedTrack} != overlay '
          '${c.overlay.cursor}';
    }
    if (c.frame.activeBank != c.overlay.activeBank) {
      return 'frame bank ${c.frame.activeBank} != overlay '
          '${c.overlay.activeBank}';
    }
    final want = switch (c.overlay.mode) {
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
    };
    if (c.frame.mode != want) {
      return 'frame mode ${c.frame.mode} != overlay mode ${c.overlay.mode}';
    }
    return null;
  }),
  // The invalidation table as predicates: stored sets may only reference
  // tracks that still hold (or are finishing) a loop.
  ControlInvariant('stored-intent-playable', (c) {
    for (final channel in c.overlay.excluded.followedBy(
      c.overlay.parkedResume,
    )) {
      final t = _trackAt(c.looper, channel);
      if (t == null || !_playable(t)) {
        return 'stored intent references non-playable channel $channel';
      }
    }
    return null;
  }),
  ControlInvariant('empty-track-dark', (c) {
    // Rec, Mute and Fade. FX and Custom report their assigned function
    // state, which need not depend on whether this track contains audio; an
    // empty track cannot be attenuated (Clear resets its envelope).
    if (c.overlay.mode == InteractionMode.fx ||
        c.overlay.mode == InteractionMode.custom ||
        c.overlay.mode == InteractionMode.mixer) {
      return null;
    }
    for (final t in c.looper.tracks) {
      if (t.state != TrackState.empty ||
          t.channel >= c.frame.trackLeds.length) {
        continue;
      }
      final led = c.frame.trackLeds[t.channel];
      final isCursor =
          c.overlay.mode == InteractionMode.record &&
          t.channel == c.overlay.cursor;
      // An empty section waiting to record is lit to say so (#1323).
      final waiting = t.channel == _queuedSong(c);
      if (!isCursor && !waiting && led != PedalTrackLed.off) {
        return 'EMPTY track ${t.channel} shows $led';
      }
    }
    return null;
  }),
  // Custom's LED follows the derived function state; an unavailable or
  // unassigned control cannot be made lit by a stale projection input.
  ControlInvariant('custom-led-mirrors-function-state', (c) {
    if (c.overlay.mode != InteractionMode.custom) return null;
    for (var channel = 0; channel < c.frame.trackLeds.length; channel++) {
      final button = kTrackSwitches[channel % ControlState.tracksPerBank];
      final pair = c.overlay.pedalSetup.customFor(
        button,
        bank: channel ~/ ControlState.tracksPerBank,
      );
      final available = pair.press != null || pair.hold != null;
      final active = available && (c.customFunctions[channel] ?? false);
      final lit = c.frame.trackLeds[channel] != PedalTrackLed.off;
      if (lit != active) {
        return 'custom track $channel is ${lit ? 'lit' : 'dark'} but its '
            'function is ${active ? 'active' : 'inactive'}';
      }
    }
    return null;
  }),
  ControlInvariant('physical-custom-led-mirrors-function-state', (c) {
    if (c.overlay.mode != InteractionMode.custom) return null;
    for (final button in PedalButton.values) {
      if (button == PedalButton.mode || button == PedalButton.bank) continue;
      final pair = c.overlay.pedalSetup.customFor(
        button,
        bank: c.overlay.activeBank,
      );
      final available = pair.press != null || pair.hold != null;
      final lit = c.frame.isLit(button);
      // What is on lights, and what has no assignment is dark. Between the
      // two a pedal may be dim, or show the loop.
      if (c.pressed.contains(button) ||
          available && (c.physicalCustomStates[button] ?? false)) {
        if (!lit) return 'custom ${button.name} is on but its light is dark';
      } else if (!available && lit) {
        return 'custom ${button.name} is lit with nothing assigned';
      }
    }
    return null;
  }),
  // The Song queue the pedal shows is the engine's (#1077, #1323): the
  // waiting section reads green to play or red to record, its pill fills by
  // the engine's own progress, and nothing waits on the plate that the
  // engine is not holding. With no section waiting, the fill is the first
  // track on the plate that waits to start (SEG-201), green too.
  ControlInvariant('song-queue-mirrors-engine', (c) {
    // On the Sessions face the frame's one fill is a hold to open's
    // ([sessions-fill-is-a-held-switch]); no waiting section is drawn there.
    if (c.overlay.mode == InteractionMode.sessions) return null;
    const perBank = ControlState.tracksPerBank;
    final base = c.overlay.activeBank * perBank;
    final section = _queuedSong(c);
    Track? start;
    for (final t in c.looper.tracks) {
      if (!_startWait(c, t)) continue;
      if (t.channel != section &&
          c.frame.trackLeds[t.channel] != PedalTrackLed.green) {
        return 'track ${t.channel} waits to start and is not green';
      }
      if (t.channel >= base && t.channel < base + perBank) start ??= t;
    }
    final queued = section ?? start?.channel;
    final share = section == null
        ? start?.waitProgress ?? 0
        : c.looper.transport.songQueueProgress;
    final onPlate = queued != null && queued >= base && queued < base + perBank;
    final button = onPlate
        ? PedalButton.values[PedalButton.track1.index + queued - base]
        : null;
    if (c.frame.queuedButton != button) {
      return 'queued pill ${c.frame.queuedButton} != engine queue $button';
    }
    final progress = onPlate ? (share * 255).floor().clamp(0, 254) : 0;
    if (c.frame.queuedProgress != progress) {
      return 'queued fill ${c.frame.queuedProgress} != engine wait $progress';
    }
    final colour = section != null && c.looper.transport.songQueueRecord
        ? PedalTrackLed.red
        : PedalTrackLed.green;
    if (queued != null && c.frame.trackLeds[queued] != colour) {
      return 'queued Song section $queued is not ${colour.name}';
    }
    if (button != null && !c.frame.isLit(button)) {
      return 'queued pill $button is dark';
    }
    return null;
  }),
  // The Sessions face's fill is a hold to open (#1921): a held track switch,
  // lit, so the board has a colour to fill it in.
  ControlInvariant('sessions-fill-is-a-held-switch', (c) {
    if (c.overlay.mode != InteractionMode.sessions) return null;
    final button = c.frame.queuedButton;
    if (button == null) return null;
    if (!kTrackSwitches.contains(button)) {
      return 'sessions fill on ${button.name}, which opens nothing';
    }
    if (!c.pressed.contains(button)) {
      return 'sessions fill on ${button.name}, which is not held';
    }
    if (!c.frame.isLit(button)) return 'sessions fill ${button.name} is dark';
    return null;
  }),
  ControlInvariant('muted-dark-in-mute', (c) {
    if (c.overlay.mode != InteractionMode.mute) return null;
    final queued = _queuedSong(c);
    for (final t in c.looper.tracks) {
      // Lit to say it is waiting.
      if (t.channel == queued || _startWait(c, t)) continue;
      if (t.muted &&
          t.channel < c.frame.trackLeds.length &&
          c.frame.trackLeds[t.channel] != PedalTrackLed.off) {
        return 'muted track ${t.channel} shows '
            '${c.frame.trackLeds[t.channel]}';
      }
    }
    return null;
  }),
  // The redo-relight rule, now projection-safe: anything sounding in the mix
  // that the user did NOT deliberately exclude reads green. Sound-but-dark
  // was the original bug class; under pure derivation it is structurally
  // unreachable — this pins it against regressions in the derivation itself.
  ControlInvariant('sounding-unexcluded-green', (c) {
    if (c.overlay.mode != InteractionMode.mute) return null;
    if (_parked(c.looper)) return null; // nothing sounds while parked
    for (final t in c.looper.tracks) {
      if (!_sounding(t) || c.overlay.excluded.contains(t.channel)) continue;
      if (t.channel < c.frame.trackLeds.length &&
          c.frame.trackLeds[t.channel] != PedalTrackLed.green) {
        return 'sounding track ${t.channel} LED is '
            '${c.frame.trackLeds[t.channel]}, not green';
      }
    }
    return null;
  }),
  // While parked, the LEDs preview exactly what Rec/Play resumes.
  // Song previews nothing while parked: its Rec/Play starts one section.
  ControlInvariant('parked-preview-matches-resume', (c) {
    if (c.overlay.mode != InteractionMode.mute ||
        c.looper.transport.looperMode == LooperMode.song ||
        !_parked(c.looper)) {
      return null;
    }
    final queued = _queuedSong(c);
    for (var ch = 0; ch < c.frame.trackLeds.length; ch++) {
      if (ch == queued) continue; // lit to say it is waiting (Band)
      final t = _trackAt(c.looper, ch);
      final wantGreen =
          c.overlay.parkedResume.contains(ch) && !(t?.muted ?? false);
      final green = c.frame.trackLeds[ch] == PedalTrackLed.green;
      if (wantGreen != green) {
        return 'parked LED $ch is ${c.frame.trackLeds[ch]} but resume '
            'membership is ${c.overlay.parkedResume.contains(ch)}';
      }
    }
    return null;
  }),
  ControlInvariant('capturing-red-in-rec', (c) {
    if (c.overlay.mode != InteractionMode.record) return null;
    for (final t in c.looper.tracks) {
      if (t.isCapturing &&
          t.channel < c.frame.trackLeds.length &&
          c.frame.trackLeds[t.channel] != PedalTrackLed.red) {
        return 'capturing track ${t.channel} LED is '
            '${c.frame.trackLeds[t.channel]}, not red';
      }
    }
    return null;
  }),
  // FX mode's LED rule: every track LED reads the track's effects, unless they
  // are held off for room — blue engaged, dark otherwise (R8: the
  // meaning changes per mode, the wire does not). A channel the engine does
  // not expose reads dark.
  // Named for the unbound case, which is still most of them: a switch with no
  // binding stomps its own channel's Track-stage chain, so its LED mirrors
  // that flag. A BOUND switch drives something else entirely — a chain on any
  // stage, or one slot inside one — and mirroring the track chain there was
  // the bug this rule was enforcing rather than catching (#631).
  ControlInvariant('fx-led-mirrors-what-the-switch-drives', (c) {
    if (c.overlay.mode != InteractionMode.fx) return null;
    for (var ch = 0; ch < c.frame.trackLeds.length; ch++) {
      final bound = c.boundChains.containsKey(ch);
      // In Inputs no track LED speaks: the switches stand for inputs.
      final on =
          c.overlay.footFx.domain == FootMixerDomain.tracks &&
          (bound
              ? c.boundChains[ch] ?? false
              : switch (_trackAt(c.looper, ch)) {
                  null => false,
                  final track => trackEffectsOn(track, c.looper.fxHeld),
                });
      final want = on ? PedalTrackLed.blue : PedalTrackLed.off;
      if (c.frame.trackLeds[ch] != want) {
        return 'FX LED $ch is ${c.frame.trackLeds[ch]} but the '
            '${bound ? 'bound target' : 'track chain'} reads $on';
      }
    }
    return null;
  }),
  ControlInvariant('ring-length-iff-loops', (c) {
    // The ring shows a length only when there is BOTH something holding (or
    // capturing) a loop AND an established grid: a defining recording has no
    // length until it finalizes (dark ring), and an undone-to-empty ghost
    // grid with zero content must not render either.
    final anyLoop = c.looper.tracks.any((t) => t.hasContent || t.isCapturing);
    final want = anyLoop && c.looper.transport.masterLengthFrames > 0;
    final lit = c.frame.loopLengthMicros > 0;
    if (want != lit) {
      return 'loopLengthMicros ${c.frame.loopLengthMicros} but anyLoop == '
          '$anyLoop with master ${c.looper.transport.masterLengthFrames}';
    }
    return null;
  }),
];

/// Evaluates the invariants against [c]; returns the violations
/// (`"name: message"`), empty when all hold.
List<String> checkControlInvariants(ControlContext c) => [
  for (final invariant in controlInvariants)
    if (invariant.check(c) case final String message)
      '${invariant.name}: $message',
];

// ---------------------------------------------------------------------------
// Transition rules: predicates over a (pre, post) pair of SETTLED states.
// ---------------------------------------------------------------------------

/// A settled-state pair around one applied action. Unlike [ControlInvariant]
/// (a single-state predicate, also asserted at projection time), a transition
/// rule constrains what an ACTION may do — it needs the before picture, so
/// only the sequence fuzzer (which owns the step boundary) can check it.
class LooperTransition {
  /// Creates a [LooperTransition].
  const new({required this.pre, required this.post});

  /// Engine truth settled BEFORE the action.
  final LooperState pre;

  /// Engine truth settled AFTER the action.
  final LooperState post;
}

/// One named transition rule; `null` when satisfied, else a violation
/// description.
class ControlTransitionRule {
  /// Creates a [ControlTransitionRule].
  const new(this.name, this.check);

  /// Stable identifier, used in failure output and corpus annotations.
  final String name;

  /// Returns `null` when the rule holds for the transition, else a violation
  /// message.
  final String? Function(LooperTransition t) check;
}

/// Whether the transport is HELD: no track is playing, recording, overdubbing
/// or waiting to start, so the engine's loop clock sits at the top.
/// Deliberately wider than [_parked] (which ignores `recording` — a lone
/// defining take reads as "parked" to the LEDs but the transport is very much
/// active).
bool _transportHeld(LooperState s) => !s.isPlaying;

bool _running(Track t) =>
    t.state == TrackState.playing ||
    t.state == TrackState.overdubbing ||
    t.state == TrackState.recording;

/// Whether a step brought back what a Clear took from the track.
bool _clearUndone(Track pre, Track post) =>
    pre.clearRestore && !post.clearRestore && post.redoDepth > 0;

/// The transition rules the fuzzer checks around every step.
final List<ControlTransitionRule> controlTransitionRules = [
  // The unpark rule: starting to record or play ANYTHING while the transport
  // is held resumes the ENTIRE loop — after the settle, no content track may
  // still sit frozen. (Mutes are preserved: unparking un-freezes, it does not
  // un-silence.) Holds for every surface and every start path: pedal, bloc,
  // record punch-ins, plain plays, and redo-from-empty resurrection. Song is
  // the exception: it plays one section at a time (#1077). Band resumes its
  // rhythm tracks but not its sections (#1323), so a Band section is not held
  // to the rule. Undo of a Clear starts nothing either: it puts that one track
  // back as the Clear found it, and leaves the tracks alone that are stopped,
  // before the Clear or since (SEG-338).
  ControlTransitionRule('unpark-on-start', (t) {
    if (t.post.transport.looperMode == LooperMode.song) return null;
    if (!_transportHeld(t.pre)) return null;
    if (!t.pre.tracks.any((tr) => tr.hasContent)) return null;
    final started = t.post.tracks.any((tr) {
      final pre = tr.channel < t.pre.tracks.length
          ? t.pre.tracks[tr.channel]
          : null;
      return _running(tr) &&
          (pre == null || !(_running(pre) || _clearUndone(pre, tr)));
    });
    if (!started) return null;
    for (final tr in t.post.tracks) {
      if (t.post.isSection(tr.channel)) continue;
      if (tr.hasContent && tr.state == TrackState.stopped) {
        return 'track ${tr.channel} still parked after a start woke the '
            'transport';
      }
    }
    return null;
  }),
  // Song's side of the same moment: a start from a held rig (a take, a
  // punch-in, a Play) wakes only the section it starts (#1077).
  // Captures are not counted: a Count-in launch can commit a take beside
  // the section it plays ('section exclusion changes playback, not capture
  // ownership').
  ControlTransitionRule('song-start-one-section', (t) {
    if (t.post.transport.looperMode != LooperMode.song) return null;
    if (!_transportHeld(t.pre)) return null;
    final playing = t.post.tracks
        .where((tr) => tr.state == TrackState.playing)
        .length;
    return playing > 1
        ? '$playing sections play after one start from a held rig'
        : null;
  }),
];

/// Evaluates the transition rules against [t]; returns the violations
/// (`"name: message"`), empty when all hold.
List<String> checkControlTransitionRules(LooperTransition t) => [
  for (final rule in controlTransitionRules)
    if (rule.check(t) case final String message) '${rule.name}: $message',
];

/// Assert-mode hook for projection time: throws (listing every violation)
/// when the spec is broken, returns true otherwise. Usable inside
/// `assert(...)` for zero release-mode cost.
bool debugControlInvariantsHold(ControlContext c) {
  final violations = checkControlInvariants(c);
  if (violations.isNotEmpty) {
    throw StateError(
      'control invariants violated:\n  ${violations.join('\n  ')}',
    );
  }
  return true;
}
