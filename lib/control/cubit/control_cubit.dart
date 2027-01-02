import 'dart:async';
import 'dart:convert';
import 'dart:developer' as dev;
import 'dart:math' as math;

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc/bloc.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/play_all.dart';
import 'package:segno/app/track_mute.dart';
import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/binding/binding_scope.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
import 'package:segno/control/binding/control_value_resolver.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_control_writer.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_assignments.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/midi_edit.dart';
import 'package:segno/control/binding/midi_learn.dart';
import 'package:segno/control/binding/owned_value_control.dart';
import 'package:segno/control/binding/pedal_binding.dart';
import 'package:segno/control/binding/pedal_binding_set.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_colours.dart';
import 'package:segno/control/binding/pedal_led_map.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/control_projection.dart';
import 'package:segno/control/foot_fade_actions.dart';
import 'package:segno/control/foot_length_actions.dart';
import 'package:segno/control/foot_mixer_actions.dart';
import 'package:segno/control/foot_peel_actions.dart';
import 'package:segno/control/foot_quantize_actions.dart';
import 'package:segno/control/foot_reverse_actions.dart';
import 'package:segno/control/foot_speed_actions.dart';
import 'package:segno/control/foot_transpose_actions.dart';
import 'package:segno/control/foot_tuner_actions.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/model/foot_backing.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/control/model/foot_fade.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_length.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/control/model/foot_peel.dart';
import 'package:segno/control/model/foot_quantize.dart';
import 'package:segno/control/model/foot_record_contact.dart';
import 'package:segno/control/model/foot_reverse.dart';
import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/control/model/foot_speed.dart';
import 'package:segno/control/model/foot_tempo.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/control/model/foot_tuner.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/backing_settings.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/application/track_transport_settings.dart';
import 'package:segno/looper/model/audio_tempo.dart';
import 'package:segno/looper/model/click_mode.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:segno/looper/model/pending_step.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/model/tempo_step.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:session_repository/session_repository.dart'
    show
        GoToSongCommand,
        NewSessionCommand,
        NextSongCommand,
        OpenSessionCommand,
        PreviousSongCommand,
        RefreshSessionsCommand,
        SaveSessionCommand,
        SessionControls;
import 'package:settings_repository/settings_repository.dart';

part 'control_foot_fade.dart';
part 'control_foot_length.dart';
part 'control_foot_mixer.dart';
part 'control_foot_peel.dart';
part 'control_foot_reverse.dart';
part 'control_foot_sessions.dart';
part 'control_foot_backing.dart';
part 'control_foot_bounce.dart';
part 'control_foot_speed.dart';
part 'control_foot_tempo.dart';
part 'control_foot_quantize.dart';
part 'control_foot_transpose.dart';
part 'control_foot_tuner.dart';
part 'control_midi.dart';
part 'control_state.dart';

/// Controller origins captured before work queues: the Mixer's topology
/// revisions and each owned value's lifetime and ordinary revision.
typedef _ControlOrigins = ({
  Map<MixValueTarget, int> mix,
  Map<OwnedValueTarget, Object> owned,
});

/// The parts of a [LooperState] the rig is read from: the shape of each
/// track's, lane's, output's and the All tracks chain ([_shape]), the take
/// state that moves a lane's chain provenance, and which tracks, lanes,
/// inputs, pairs and buses there are, with the engine lifetime. Levels, pans,
/// balances and effect settings are not: the rig's readers name, place,
/// resolve and power targets, and read no values. The input chains are not
/// in a LooperState; their own announces re-read the rig.
final class _RigInputs extends Equatable {
  new(LooperState state)
    : props = [
        for (final track in state.tracks)
          [
            track.channel,
            track.state,
            _shape(track.effects),
            track.chainEnabled,
            for (final lane in track.lanes)
              [_shape(lane.effects), lane.chainEnabled, lane.hasContent],
          ],
        {
          for (final MapEntry(:key, :value) in state.outputChains.entries)
            key: [_shape(value.entries), value.chainEnabled],
        },
        [
          _shape(state.allTracksChain.entries),
          state.allTracksChain.chainEnabled,
        ],
        state.outputBusCount,
        state.inputSetup.pairs.keys.toSet(),
        state.laneCounts,
        state.status.inputChannels,
        state.status.excludedInputMask,
        state.mixGeneration,
      ];

  @override
  final List<Object?> props;

  /// What a chain's entries are and whether each is on, without their
  /// settings: a controller sweeping a parameter changes none of it.
  static List<Object?> _shape(List<TrackEffect> entries) => [
    for (final entry in entries) entry.shape,
  ];
}

/// What an instrument action holds under in the note dispatcher: the control
/// it is assigned to, and the action, since one control can carry several.
final class _HeldAction extends Equatable {
  const new(this.control, this.action);

  final Object control;
  final InstrumentAction action;

  @override
  List<Object?> get props => [control, action];
}

final class _ExternalFeedbackBatch {
  new(this._report);

  final void Function(ExternalFeedback feedback) _report;
  final actions = <ExternalActionResult>[];
  final powers = <FxBindingTarget, bool>{};
  final values = <ControlValueTarget, double>{};
  var _pending = 1;

  void addAction(ControlAction action, List<int> channels) {
    actions.add(ExternalActionResult(action, channels));
  }

  void beginWrite() => _pending++;

  void finishWrite({
    Map<FxBindingTarget, bool> powers = const {},
    Map<ControlValueTarget, double> values = const {},
  }) {
    this
      ..powers.addAll(powers)
      ..values.addAll(values);
    finish();
  }

  void finish() {
    _pending--;
    if (_pending != 0) return;
    final feedback = ExternalFeedback(
      actions: actions,
      powers: powers,
      values: values,
    );
    if (!feedback.isEmpty) _report(feedback);
  }
}

/// Whether [target] is a shared value: a Mixer value or one an owner outside
/// Control holds (Click, Decay, One-shot, Record length and timing, Click
/// mode, Count-in).
bool _isSharedValue(ControlValueTarget target) =>
    target is MixValueTarget || target is OwnedValueTarget;

/// A binding refused because the effects it could switch on would not fit
/// the effects budget (#1723). Nothing was saved.
final class FxReachOverBudget implements Exception {
  /// Creates the refusal.
  const new();

  @override
  String toString() => 'Not enough effects budget for what it can switch on';
}

/// The press/long-press state machine every gestural footswitch shares.
///
/// [press] arms a hold timer and remembers the tap action; holding past the
/// threshold runs `onHold` and RETIRES that action, so the matching [release]
/// stays silent. Releasing first runs it instead. Both callbacks are built at
/// press time, so anything a gesture must latch (the undo target channel) is
/// simply captured by the closures — a later on-screen change cannot retarget
/// the action the foot already committed to.
///
/// A gesture whose action fires on the press itself (the FX Stop panic) passes
/// no `onTap`: its release then only retires the pending hold, which is what
/// makes a synthetic release — the on-screen plate note-off'ing a held switch
/// as it leaves the tree — harmless.
///
/// The remembered tap action doubles as the armed flag: a release with nothing
/// pending is inert, so an unmatched release can never fire a stale gesture.
class _HoldGesture {
  Timer? _timer;
  void Function()? _onTap;
  bool Function()? _stillValid;
  bool _active = false;

  void Function()? _onSettled;

  /// [onSettled] runs exactly once when the pending hold stops being
  /// pending: just before [onHold] fires, on the [release] that runs the
  /// tap, or on [cancel] — the edges the Pending Hold cue follows (#1229).
  void press({
    required Duration threshold,
    required void Function() onHold,
    required bool Function() stillValid,
    void Function()? onTap,
    void Function()? onSettled,
  }) {
    if (_active) return;
    _active = true;
    _onTap = onTap;
    _stillValid = stillValid;
    _onSettled = onSettled;
    _timer?.cancel();
    _timer = Timer(threshold, () {
      if (!_active || !stillValid()) {
        cancel();
        return;
      }
      _timer = null;
      _onTap = null; // handled as a hold: the release stays silent
      _settle();
      onHold();
    });
  }

  void release() {
    if (!_active) return;
    final valid = _stillValid?.call() ?? false;
    _active = false;
    _timer?.cancel();
    _timer = null;
    final onTap = _onTap;
    _onTap = null;
    _stillValid = null;
    _settle();
    if (valid) onTap?.call();
  }

  /// Drops the pending hold and tap without running either — cubit teardown.
  void cancel() {
    _active = false;
    _timer?.cancel();
    _timer = null;
    _onTap = null;
    _stillValid = null;
    _settle();
  }

  void _settle() {
    final settled = _onSettled;
    _onSettled = null;
    settled?.call();
  }
}

/// A pending hold that clears, as its pill fill tracks it (#1534): its own
/// clock from the fill's start, the time the fill runs, and whether it can
/// still fire.
class _ClearFill {
  new({required this.fillTime, required this.stillValid});

  final Stopwatch clock = Stopwatch()..start();
  final Duration fillTime;
  final bool Function() stillValid;
}

/// A pending Hold to open on the Sessions face, as its fill tracks it
/// (#1921): the switch, its own clock from the press, and the time the
/// fill runs.
class _OpenFill {
  new({required this.button, required this.fillTime});

  final PedalButton button;
  final Stopwatch clock = Stopwatch()..start();
  final Duration fillTime;
}

/// The ONE control-surface interpreter and the ONE owner of stored user
/// intent ([ControlState]) — a single business-logic-layer unit, per the
/// layered architecture: repositories are composed at the bloc level, so
/// there is no domain-service orphan between the repositories and the blocs,
/// and no cubit ever depends on another cubit.
///
/// Inputs arrive only through repository streams and its own methods:
/// - `LooperRepository.looperState` drives [_reduce] — the invalidation
///   table every stored bit obeys (cursor clamps; excluded/parkedResume
///   members drop when their track empties) — plus the frame re-projection.
/// - `PedalRepository.events` delivers the decoded footswitches, which call
///   the SAME intent methods the keyboard and on-screen widgets call — the
///   surfaces cannot diverge in the command sequences they issue.
///
/// Outputs leave only through repositories: engine commands via
/// [LooperRepository], and the projected LED frame (`projectFrame`, a pure
/// function of `(LooperState × ControlState)`) diff-pushed via
/// [PedalRepository]. Derived state is never stored, so it can never go
/// stale.
class ControlCubit({
  required LooperRepository looper,
  required final LogSink _log,
  required final PedalRepository _pedal,
  required SettingsRepository settings,
  required PerformanceRepository performance,
  required final MixSettingsCoordinator _mixSettings,
  required final FxChainPersistence _fxPersistence,
  required OwnedValueControl ownedValues,
  required FadeSettings fadeSettings,
  required final TunerSettings _tunerSettings,
  required final SessionControls _sessions,

  /// How tracks start and stop; without it, the defaults.
  final TrackTransportSettings? _transport,
  ControllerRepository? controller,
  MidiDeviceRepository? midiDevices,
  final InstrumentRepository? _instruments,
  final BackingPlayer? _backing,
  final BackingSettings? _backingSettings,
  final TempoSettings? _tempo,
  SettingsOwner<InheritSnapshot<LoopQuantize>, int?>? loopQuantize,
  final Duration Function()? _midiClock,
  final Duration _learnTimeout = const Duration(seconds: 15),
  final bool Function() _takeLocked = _neverLocked,

  /// Holds continuous writes (expression, External values, MIDI values)
  /// during Session transitions and disposal. The power-off route does not
  /// hold them: it blocks only takes, through [_takeLocked].
  final bool Function() _inputLocked = _neverLocked,
}) extends Cubit<ControlState> {
  /// Creates a [ControlCubit] over the shared repositories.
  ///
  /// [performance] tells this cubit whether a take runs, and backs the
  /// clear-while-armed persist-before-clear ordering. Arming goes through
  /// the recorder instead ([ControlState.performanceToggleRequest]): cubits
  /// never call cubits, so the app hands each request over.
  ///
  /// [controller] is the external-MIDI seam (part 7): its resolved binding
  /// events land at the same dispatch point the pedal's do, so a discrete CC
  /// stomps exactly like a footswitch. [midiDevices] supplies every captured
  /// MIDI device's messages, and the connectivity this cubit needs to honour
  /// the release-all rule when a device disappears (B1). Both are optional —
  /// a build or test with no MIDI seam simply never receives external
  /// control.
  ///
  /// [_instruments] plays the instrument actions (#1197) and says what its
  /// buttons play; without it they are refused and not offered.
  ///
  /// [_tempo] owns the tempo, the click and the count-in the Tempo foot mode
  /// sets; without it those pedals do nothing.
  ///
  /// [loopQuantize] is the setting the Quantize foot mode changes; without it
  /// those pedals do nothing.
  ///
  /// [_backing] and [_backingSettings] play the session's backing files and
  /// keep what happens at the end of one (SEG-60); without them the backing
  /// actions are refused.
  ///
  /// [_takeLocked] suppresses Rec / overdub / perf-arm while the power-off
  /// route is up, so a take cannot start behind the dialog. [_inputLocked]
  /// holds continuous writes (expression sweeps, External values, MIDI
  /// values) during Session transitions and disposal only; the power-off
  /// route leaves them running until its flush suspends input.
  ///
  /// [_sessions] carries the session commands a control can be assigned
  /// (#1229, #1910) and the Sessions face's Open and re-list to the
  /// session layer, and brings back a loaded session's pedal bindings and
  /// the release of held momentaries; this cubit keeps the bindings in force
  /// set there for a session save. The session's own notices say how it
  /// went, and the catalogue comes back through [setSessionCatalogue].
  this : super(const ControlState()) {
    _fxPersistence.onOrdinaryWrite = _onOrdinaryFxWrite;
    _mixSettings.onOrdinaryValues = _onOrdinaryMixValues;
    _mixSettings.onInvalidatedValues = _invalidateMixTargets;
    _ownedLifetimes = _owned.lifetimes;
    _ownedOrdinarySub = _owned.ordinaryChanges.listen((change) {
      if (change.superseded) _supersedeParameterClaims(change.target);
      if (change.value case final value?) {
        _onOrdinaryFxWrite(change.target, value);
      }
    });
    _midiSession = _looper.sessionRevision;
    _midiCaptures = midiDevices?.sessions ?? const {};
    _looperSub = _looper.looperState.listen(_onLooperState);
    // The input chains are not in a LooperState: every structural write to
    // one (the chain, its power, an entry's power, a relink) is announced,
    // and a session load replaces the rig without saying which inputs
    // changed. A parameter write changes nothing the rig's readers use.
    _rigSubs = [
      _looper.monitorChanges.listen((_) => _onRigChange()),
      _looper.rigReplaced.listen((_) => _onRigChange()),
      // An instrument added, renamed or removed, its button notes or its
      // sound. A parameter moving is none of these.
      ?_instruments?.states
          .map(
            (instruments) => [
              for (final i in instruments.workingCopy.instruments)
                (i.id, i.name, i.buttonNotes.join(','), i.soundId),
            ].join(),
          )
          .distinct()
          .listen((_) => _onRigChange()),
      // A latch lights its switch, whoever ended it.
      ?_instruments?.holdChanges.listen((_) {
        if (!isClosed) _pushProjected();
      }),
      // Fade's Undo and Clear light only while its times can be used.
      fadeSettings.changes.listen((_) {
        if (!isClosed) _pushProjected();
      }),
    ];
    _eventsSub = _pedal.events.listen(_handleEvent);
    _statusSub = _pedal.statusChanges.listen(_onLinkStatus);
    _perfStatusSub = _performance.captureStatus.listen(_onPerformanceStatus);
    _bindingSub = controller?.bindingEvents.listen(_onControllerBindingEvent);
    _midiSub = midiDevices?.connections.listen(_onMidiConnection);
    _midiMessageSub = midiDevices?.messages.listen(_onMidiInput);
    _tunerSub = _tunerSettings.changes.listen(_onTunerPreferences);
    // The player reports its position many times a second; the projection
    // leaves it out, so only a change the lights could show makes a frame.
    _backingSub = _backing?.states
        .map((_) => _projectBacking())
        .distinct()
        .listen(_onBackingProjection);
    // Whether the click and the count-in can change lights their pedals.
    _tempoSub = _tempo?.stream.listen((_) => _pushProjected());
    _looper.setFxReach(fxReachOf(state));
    _sendArmedTrack();
    if (_tunerSettings.live != state.tunerPreferences) {
      emit(state.copyWith(tunerPreferences: _tunerSettings.live));
    }
    _refreshRig();
    _unfollowSessions = _sessions.follow(
      loaded: _onSessionLoaded,
      release: releaseAllMomentary,
      // A new session is empty, so it starts in Record from any mode.
      newSession: () => setMode(InteractionMode.record),
    );
  }

  // Stops following the session loads and the release of held momentaries.
  late final void Function() _unfollowSessions;

  final MidiDeviceRepository? _midiDevices = midiDevices;

  // Performance requests the recorder has not answered yet, by number.
  final _performanceToggles = <int, Completer<PerformanceToggleOutcome>>{};

  // Refusals announced with their own words (by this cubit, or by the
  // recorder for a refused performance arm), so the generic assigned-action
  // notice can tell it was said.
  int _ownNotices = 0;
  final _midiStopwatch = Stopwatch()..start();
  Duration _midiReadTime = Duration.zero;
  late final _midiDecoder = MidiDecoder(clock: () => _midiReadTime);
  late final _midiLearnDecoder = MidiDecoder(clock: () => _midiReadTime);
  late final _midiSignalDecoder = MidiDecoder(clock: () => _midiReadTime);
  late final _midiEngine = MidiMappingEngine(
    read: _readMidiValue,
    step: _midiStep,
    asksOn: _midiAsksOn,
  );
  StreamSubscription<MidiInputMessage>? _midiMessageSub;

  /// The capture lifetime of every device feeding controls, by device.
  Map<String, MidiInputSession> _midiCaptures = const {};
  int _midiIngressRevision = 0;
  int _midiSession = -1;
  int _nextMidiId = 1;
  Timer? _midiLearnTimer;
  Timer? _midiLevelTimer;

  final _externalFeedback = StreamController<ExternalFeedback>.broadcast();

  /// What each external control (a CTRL-jack pedal or a MIDI control) did,
  /// once it landed (SEG-116), for the top bar to say.
  ///
  /// A stream, not state: an expression pedal reports many times a second,
  /// and nothing on screen rebuilds from it except the message itself.
  // ignore: prefer_void_public_cubit_methods
  Stream<ExternalFeedback> get externalFeedback => _externalFeedback.stream;

  /// Reports [feedback] from work fired in [session], unless that rig is
  /// gone or the cubit is closing.
  void _reportExternal(ExternalFeedback feedback, int session) {
    if (_closing || isClosed || _looper.sessionRevision != session) return;
    if (feedback.isEmpty) return;
    _externalFeedback.add(feedback);
  }

  _ExternalFeedbackBatch _newExternalFeedbackBatch(int session) =>
      _ExternalFeedbackBatch((feedback) => _reportExternal(feedback, session));

  Map<MidiSource, MidiControlEvent> _midiLevels = {};

  /// What the edited device sent, newest first, published with the levels.
  List<MidiControlEvent> _midiIncoming = const [];
  Object? _midiRetryEligibility;
  Future<void> _midiWrites = Future<void>.value();
  int _midiIntentSequence = 0;
  final OwnedValueControl _owned = ownedValues;
  late Object _ownedLifetimes;
  late final StreamSubscription<OwnedValueChange> _ownedOrdinarySub;

  final _midiReleasedValues = <Object, double>{};
  final _midiHolderKeys = <(String, int, int), Object>{};
  final _midiTargets = <(String, int, int), Object>{};
  final _midiActions =
      <(String, int, int), ({ControlAction action, List<int> channels})>{};

  void _reportMidiError(Object error, StackTrace trace) =>
      addError(error, trace);

  void _publishMidi(ControlState next) {
    if (!isClosed) emit(next);
  }

  final _externalContacts = <PedalCtrlInput, bool>{};
  final _externalRetiring = <PedalCtrlInput>{};
  final _externalOn = <PedalCtrlInput, bool>{};
  Future<void> _pedalSetupWrites = Future<void>.value();
  final _externalGestures = <PedalCtrlInput, _HoldGesture>{};

  /// Each holder's current write. This map and the Controls write path's
  /// other state below are keyed by the holder key, the key a holder's holds
  /// go under in [_activationHolders] and [_parameterHolders]: for a jack
  /// switch, its [_externalTrigger].
  final _externalTokens = <Object, Object>{};
  final _externalActions = <PedalCtrlInput, Object>{};
  final _activationHolders =
      <FxBindingTarget, Map<Object, ({bool value, int order})>>{};
  final _parameterHolders =
      <ControlValueTarget, Map<Object, ({double value, int order})>>{};
  final _activationBase = <FxBindingTarget, bool>{};
  var _activationOrder = 0;
  Future<void> _externalTail = Future<void>.value();
  final _externalNumericReleases = <Object, Map<ControlValueTarget, double>>{};
  final _externalPowerReleases = <Object, Map<FxBindingTarget, bool>>{};
  Object? _externalReleaseEligibility;

  /// The shared value targets (Mixer and owned values) whose Held this
  /// holder's gesture applied and whose Released is still owed. A Released
  /// writes only these: a refused Held voids its whole gesture, and an
  /// ordinary edit after an accepted Held supersedes the owed Released.
  final _externalHeldTargets = <Object, Set<ControlValueTarget>>{};
  final _externalMixReleased = <Object, Map<ControlValueTarget, double>>{};
  final _externalHeldControls = <Object, ExternalControls>{};
  final _externalQueues = <Object, Future<void>>{};
  final _expressionRaw = <PedalCtrlJack, int>{};
  PedalCtrlJack? _externalCalibrating;
  int? _externalSession;
  late int _instrumentSession = _looper.sessionRevision;
  Object? _externalCalibrationOwner;

  /// Suspends the measured source synchronously. Capture remains read-only;
  /// leaving the editor never replays its last measured position.
  void beginExternalCalibration(PedalCtrlJack jack, {required Object owner}) {
    _externalCalibrationOwner = owner;
    _setExternalCalibrating(jack);
  }

  /// Ends only the editor lifetime that currently owns measurement.
  void endExternalCalibration(Object token) {
    if (!identical(_externalCalibrationOwner, token)) return;
    _externalCalibrationOwner = null;
    _setExternalCalibrating(null);
  }

  void _setExternalCalibrating(PedalCtrlJack? jack) {
    if (_externalCalibrating == jack) return;
    final old = _externalCalibrating;
    _externalCalibrating = jack;
    for (final input in PedalCtrlInput.values) {
      if (input.jack == old || input.jack == jack) _retireSwitch(input);
    }
  }

  MappingTrigger _externalTrigger(PedalCtrlInput input) => MappingTrigger(
    kind: ControllerSourceKind.consoleSwitch,
    id: input.jack.index + (input.contact == PedalCtrlContact.ring ? 2 : 0),
  );

  PedalCtrlInput? _externalInput(MappingTrigger trigger) {
    if (!trigger.kind.isConsoleCtrl || trigger.id < 0 || trigger.id > 3) {
      return null;
    }
    return PedalCtrlInput(
      trigger.id.isEven ? PedalCtrlJack.ctrl1 : PedalCtrlJack.ctrl2,
      trigger.id < 2 ? PedalCtrlContact.tip : PedalCtrlContact.ring,
    );
  }

  /// Retires a jack switch: what the jack alone keeps (its gesture, its
  /// action and its expression reading), then its Controls.
  void _retireSwitch(PedalCtrlInput input, {bool sessionChanged = false}) {
    _letGoHeld(input);
    if (!sessionChanged && !_externalRetiring.add(input)) return;
    _externalGestures.remove(input)?.cancel();
    _externalActions.remove(input);
    _expressionRaw.remove(input.jack);
    if (sessionChanged) _externalRetiring.remove(input);
    _retireExternal(_externalTrigger(input), sessionChanged: sessionChanged);
  }

  /// Retires the Controls [holder] wrote: what it holds is let go and its
  /// owed Released values are written, so nothing stays latched by it. A
  /// session change forgets them instead, as the new session has none.
  void _retireExternal(Object holder, {bool sessionChanged = false}) {
    final pending =
        _externalQueues.containsKey(holder) ||
        _activationHolders.values.any(
          (holders) => holders.containsKey(holder),
        ) ||
        _parameterHolders.values.any((holders) => holders.containsKey(holder));
    _externalTokens.remove(holder);
    final heldControls = _externalHeldControls.remove(holder);
    if (!sessionChanged && (pending || heldControls != null)) {
      // Resolve claims when this queued retirement executes: an already
      // admitted recipe may still be waiting for its exact acknowledgment.
      _queueExternalWrite(
        holder,
        const {},
        {
          for (final row in heldControls?.parameters ?? <ExternalParameter>[])
            if (row.condition == ExternalValueCondition.heldReleased)
              row.target: row.inactive,
        },
        token: Object(),
        session: _looper.sessionRevision,
        held: false,
        restoring: true,
        retiring: true,
      );
    }
    if (sessionChanged) {
      _externalNumericReleases.remove(holder);
      _externalMixReleased.remove(holder);
      _externalPowerReleases.remove(holder);
      _externalHeldTargets.remove(holder);
      for (final holders in _activationHolders.values) {
        holders.remove(holder);
      }
      for (final holders in _parameterHolders.values) {
        holders.remove(holder);
      }
    }
  }

  void _retireAllExternal({bool sessionChanged = false}) {
    for (final input in PedalCtrlInput.values) {
      _retireSwitch(input, sessionChanged: sessionChanged);
    }
  }

  void _onConsoleEvent(ControllerSourceEvent event) {
    if (_closing || isClosed) return;
    final session = _looper.sessionRevision;
    if (_externalSession != null && _externalSession != session) {
      _retireAllExternal(sessionChanged: true);
    }
    _externalSession = session;
    if (event case ControllerSourceUnavailable(:final trigger)) {
      final input = _externalInput(trigger);
      if (input != null) {
        _retireSwitch(input);
        _externalContacts.remove(input);
      }
      return;
    }
    if (_pedal.status != PedalLinkStatus.connected || _controlInputSuspended) {
      return;
    }
    final raw = event as RawControllerInput;
    final input = _externalInput(raw.trigger);
    if (input == null) return;
    _externalRetiring.remove(input);
    final holder = _externalTrigger(input);
    if (raw.kind == ControllerSourceKind.consoleExpression) {
      final before = _expressionRaw[input.jack];
      _expressionRaw[input.jack] = raw.value;
      if (_inputLocked() ||
          before == null ||
          before == raw.value ||
          state.pedalSetupUnavailable ||
          _externalCalibrating == input.jack) {
        return;
      }
      final jack = state.pedalSetup.external.forJack(input.jack);
      if (jack.type != ExternalJackType.expression) return;
      final position = jack.expression.calibration?.positionOf(raw.value);
      if (position == null) return;
      final values = <ControlValueTarget, double>{
        for (final mapping in jack.expression.mappings)
          mapping.target: mapping.valueAt(position),
      };
      final token = Object();
      final feedbackEvent = _newExternalFeedbackBatch(session);
      _externalTokens[holder] = token;
      _queueExternalWrite(
        holder,
        const {},
        {
          for (final entry in values.entries)
            entry.key: _bindingToChain(entry.key, entry.value),
        },
        token: token,
        session: session,
        reported: values,
        feedbackEvent: feedbackEvent,
      );
      feedbackEvent.finish();
      return;
    }
    final closed = raw.value != 0;
    final previous = _externalContacts[input];
    _externalContacts[input] = closed;
    if (previous == closed) return;
    if (_takeLocked() ||
        state.pedalSetupUnavailable ||
        _externalCalibrating == input.jack) {
      _retireSwitch(input);
      return;
    }
    final setup = state.pedalSetup.external.switchFor(input);
    if (setup == null) return;
    if (setup.hardware == ExternalSwitchHardware.latching) {
      // Establish the first physical state without replaying a held latch.
      if (previous == null) return;
      // Open is this hardware's release, so a While held action ends there.
      final released = !closed && soundsWhileHeld(setup.change);
      if (released) _letGoHeld(input);
      _fireExternal(input, setup, released ? null : setup.change, on: closed);
      return;
    }
    if (closed) {
      _externalTokens.putIfAbsent(holder, Object.new);
      _externalHeldControls[holder] = setup.controls;
      final feedbackEvent = _newExternalFeedbackBatch(session);
      _queueExternalControls(
        holder,
        setup.controls,
        held: true,
        feedbackEvent: feedbackEvent,
      );
      if (setup.gestures.hold == null) {
        _fireExternal(
          input,
          setup,
          setup.gestures.press,
          feedbackEvent: feedbackEvent,
        );
      } else {
        _armGesture(
          _externalGestures.putIfAbsent(input, _HoldGesture.new),
          cue: null,
          onHold: () {
            final live = state.pedalSetup.external.switchFor(input);
            if (live == null) {
              feedbackEvent.finish();
              return false;
            }
            _fireExternal(
              input,
              live,
              live.gestures.hold,
              toggle: false,
              feedbackEvent: feedbackEvent,
            );
            return true;
          },
          onTap: () {
            final live = state.pedalSetup.external.switchFor(input);
            if (live != null) {
              _fireExternal(
                input,
                live,
                live.gestures.press,
                feedbackEvent: feedbackEvent,
              );
            } else {
              feedbackEvent.finish();
            }
          },
        );
      }
    } else {
      _externalGestures[input]?.release();
      // After the gesture: its release may have run the press.
      _letGoHeld(input);
      final held = _externalHeldControls.remove(holder);
      if (held != null) {
        _queueExternalControls(holder, held, held: false, restoring: true);
      }
    }
  }

  void _fireExternal(
    PedalCtrlInput input,
    ExternalSwitchSetup setup,
    ControlAction? action, {
    bool? on,
    bool toggle = true,
    _ExternalFeedbackBatch? feedbackEvent,
  }) {
    final session = _looper.sessionRevision;
    final event = feedbackEvent ?? _newExternalFeedbackBatch(session);
    if (_takeLocked() || state.pedalSetupUnavailable) {
      event.finish();
      return;
    }
    final token = Object();
    final holder = _externalTrigger(input);
    _externalActions[input] = token;
    _externalTokens.putIfAbsent(holder, Object.new);
    final channels = action == null
        ? const <int>[]
        : List<int>.unmodifiable(_channelsForAction(action));
    final result = action == null
        ? true
        : _runAction(action, channels, control: input);
    void finish({required bool accepted}) {
      if (!accepted ||
          _closing ||
          isClosed ||
          _looper.sessionRevision != session ||
          !identical(_externalActions[input], token) ||
          state.pedalSetup.external.switchFor(input) != setup) {
        return;
      }
      if (action != null) event.addAction(action, channels);
      if (!toggle && on == null) return;
      _queueExternalControls(
        holder,
        setup.controls,
        on: on ?? false,
        toggleLogical: on == null,
        actionAccepted: action != null,
        feedbackEvent: event,
      );
    }

    if (result is Future<bool>) {
      unawaited(
        result
            .then((accepted) => finish(accepted: accepted), onError: addError)
            .whenComplete(event.finish),
      );
    } else {
      try {
        finish(accepted: result);
      } finally {
        event.finish();
      }
    }
  }

  /// Queues the writes [controls] make for [holder]: the Held and Released
  /// rows when [held] is set, the On/Off rows when [on] is.
  void _queueExternalControls(
    Object holder,
    ExternalControls controls, {
    bool? on,
    bool? held,
    bool restoring = false,
    bool toggleLogical = false,
    bool actionAccepted = false,
    _ExternalFeedbackBatch? feedbackEvent,
  }) {
    final session = _looper.sessionRevision;
    final event = feedbackEvent ?? _newExternalFeedbackBatch(session);
    final activations = <FxBindingTarget, bool>{};
    final parameters = <ControlValueTarget, double>{};
    final values = <ControlValueTarget, double>{};
    for (final row in controls.activations) {
      final value = switch (row.condition) {
        ExternalCondition.on => on,
        ExternalCondition.off => on == null ? null : !on,
        ExternalCondition.held => held,
        ExternalCondition.released => held == null ? null : !held,
      };
      if (value != null) activations[row.target] = value;
    }
    for (final row in controls.parameters) {
      final value = row.condition == ExternalValueCondition.onOff ? on : held;
      if (value != null) {
        values[row.target] = value ? row.active : row.inactive;
        parameters[row.target] = _bindingToChain(
          row.target,
          values[row.target]!,
        );
      }
    }
    final token = _externalTokens[holder] ?? Object();
    _queueExternalWrite(
      holder,
      activations,
      parameters,
      token: token,
      session: session,
      held: held,
      restoring: restoring,
      requestedReleased: {
        if (held == true)
          for (final row in controls.parameters)
            if (_isSharedValue(row.target))
              if (row.condition == ExternalValueCondition.heldReleased)
                row.target: row.inactive,
      },
      logicalControls: on == null ? null : controls,
      logicalOn: on,
      toggleLogical: toggleLogical,
      actionAccepted: actionAccepted,
      reported: values,
      feedbackEvent: event,
    );
    if (feedbackEvent == null) event.finish();
  }

  /// Whether [input]'s switch is on, which its next press flips. One whose
  /// only control is a chain held off for room reads on or off as that chain
  /// reads off, whatever it was left at, so a press asks for on.
  bool _externalIsOn(PedalCtrlInput input) {
    final controls = state.pedalSetup.external.switchFor(input)?.controls;
    if (controls
        case ExternalControls(
          activations: [
            ExternalActivation(:final FxChainTarget target, :final condition),
          ],
          parameters: [],
        )
        when !condition.readsContact && _looper.bindingHeld(target)) {
      return condition == ExternalCondition.off;
    }
    return _externalOn[input] ??
        state.pedalSetup.external.logicalOn[input] ??
        false;
  }

  /// Queues [holder]'s writes behind every earlier Controls write. For a
  /// jack switch it also keeps the switch's stored on/off
  /// ([logicalControls]), and calibrating the jack cancels the write.
  void _queueExternalWrite(
    Object holder,
    Map<FxBindingTarget, bool> requested,
    Map<ControlValueTarget, double> requestedParameters, {
    required Object token,
    required int session,
    bool? held,
    bool restoring = false,
    bool retiring = false,
    Map<ControlValueTarget, double> requestedReleased = const {},
    ExternalControls? logicalControls,
    bool? logicalOn,
    bool toggleLogical = false,
    bool actionAccepted = false,
    Map<ControlValueTarget, double>? reported,
    _ExternalFeedbackBatch? feedbackEvent,
  }) {
    final feedbackPowers = <FxBindingTarget, bool>{};
    final feedbackValues = <ControlValueTarget, double>{};
    feedbackEvent?.beginWrite();
    final input = holder is MappingTrigger ? _externalInput(holder) : null;
    final origins = _controlOrigins({
      ...requestedParameters.keys,
      for (final entry in _parameterHolders.entries)
        if (entry.value.containsKey(holder)) entry.key,
    });
    final before = _externalTail;
    late final Future<void> next;
    next = before
        .then((_) async {
          if (!restoring && held != false && _inputLocked()) return;
          bool cancelled() =>
              (_closing && !restoring) ||
              isClosed ||
              _looper.sessionRevision != session ||
              (!restoring &&
                  (!identical(_externalTokens[holder], token) ||
                      (input != null && _externalCalibrating == input.jack)));
          if (cancelled()) return;
          final activations = Map<FxBindingTarget, bool>.of(requested);
          final parameters = Map<ControlValueTarget, double>.of(
            requestedParameters,
          );
          final logical = logicalControls;
          final nextOn = logical == null || input == null
              ? null
              : toggleLogical
              ? !_externalIsOn(input)
              : logicalOn;
          // What the foot set, normalized as its editor shows it (SEG-116).
          final shown = reported == null
              ? null
              : Map<ControlValueTarget, double>.of(reported);
          final landed = <Object>{};
          if (logical != null && nextOn != null) {
            for (final row in logical.activations) {
              if (!row.condition.readsContact) {
                activations[row.target] = row.condition == ExternalCondition.on
                    ? nextOn
                    : !nextOn;
              }
            }
            for (final row in logical.parameters) {
              if (row.condition == ExternalValueCondition.onOff) {
                final value = nextOn ? row.active : row.inactive;
                parameters[row.target] = _bindingToChain(row.target, value);
                shown?[row.target] = value;
              }
            }
          }
          // A tied parameter goes with the one that sets it, unless the
          // gesture names it too.
          for (final entry in parameters.entries.toList()) {
            if (entry.key case final FxParamTarget target) {
              if (_looper.fxTiedTarget(target) case final tied?) {
                parameters.putIfAbsent(tied, () => entry.value);
              }
            }
          }
          var applied = actionAccepted;
          if (held == false) {
            // A gesture's Released writes a shared value only when its Held
            // applied it. Retirement's own cleanup of what this holder
            // holds is added below and is never filtered.
            parameters.removeWhere(
              (target, _) =>
                  _isSharedValue(target) &&
                  !(_externalHeldTargets[holder]?.contains(target) ?? false),
            );
            for (final entry
                in (_externalNumericReleases[holder] ?? {}).entries) {
              parameters.putIfAbsent(entry.key, () => entry.value);
            }
            for (final entry
                in (_externalPowerReleases[holder] ?? {}).entries) {
              activations.putIfAbsent(entry.key, () => entry.value);
            }
          }
          if (retiring) {
            for (final entry in _activationHolders.entries) {
              if (entry.value.containsKey(holder)) {
                activations[entry.key] = false;
              }
            }
            // A parameter nothing else holds keeps its setting, and the one
            // tied to it stays with it.
            for (final target
                in _parameterHolders.keys.whereType<FxParamTarget>().toList()) {
              if (!_parameterHolders[target]!.containsKey(holder) ||
                  parameters.containsKey(target) ||
                  _survivingParameter(target, excluding: holder) != null) {
                continue;
              }
              final tied = _looper.fxTiedTarget(target);
              if (tied != null && !parameters.containsKey(tied)) {
                _parameterHolders[tied]?.remove(holder);
              }
            }
            for (final entry in _parameterHolders.entries) {
              if (!entry.value.containsKey(holder)) continue;
              final survivor = _survivingParameter(
                entry.key,
                excluding: holder,
              );
              if (survivor != null && !parameters.containsKey(entry.key)) {
                final now = _readControlValue(entry.key);
                parameters[entry.key] = now == null
                    ? survivor
                    : _bindingToChain(entry.key, now);
              } else if (survivor == null &&
                  !parameters.containsKey(entry.key)) {
                entry.value.remove(holder);
              }
            }
          }
          if (held == false) {
            (_externalNumericReleases[holder] ??= {}).addAll(parameters);
            (_externalPowerReleases[holder] ??= {}).addAll(activations);
          }
          final literalActivations = Map<FxBindingTarget, bool>.of(activations);
          final literalParameters = Map<ControlValueTarget, double>.of(
            parameters,
          );
          void resolveSurvivors() {
            if (held != false) return;
            for (final entry in literalActivations.entries) {
              activations[entry.key] =
                  (!retiring && entry.value) ||
                  (_survivingActivation(entry.key, excluding: holder) ??
                      entry.value);
            }
            for (final entry in literalParameters.entries) {
              parameters[entry.key] =
                  _survivingParameter(entry.key, excluding: holder) ??
                  entry.value;
            }
          }

          resolveSurvivors();
          parameters.removeWhere(
            (target, _) =>
                !_controlValueResolves(target, cleanup: held == false) ||
                !_originCurrent(target, origins) ||
                (target is FxParamTarget &&
                    _looper.chainRests(target.address) &&
                    !(held == false &&
                        (_parameterHolders[target]?.containsKey(holder) ??
                            false))),
          );
          // A chain at rest takes only the end of what was held on it.
          activations.removeWhere(
            (target, _) =>
                !_live.bindingResolves(target) ||
                (_looper.chainRests(target.address) &&
                    !(held == false &&
                        (_activationHolders[target]?.containsKey(holder) ??
                            false))),
          );
          final fx = <FxParamTarget, double>{
            for (final e in parameters.entries)
              if (e.key is FxParamTarget && _controlValueResolves(e.key))
                e.key as FxParamTarget: e.value,
          };
          final owners = <FxAddress>{
            ...activations.keys.map((t) => t.address),
            ...fx.keys.map((t) => t.address),
          };
          final priorValues = {
            for (final target in activations.keys)
              target: _looper.bindingEnabled(target),
          };
          // A Held that landed owes its Released even when the gesture was
          // cancelled (retired) while the write was in flight.
          void heldApplied(ControlValueTarget target) {
            if (held != true || !_originCurrent(target, origins)) return;
            (_externalHeldTargets[holder] ??= {}).add(target);
            // The authored Released outranks an older ordinary value.
            _retireMixBaseline(target);
          }

          void recordParameter(ControlValueTarget target) {
            if (!_originCurrent(target, origins)) return;
            if (held == false) {
              _externalMixReleased[holder]?.remove(target);
              _parameterHolders[target]?.remove(holder);
              _externalNumericReleases[holder]?.remove(target);
              _externalHeldTargets[holder]?.remove(target);
            } else {
              if (_isSharedValue(target)) {
                _retireMixBaseline(target);
                _externalMixReleased[holder]?.remove(target);
                if (requestedReleased[target] case final low?) {
                  (_externalMixReleased[holder] ??= {})[target] = low;
                }
              }
              // Only accepted work supersedes an older same-target cleanup.
              // Later queued releases register when their FIFO work executes.
              _externalNumericReleases[holder]?.remove(target);
              (_parameterHolders[target] ??= {})[holder] = (
                value: parameters[target]!,
                order: ++_activationOrder,
              );
            }
            _syncMidiDurableFx();
          }

          void recordAdmission(Set<FxAddress> admitted) {
            if (held != false) {
              for (final target in fx.keys) {
                if (admitted.contains(target.address)) recordParameter(target);
              }
            }
            for (final target in activations.keys) {
              if (!admitted.contains(target.address)) continue;
              if (held != false ||
                  (!retiring && literalActivations[target] == true)) {
                _externalPowerReleases[holder]?.remove(target);
                final prior = priorValues[target];
                if (prior != null) {
                  _activationBase.putIfAbsent(target, () => prior);
                }
                (_activationHolders[target] ??= {})[holder] = (
                  value: activations[target]!,
                  order: ++_activationOrder,
                );
              }
            }
            _syncMidiDurableFx();
          }

          var accepted = _looper.writeExternalFx(
            activations: activations,
            parameters: fx,
          );
          recordAdmission(accepted);
          if (!accepted.containsAll(owners) && !cancelled()) {
            if (held == false && !_looper.mixSettingsSettled) {
              await _looper.settleMixSettings();
            }
            await _looper.settleFxRecipes(
              waitForCallback: true,
              cancelled: cancelled,
            );
            if (cancelled()) return;
            resolveSurvivors();
            for (final target in fx.keys) {
              fx[target] = parameters[target]!;
            }
            final retry = _looper.writeExternalFx(
              activations: {
                for (final e in activations.entries)
                  if (!accepted.contains(e.key.address)) e.key: e.value,
              },
              parameters: {
                for (final e in fx.entries)
                  if (!accepted.contains(e.key.address)) e.key: e.value,
              },
            );
            recordAdmission(retry);
            accepted = {...accepted, ...retry};
          }
          if (toggleLogical) _reportNoRoom(activations);
          if (accepted.isNotEmpty) {
            final settled = await _looper.settleFxRecipes(
              waitForCallback: true,
              cancelled: cancelled,
            );
            if (!settled.isOk || cancelled()) return;
            if (held == false) {
              for (final target in fx.keys) {
                if (accepted.contains(target.address)) recordParameter(target);
              }
              for (final target in activations.keys) {
                if (!accepted.contains(target.address)) continue;
                final holders = _activationHolders[target] ??= {};
                if (retiring || literalActivations[target] != true) {
                  holders.remove(holder);
                }
                if (holders.isEmpty) _activationBase.remove(target);
                _externalPowerReleases[holder]?.remove(target);
              }
            }
            _syncMidiDurableFx();
            applied = true;
            landed.addAll([
              for (final target in activations.keys)
                if (accepted.contains(target.address)) target,
              for (final target in fx.keys)
                if (accepted.contains(target.address)) target,
            ]);
            if (nextOn != null && input != null) _externalOn[input] = nextOn;
            for (final address in accepted) {
              if (cancelled()) return;
              await saveFxOwner(
                settings: _settings,
                projection: _fxPersistence,
                address: address,
              );
            }
          }
          if (cancelled()) return;
          final mixValues = <MixValueTarget, double>{
            for (final entry in parameters.entries)
              if (entry.key case final MixValueTarget target)
                if (_originCurrent(target, origins)) target: entry.value,
          };
          if (mixValues.isNotEmpty) {
            Map<MixValueTarget, double> released() => {
              if (held == true)
                for (final target in mixValues.keys)
                  target: ?requestedReleased[target],
              if (held == false)
                for (final target in mixValues.keys)
                  target: ?_survivingMidiReleased(target, excluding: holder),
            };
            var outcome = await _mixSettings.setControllerValues(
              mixValues,
              releasedValues: released(),
            );
            if (!outcome.isOk && held == false && !cancelled()) {
              await _mixSettings.runExclusive(() async {});
              if (cancelled()) return;
              resolveSurvivors();
              outcome = await _mixSettings.setControllerValues({
                for (final target in mixValues.keys)
                  target: parameters[target]!,
              }, releasedValues: released());
            }
            if (outcome.isOk) mixValues.keys.forEach(heldApplied);
            if (outcome.isOk && !cancelled()) {
              applied = true;
              landed.addAll(mixValues.keys);
              mixValues.keys.forEach(recordParameter);
            }
          }
          if (cancelled()) return;
          for (final entry in parameters.entries) {
            if (entry.key case final OwnedValueTarget target) {
              final origin = origins.owned[target];
              if (origin == null) continue;
              final released = held == true
                  ? requestedReleased[target]
                  : held == false
                  ? _survivingMidiReleased(target, excluding: holder)
                  : null;
              final accepted = await _owned.writeController(
                target,
                entry.value,
                origin: origin,
                released: released,
              );
              if (accepted) heldApplied(target);
              if (cancelled()) return;
              if (accepted) {
                applied = true;
                landed.add(target);
                recordParameter(target);
              }
            }
            switch (entry.key) {
              case FxParamTarget() || MixValueTarget() || OwnedValueTarget():
                break;
              case MasterGainTarget():
                if (_looper.setMasterGain(entry.value).isOk) {
                  _masterGain = entry.value;
                  applied = true;
                  landed.add(entry.key);
                  recordParameter(entry.key);
                }
            }
            if (cancelled()) return;
          }
          if (shown != null && !retiring) {
            // Only what landed, and a value only as it was written: a
            // Released that another holder outranks says nothing.
            feedbackPowers.addAll({
              for (final entry in activations.entries)
                if (landed.contains(entry.key)) entry.key: entry.value,
            });
            feedbackValues.addAll({
              for (final entry in shown.entries)
                if (landed.contains(entry.key) &&
                    parameters[entry.key] ==
                        _bindingToChain(entry.key, entry.value))
                  entry.key: entry.value,
            });
          }
          if (applied && nextOn != null && input != null && !cancelled()) {
            _externalOn[input] = nextOn;
            try {
              await _enqueuePedalSetup(
                () => _withLiveLogicalIntent(state.pedalSetup),
              );
            } on Object catch (error, trace) {
              if (!_closing && !isClosed) {
                emit(state.copyWith(pedalSetupRuntimeUnsaved: true));
                addError(error, trace);
              }
            }
          }
          if (_externalNumericReleases.values.any((v) => v.isNotEmpty) ||
              _externalPowerReleases.values.any((v) => v.isNotEmpty)) {
            _externalReleaseEligibility = _releaseEligibility;
          }
          _syncMidiDurableFx();
          _pushProjected();
        })
        .catchError((Object error, StackTrace trace) {
          if (logicalControls != null && !_closing && !isClosed) {
            emit(state.copyWith(pedalSetupRuntimeUnsaved: true));
          }
          addError(error, trace);
        })
        .whenComplete(() {
          if (identical(_externalQueues[holder], next)) {
            final _ = _externalQueues.remove(holder);
          }
        });
    _externalQueues[holder] = next;
    _externalTail = next.whenComplete(() {
      feedbackEvent?.finishWrite(
        powers: feedbackPowers,
        values: feedbackValues,
      );
    });
  }

  Object get _releaseEligibility => (
    _looper.sessionRevision,
    _looper.mixGeneration,
    _looper.mixSettingsSettled,
    _looper.fxRecipesSettled,
    _owned.eligibilityKey,
    _looper.mixSettingsSnapshot,
  );

  void _retryExternalReleases() {
    if (_externalNumericReleases.values.every((v) => v.isEmpty) &&
        _externalPowerReleases.values.every((v) => v.isEmpty)) {
      return;
    }
    final eligibility = _releaseEligibility;
    if (eligibility == _externalReleaseEligibility) return;
    _externalReleaseEligibility = eligibility;
    if (!_looper.mixSettingsSettled || !_looper.fxRecipesSettled) return;
    // The jack switches go first, in their own order.
    final holders = {
      for (final input in PedalCtrlInput.values) _externalTrigger(input),
      ..._externalNumericReleases.keys,
      ..._externalPowerReleases.keys,
    };
    for (final holder in holders) {
      if (_externalQueues.containsKey(holder)) continue;
      final parameters = _externalNumericReleases[holder] ?? {};
      final powers = _externalPowerReleases[holder] ?? {};
      if (parameters.isEmpty && powers.isEmpty) continue;
      _queueExternalWrite(
        holder,
        Map.of(powers),
        Map.of(parameters),
        token: Object(),
        session: _looper.sessionRevision,
        held: false,
        restoring: true,
      );
    }
  }

  bool? _survivingActivation(FxBindingTarget target, {Object? excluding}) {
    ({bool value, int order})? latest;
    for (final entry in (_activationHolders[target] ?? {}).entries) {
      if (entry.key == excluding) continue;
      if (latest == null || entry.value.order > latest.order) {
        latest = entry.value;
      }
    }
    return latest?.value;
  }

  double? _survivingParameter(ControlValueTarget target, {Object? excluding}) {
    ({double value, int order})? latest;
    for (final entry in (_parameterHolders[target] ?? {}).entries) {
      if (entry.key == excluding) continue;
      if (latest == null || entry.value.order > latest.order) {
        latest = entry.value;
      }
    }
    return latest?.value;
  }

  static bool _neverLocked() => false;

  final LooperRepository _looper = looper;

  /// The rig as it is at each write, so a sweep reads back what it wrote.
  late final _live = LooperRigReads(_looper);
  final SettingsRepository _settings = settings;
  final PerformanceRepository _performance = performance;
  bool _haltInputSuspended = false;
  bool _inputRetired = false;
  bool get _controlInputSuspended {
    if (!_takeLocked()) _haltInputSuspended = false;
    return _haltInputSuspended;
  }

  late final StreamSubscription<LooperState> _looperSub;
  late final List<StreamSubscription<void>> _rigSubs;

  /// What the last LooperState that re-read the rig said about it.
  _RigInputs? _rigInputs;
  late final StreamSubscription<PedalEvent> _eventsSub;
  late final StreamSubscription<PedalLinkStatus> _statusSub;
  late final StreamSubscription<PerformanceCaptureStatus> _perfStatusSub;

  StreamSubscription<ControllerDispatchEvent>? _bindingSub;
  StreamSubscription<MidiConnection>? _midiSub;

  // Encoder accumulator, kept in step with accepted controller writes.
  // The repository separately retains desired master gain across restarts.
  static const double _encoderStep = 1 / 64;
  double _masterGain = 1;

  // One threshold for Undo, Mode, Record/Play, track holds, Stop restore and
  // assigned FX holds. Read at press time. A Clear track hold waits
  // [clearTrackPause] longer (#1652).
  Duration get _longPress => state.holdThreshold;
  Object _surfaceVisit = Object();
  (int, int)? _footMixerSource;
  // Whether an encoder turn of the A4 reference is being stored.
  bool _tunerTurning = false;

  final FootFadeActions _footFadeActions = FootFadeActions(
    repository: looper,
    settings: fadeSettings,
  );
  final FootReverseActions _footReverseActions = FootReverseActions(
    repository: looper,
  );
  final FootSpeedActions _footSpeedActions = FootSpeedActions(
    repository: looper,
  );
  final FootTransposeActions _footTransposeActions = FootTransposeActions(
    repository: looper,
  );
  final FootQuantizeActions _footQuantizeActions = FootQuantizeActions(
    repository: looper,
    settings: loopQuantize,
  );

  /// The Tempo mode's steps, so quick ones add up.
  final _tempoSteps = TempoSteps();

  /// The Tempo foot mode's quick presses on Hear click and Count-in.
  final _clickSteps = PendingStep<ClickMode>();
  final _countInSteps = PendingStep<int>();

  /// The Bounce being made from its face.
  BounceRun? _bounceRun;
  bool _bounceRecovering = false;
  int? _bounceSession;

  final FootPeelActions _footPeelActions = FootPeelActions(repository: looper);

  late final FootTunerActions _footTunerActions = FootTunerActions(
    repository: _looper,
    settings: _tunerSettings,
  );
  late final StreamSubscription<TunerPreferences> _tunerSub;
  StreamSubscription<Object?>? _backingSub;
  StreamSubscription<TempoState>? _tempoSub;

  // The player's failure count last told on the stage.
  int _toldBackingFailures = 0;

  // The file last seen selected in the backing player.
  String? _backingSelected;

  // What the tuner was last armed with, so a re-projection only re-arms on a
  // real change. Null while the mode is down.
  ({int source, Set<int> muted})? _tunerArmed;
  final FootLengthActions _footLengthActions = FootLengthActions(
    repository: looper,
  );
  int _footFadeSession = 0;
  int _footTransposeSession = 0;
  int _footQuantizeSession = 0;
  // The tracks that recorded their first take at the last look, in Quantize.
  Set<int> _quantizeRecording = const {};
  late final _footMixerActions = FootMixerActions(
    repository: _looper,
    settings: _settings,
    mix: _mixSettings,
    persistence: _fxPersistence,
  );

  final _physicalContact = Object();
  final _pressedButtons = <PedalButton, Object>{};

  /// Who the floor's presses go to while Custom setup is open.
  ({Object owner, void Function(PedalButton button) onPick})? _floorPick;

  /// The pedal whose light blinks while it is picked, and whether the blink
  /// is in its lit half.
  PedalButton? _floorPicked;
  bool _floorPickLit = false;
  Timer? _floorPickBlink;

  /// How long each half of a picked pedal's blink lasts.
  static const Duration floorPickBlinkTime = Duration(milliseconds: 400);

  /// Hands every press on the floor to [onPick] instead of running it, until
  /// [endFloorPick] with the same [owner]. A pedal held now is let go first.
  void beginFloorPick({
    required Object owner,
    required void Function(PedalButton button) onPick,
  }) {
    if (isClosed) return;
    _floorPick = (owner: owner, onPick: onPick);
    _pressedButtons.clear();
    PedalButton.values.forEach(_letGoButton);
    _invalidateGestures();
  }

  /// Blinks [button]'s light as the pedal picked; null blinks none.
  void showFloorPick(PedalButton? button) {
    if (isClosed || _floorPick == null || button == _floorPicked) return;
    _floorPickBlink?.cancel();
    _floorPicked = button;
    _floorPickLit = true;
    _floorPickBlink = button == null
        ? null
        : Timer.periodic(floorPickBlinkTime, (_) {
            _floorPickLit = !_floorPickLit;
            _pushProjected();
          });
    _pushProjected();
  }

  /// Gives the floor back to the looper, when [owner] still holds it.
  void endFloorPick(Object owner) {
    if (!identical(_floorPick?.owner, owner)) return;
    _floorPick = null;
    _floorPicked = null;
    _floorPickBlink?.cancel();
    _floorPickBlink = null;
    if (!_closing && !isClosed) _pushProjected();
  }

  final _bindingGestures = <PedalButton, _HoldGesture>{};

  // Undo: tap = undo, long-press = redo. The target channel is LATCHED at
  // press time (captured by the callbacks) — an on-screen click mid-hold must
  // not retarget the action the foot already committed to.
  final _undoGesture = _HoldGesture();

  // MODE uses the configured Press/Hold pair.
  final _modeGesture = _HoldGesture();
  // Until Custom transport dispatch lands, Bank retains the working
  // alternate performance-recording Hold beside its page-switch tap.
  final _bankGesture = _HoldGesture();
  final _recordHoldGesture = _HoldGesture();
  final _trackHoldGestures = <PedalButton, _HoldGesture>{};

  // Record or Mute, whichever the player was in last: where Custom leaves to
  // (SEG-148).
  InteractionMode _tracksMode = InteractionMode.record;

  // Record, Mute or Custom, whichever the player was in last: where the foot
  // modes leave to, however many of them were opened in between (SEG-292).
  InteractionMode _footReturn = InteractionMode.record;

  // The tracks left out of the resume set of a stopped Mute the player left,
  // for the way back and for [resumeAll]. Null once the rig runs again, after
  // Record, and when no track was left on. Those left out, not those left on:
  // a take that comes or comes back since is one to hear.
  Set<int>? _mutedLeftOut;

  /// The resume set of that Mute as the tracks are now.
  Set<int> get _mutedResume => switch (_mutedLeftOut) {
    null => const {},
    final leftOut => _oneSection({
      for (final track in _tracks)
        if (_playable(track) && !leftOut.contains(track.channel)) track.channel,
    }),
  };

  // FX alone returns to the mode that entered it, another foot mode
  // included. Every entry through setMode updates this latch.
  InteractionMode _fxReturn = InteractionMode.record;

  // Whether Custom, FX or Sessions was entered from Record, directly or
  // through one another (SEG-125); false in every other mode.
  // [_fxReturn] cannot say: a new pedal setup resets it.
  bool _reachedFromRecord = false;

  // The same for the Custom that [_footReturn] names, kept while foot modes
  // are open over it, however many; false while it names Record or Mute.
  bool _customFromRecord = false;

  // The face's last projection and what it was made from: the LED frame
  // asks for it on every push, and ordering the catalogue is not free.
  /// The pending Hold to open on the Sessions face, and the ticker that
  /// pushes its fill (#1921).
  _OpenFill? _openFill;
  Timer? _openFillTicker;

  /// How often the fill's frame goes out. A `STATE` frame takes about 5 ms
  /// on the link, and the board blends the leading LED, so 30 ms is smooth.
  static const _openFillInterval = Duration(milliseconds: 30);

  FootSessionsProjection? _sessionsProjected;
  (FootSessionCatalogue, FootSessionsSelection)? _sessionsProjectedFrom;

  // Whether this install has been told that FX mode's Stop no longer sweeps
  // the track chains (#1229). Loaded with the setup; until then a first FX
  // entry cannot know, and says nothing.
  bool _fxStopNoticeShown = true;

  // Whether [_fxStopNoticeShown] is already stored. A fresh install decides
  // at boot that it is told, and stores that just before the default pedal
  // setup (#1908), which would otherwise make a later boot read it as an
  // upgrade. An upgraded install stores it at its first FX entry.
  bool _fxStopNoticeStored = true;

  // Stop's own press/hold gesture on the performance surfaces that give it a
  // hold.
  final _stopGesture = _HoldGesture();

  // The remap (part 6b) lives in ControlState — it is stored user intent, and
  // the surfaces that render it rebuild on emit. What stays here is only the
  // mid-gesture restore VALUES: the enabled state each held press captured,
  // which no surface renders and which must not survive a hot restart.
  //
  // Keyed by [PedalBindingKey] rather than by target, so two bindings on one
  // target each restore what THEY captured (last writer wins, per
  // [PedalBinding]'s doc). A button can only be held once, so the key is
  // unique for the lifetime of a press. Kept in lockstep with
  // `state.heldMomentary`, which is the same key set.
  final _heldRestore =
      <
        PedalBindingKey,
        ({FxBindingTarget target, bool prior, int session, Object holder})
      >{};
  final _bindingDecisions = <Object, Future<void>>{};
  final _pendingRestore = <PedalBindingKey>{};
  Future<void>? _restoreWait;
  bool _closing = false;

  // Whether the Clear footswitch is currently held down. Lights the Clear
  // LED (the `clearFadeActive` frame bit) for as long as it is pressed.
  bool _clearHeld = false;

  // The pending holds that clear (#1534), oldest first: the newest one's
  // pill fills. The ticker streams its progress to the board; a fired hold
  // sends 255 once, and the board flashes that pill on its own clock.
  final _clearFills = <PedalButton, _ClearFill>{};
  Timer? _clearFillTicker;

  // How long a Clear track hold waits before its fill starts (#1652), so a
  // press shows only the track's selection. The fill then runs the whole
  // long-press threshold, and the hold fires at this plus the threshold.
  static const clearTrackPause = Duration(milliseconds: 350);

  // The clear holds still inside their pause, which start their fill when
  // the timer runs out and are dropped when the hold settles first.
  final _clearPauses = <PedalButton, Timer>{};

  // Mirrors `PerformanceRepository.captureStatus` so the pedal frame can
  // render the armed LED without re-deriving it from the raw status stream on
  // every projection. Independent of `ControlState` (nothing routes through
  // stored intent), so a status change re-projects directly rather than
  // through `emit`.
  bool _performanceArmed = false;

  // Latest looper snapshot.
  LooperState? _looperState;

  Future<void>? _loadFuture;

  List<Track> get _tracks => _l.tracks;

  /// The looper truth every intent method reads: the last POLLED snapshot —
  /// the SAME one the frame projection and the invariant spec are defined
  /// over. `LooperRepository.state` is a live engine read; deciding intent
  /// from it while projecting from the polled copy let the two skew inside
  /// one emit whenever an engine change landed between polls (e.g. a record
  /// starting right before a mode toggle), tripping the projection-time
  /// invariant assert. Live read only before the first poll arrives.
  LooperState get _l => _looperState ?? _looper.state;

  Track? _trackAt(int channel) =>
      channel >= 0 && channel < _tracks.length ? _tracks[channel] : null;

  /// A track that exists and holds (or is finishing) a loop.
  bool _playable(Track? track) =>
      track != null && (track.hasContent || track.isCapturing);

  /// Content tracks whose playhead runs (playing or overdubbing), or will from
  /// the loop's next top (SEG-201), mute-ignored — what a park must freeze,
  /// and what it resumes.
  Set<int> _running([List<Track>? tracks]) => {
    for (final t in tracks ?? _tracks)
      if (t.hasContent && (t.isRunning || t.waitsToStart)) t.channel,
  };

  /// Restores the pedal setup, the global bindings and the undo long-press
  /// threshold, and enters Record: the console always starts there.
  ///
  /// An install whose retired boot default was Mute is marked once in
  /// [ControlState.retiredBootMode], so the change is not silent.
  Future<void> load() => _loadFuture ??= _restore();

  Future<void> _restore() async {
    var fxStopNoticeShown = await _settings.loadFxStopChangeNoticeShown();
    final holdTime = await _settings.loadPedalHoldTime();
    final encodedBindings = await _settings.loadPedalBindings();
    final storedBindings = PedalBindingSet.decode(encodedBindings ?? '');
    // Mute was the only mode a stored default ever booted into besides
    // Record: anything else was coerced to Record already, so only a Mute
    // install has a behaviour change to be told about.
    final retired = await _settings.takeRetiredDefaultInteractionMode();
    final retiredBootMode = retired == InteractionMode.mute.token
        ? InteractionMode.mute
        : null;
    var setup = state.pedalSetup;
    var setupUnavailable = false;
    final encodedSetup = await _settings.loadPedalSetup();
    // An install with no stored pedal setup, bindings or boot default has
    // never been set up, so it never had the old FX-mode Stop: nothing to
    // tell it (#1229 review L1).
    _fxStopNoticeStored = fxStopNoticeShown;
    if (!fxStopNoticeShown &&
        encodedSetup == null &&
        encodedBindings == null &&
        retired == null) {
      fxStopNoticeShown = true;
    }
    _fxStopNoticeShown = fxStopNoticeShown;
    var setupUncertain = false;
    if (encodedSetup == null) {
      // A console that never saved a setup starts with the default Custom
      // map and stores it at once (#1908), so a later build with another
      // default does not change the map this console already plays.
      setup = PedalSetup.fresh;
      // First, so a later boot cannot read the stored setup as an upgrade.
      _storeFxStopNotice();
      try {
        await _settings.savePedalSetup(setup.encode());
      } on PedalSetupSaveException catch (error, stackTrace) {
        // The default is live either way. With nothing stored, the next
        // boot stores it.
        setupUncertain = !error.checkpointRestored;
        addError(error, stackTrace);
      }
    } else {
      try {
        // A stored setup is taken as it is, an empty map included.
        setup = PedalSetup.decode(encodedSetup);
      } on FormatException catch (error, stackTrace) {
        // A corrupt explicit action must not become a default live command.
        setupUnavailable = true;
        addError(error, stackTrace);
      }
    }
    if (_inputRetired || _closing || isClosed) return;
    emit(
      state.copyWith(
        retiredBootMode: retiredBootMode,
        holdTime: holdTime,
        pedalSetup: setup,
        pedalSetupUnavailable: setupUnavailable,
        pedalSetupPersistenceUncertain: setupUncertain,
        globalBindings: storedBindings,
      ),
    );
    await _loadMidiConfiguration();
    if (_inputRetired || _closing || isClosed) return;
    setMode(InteractionMode.record);
  }

  // ---------------------------------------------------------------------------
  // The looper reducer: the stored-intent invalidation table.
  // ---------------------------------------------------------------------------

  void _reduce(
    LooperState looper, {
    bool wasParked = false,
    Set<int>? rhythmBefore,
  }) {
    var next = state;

    // Cursor: always a valid channel.
    if (looper.tracks.isNotEmpty &&
        (state.cursor < 0 || state.cursor >= looper.tracks.length)) {
      // Custom keeps its page of assignments, so the tracks' bank follows
      // the cursor here whatever the mode.
      final cursor = state.cursor.clamp(0, looper.tracks.length - 1);
      next = next
          .selecting(cursor)
          .copyWith(trackBank: cursor ~/ ControlState.tracksPerBank);
    }

    // Excluded / parkedResume: membership requires a track that still holds
    // (or is finishing) a loop. An emptied track (undo-to-empty, clear,
    // clear-all, session load) drops out, so no stored set can reference a
    // ghost.
    bool playable(int channel) {
      if (channel < 0 || channel >= looper.tracks.length) return false;
      final t = looper.tracks[channel];
      return t.hasContent || t.isCapturing;
    }

    if (state.excluded.any((c) => !playable(c))) {
      next = next.copyWith(excluded: state.excluded.where(playable).toSet());
    }
    // Consumed on the parked -> running transition: the derived armed set
    // carries the resumed members from here. Only the transition: a Stop
    // latches the set while the loop still runs (its stops land a callback
    // later), and a running snapshot in between must not erase that latch.
    final running = _running(looper.tracks).isNotEmpty;
    if (wasParked && running) _mutedLeftOut = null;
    if (wasParked && running && state.parkedResume.isNotEmpty) {
      next = next.copyWith(parkedResume: const <int>{});
    } else if (state.parkedResume.any((c) => !playable(c))) {
      next = next.copyWith(
        parkedResume: state.parkedResume.where(playable).toSet(),
      );
    }
    // Marks changed since Stop latched the set (SEG-203): a new rhythm track
    // resumes with the others, and one section stays.
    final rhythm = looper.transport.rhythmTracks;
    if (rhythmBefore != null &&
        (rhythm.length != rhythmBefore.length ||
            !rhythm.containsAll(rhythmBefore)) &&
        looper.transport.looperMode == LooperMode.band) {
      final excluded = next.excluded;
      final marked = {
        for (final channel in rhythm.difference(rhythmBefore))
          if (playable(channel) && !excluded.contains(channel)) channel,
      };
      if (next.parkedResume.isNotEmpty) {
        next = next.copyWith(
          parkedResume: _oneSection({...next.parkedResume, ...marked}),
        );
      }
      _mutedLeftOut = _mutedLeftOut?.difference(marked);
    }

    if (state.mode == InteractionMode.mixer) {
      final source = (_looper.sessionRevision, _looper.mixGeneration);
      if (_footMixerSource != source) {
        _footMixerSource = source;
        _cancelSurfaceHolds();
        next = next.copyWith(
          footMixer: _footMixerActions.domain(state.footMixer.domain),
        );
      } else {
        next = next.copyWith(
          footMixer: _footMixerActions
              .project(state.footMixer, looper: looper)
              .selection,
        );
      }
    }
    // An interface with fewer inputs leaves the last page there is.
    if (state.mode == InteractionMode.fx) {
      final view = state.footFx;
      final last =
          footMixerPages(footMixerChannels(looper, view.domain).length) - 1;
      if (view.page > last) {
        next = next.copyWith(
          footFx: FootMixerSelection(domain: view.domain, page: last),
        );
      }
    }
    // A new Session starts from Default; a time target whose track lost its
    // material falls back to it too. Pending holds already retire on a
    // Session change (_armGesture).
    if (state.mode == InteractionMode.fade) {
      final session = _looper.sessionRevision;
      next = next.copyWith(
        footFade: session != _footFadeSession
            ? const FootFadeSelection()
            : _footFadeActions
                  .project(
                    state.footFade,
                    bank: next.activeBank,
                    looper: looper,
                  )
                  .selection,
      );
      _footFadeSession = session;
    }
    // The same for Transpose: a new Session starts with nothing selected,
    // and a track that lost its material leaves the selection.
    if (state.mode == InteractionMode.transpose) {
      final session = _looper.sessionRevision;
      next = next.copyWith(
        footTranspose: session != _footTransposeSession
            ? const FootTransposeSelection()
            : _footTransposeActions
                  .project(
                    state.footTranspose,
                    bank: next.activeBank,
                    looper: looper,
                  )
                  .selection,
      );
      _footTransposeSession = session;
    }
    if (state.mode == InteractionMode.quantize) {
      next = next.copyWith(
        footQuantize: _syncedQuantize(looper, next.activeBank),
      );
    }
    if (next != state) emit(next);
  }

  // ---------------------------------------------------------------------------
  // Mode
  // ---------------------------------------------------------------------------

  /// Cycles Tracks -> Mute -> FX -> Custom -> Tracks for the mode chip.
  ///
  /// Side effects
  /// fire for the LANDED mode only — cycling PAST a mode never runs its entry
  /// work (A5), which falls out of [setMode] being the single entry point.
  ///
  /// This stays independent of the pedal's own configured Press/Hold pair.
  void toggleMode() => setMode(switch (state.mode) {
    InteractionMode.record => InteractionMode.mute,
    InteractionMode.mute => InteractionMode.fx,
    InteractionMode.fx => InteractionMode.custom,
    InteractionMode.custom => InteractionMode.record,
    _ => _footReturn,
  });

  /// Leaves the current mode, as its MODE pedal does: a foot mode for the
  /// Record, Mute or Custom the player was in last (SEG-148, SEG-292), and FX
  /// for the mode it was entered from. Custom leaves to the player's Record or
  /// Mute, and Mute to Record.
  void exitMode() => setMode(switch (state.mode) {
    InteractionMode.record || InteractionMode.mute => InteractionMode.record,
    InteractionMode.fx => _fxReturn,
    InteractionMode.custom => _tracksMode,
    _ => _footReturn,
  });

  /// Saves the built-in pedal setup before making it live. A storage refusal
  /// leaves both the current gestures and the confirmed setup untouched.
  Future<void> setPedalSetup(PedalSetup setup) =>
      changePedalSetup((_) => setup);

  /// Saves what [change] makes of the setup as it stands when the write's
  /// turn comes, like [setPedalSetup]. The pages that edit one part of the
  /// setup (Pedals, External pedals, Custom setup) save through this, so none
  /// writes back an old copy of a part another one saved.
  ///
  /// The pedal lights and colours stay the live ones: their own pages save
  /// them as they are chosen, and [change] may return a draft from before
  /// that.
  Future<void> changePedalSetup(
    PedalSetup Function(PedalSetup current) change,
  ) => _enqueuePedalSetup(() {
    final setup = change(state.pedalSetup);
    return _withLiveLogicalIntent(
      setup.copyWith(
        external: state.pedalSetup.external.withConfigurationFrom(
          setup.external,
        ),
        leds: state.pedalSetup.leds,
        colours: state.pedalSetup.colours,
      ),
    );
  });

  /// Saves how long a pedal is held for its Hold, then uses it: the next Hold
  /// on any pedal, and its fill, take [time]. A storage refusal keeps the
  /// time in use.
  Future<void> setHoldTime(PedalHoldTime time) async {
    await load();
    if (_closing || isClosed) return;
    await _settings.savePedalHoldTime(time);
    if (_closing || isClosed) return;
    emit(state.copyWith(holdTime: time));
  }

  /// Changes the pedal colours alone (Setup › Pedal colours, Appearance).
  /// [change] runs on the colours read from storage, after the boot read,
  /// so a choice made before it never writes the defaults over the rest of
  /// the saved setup. A stored setup that failed to read is left as it is.
  void changePedalColours(PedalColours Function(PedalColours current) change) =>
      _changePedalSetup(
        (setup) => setup.copyWith(colours: change(setup.colours)),
      );

  /// Changes the pedal lights alone (Setup › Pedal lights), as
  /// [changePedalColours] changes the pedal colours.
  void changePedalLights(PedalLedMap Function(PedalLedMap current) change) =>
      _changePedalSetup((setup) => setup.copyWith(leds: change(setup.leds)));

  void _changePedalSetup(PedalSetup Function(PedalSetup current) change) =>
      _enqueuePedalSetup(
        () => state.pedalSetupUnavailable
            ? null
            : _withLiveLogicalIntent(change(state.pedalSetup)),
      ).ignore();

  PedalSetup _withLiveLogicalIntent(PedalSetup setup) {
    var external = setup.external;
    for (final entry in _externalOn.entries) {
      external = external.withLogicalOn(entry.key, on: entry.value);
    }
    return setup.copyWith(external: external);
  }

  /// Queues a save of what [latest] returns after the boot read; nothing
  /// when it returns null.
  Future<void> _enqueuePedalSetup(PedalSetup? Function() latest) {
    final write = _pedalSetupWrites.then((_) async {
      await load();
      if (_closing || isClosed) return;
      final setup = latest();
      if (setup == null) return;
      await _persistPedalSetup(setup);
    });
    _pedalSetupWrites = write.catchError((Object _, StackTrace _) {});
    return write;
  }

  Future<void> _persistPedalSetup(PedalSetup setup) async {
    // The boot read may already hold an older checkpoint. Settle it first so
    // it cannot publish that checkpoint after this Save completes.
    await load();
    if (isClosed) return;
    if (setup == state.pedalSetup &&
        !state.pedalSetupPersistenceUncertain &&
        !state.pedalSetupUnavailable &&
        !state.pedalSetupRuntimeUnsaved) {
      return;
    }
    // A change to what the switches reach is admitted and committed as one
    // step of the reach queue (#1723); a press's logical state is not one.
    if (!setup.external.sameConfigurationAs(state.pedalSetup.external)) {
      return await _serializeReach(() async {
        if (isClosed) return;
        _admitReach(state.copyWith(pedalSetup: setup));
        await _commitPedalSetup(setup);
      });
    }
    await _commitPedalSetup(setup);
  }

  /// Saves [setup] and makes it live.
  Future<void> _commitPedalSetup(PedalSetup setup) async {
    try {
      await _settings.savePedalSetup(setup.encode());
    } on PedalSetupSaveException catch (error) {
      if (!isClosed && !error.checkpointRestored) {
        emit(state.copyWith(pedalSetupPersistenceUncertain: true));
      }
      rethrow;
    }
    if (isClosed) return;
    // A hue edit changes the frame but not the action already accepted under
    // a foot. Retire gestures only when their actual dispatch configuration
    // changed, or when recovering from an unavailable stored setup.
    final behaviorChanged =
        state.pedalSetupUnavailable ||
        setup.copyWith(
              leds: state.pedalSetup.leds,
              external: state.pedalSetup.external,
            ) !=
            state.pedalSetup ||
        !setup.external.sameConfigurationAs(state.pedalSetup.external);
    if (behaviorChanged) {
      _retireAllExternal();
      _invalidateGestures();
      _fxReturn = _footReturn;
    }
    emit(
      state.copyWith(
        pedalSetup: setup,
        pedalSetupRuntimeUnsaved: false,
        pedalSetupPersistenceUncertain: false,
        pedalSetupUnavailable: false,
      ),
    );
  }

  /// Applies [next] with its entry side effects; a no-op when already there.
  ///
  /// Entering Mute previews the whole content set: `parkedResume` = every
  /// track holding (or capturing) a loop, so Rec/Play resumes them all and
  /// the parked LEDs show it — including stopped and muted tracks, which
  /// pure `sounding` could never cover. A live capture survives THIS entry:
  /// the mode toggle is a view change, not a transport action.
  ///
  /// Entering FX cancels every PENDING record arm — quantized, sound-armed,
  /// or a Song or Band handoff. An arm is the one thing that could start a take
  /// the user never sees: it fires on its own, seconds later, in a mode whose
  /// transport controls are all inert. The cancel is unconditional
  /// (`LooperRepository.cancelArm`), so no engine setting can turn it into a
  /// press with different meaning.
  ///
  /// Entering FX then ENDS every live non-defining capture at the entry
  /// gesture (#405, `LooperRepository.finalizeTake`): the engine's immediate
  /// finalize ends the take exactly as a quantize-off record press would —
  /// rounded up to whole base loops, the tail staying silence, never
  /// off-grid — instead of letting a forgotten take grow toward the
  /// recording cap in a mode whose transport controls are all inert. (A
  /// record press could never do this: under quantize it ARMS a loop-top
  /// finalize instead — the withdrawn A5 attempt.) The DEFINING take — the
  /// one establishing the loop length — is the exception: the engine REFUSES
  /// it, because a mode switch must not be the gesture that sets the
  /// session's bar length, and the refusal is silently accepted — that
  /// capture survives into FX exactly as it survives Mute, ending when the
  /// user cycles back to Rec. A count-in in progress is aborted outright
  /// (nothing has been captured yet). Overdubs are out of scope: bounded and
  /// cycling, they ride on under FX exactly as under Mute.
  ///
  /// Any mode entry clears the stored mute-mode intent (the invalidation
  /// table) and opens on the mode's own bank ([ControlState.entering]).
  void setMode(InteractionMode next) {
    if (next == state.mode) return;
    _surfaceVisit = Object();
    if (state.mode == InteractionMode.mute) {
      final resume = state.parkedResume;
      _mutedLeftOut = isParked(_l) && resume.isNotEmpty
          ? {
              for (final track in _tracks)
                if (!resume.contains(track.channel)) track.channel,
            }
          : null;
    }
    if (state.mode == InteractionMode.tuner) _leaveTuner();
    final leavesBounce = state.mode == InteractionMode.bounce;
    // Leaving the mode the bindings live in strands any held momentary — the
    // release will arrive with the foot in a mode that no longer dispatches
    // it, or not at all. Restore first (B1), before the emit re-projects.
    _invalidateGestures();
    switch (next) {
      case InteractionMode.record:
        _tracksMode = _footReturn = next;
        _mutedLeftOut = null;
        emit(state.entering(next));
      case InteractionMode.mute:
        _tracksMode = _footReturn = next;
        final song = _l.transport.looperMode == LooperMode.song;
        final latched = song && isParked(_l) && state.parkedResume.isNotEmpty;
        // On the way back from another mode, a stopped rig keeps the tracks
        // the player left on.
        final kept = _mutedResume;
        emit(
          state
              .entering(next)
              .copyWith(
                // Song plays one section: Rec/Play resumes the one that plays
                // now (or the one a Stop latched), not every section with a
                // take.
                parkedResume: latched
                    ? state.parkedResume
                    : kept.isNotEmpty
                    ? kept
                    : song
                    ? _running()
                    // Band resumes its rhythm tracks and one section (#1323).
                    : _oneSection({
                        for (final track in _tracks)
                          if (_playable(track)) track.channel,
                      }),
              ),
        );
      case InteractionMode.reverse:
      case InteractionMode.speed:
      case InteractionMode.tempo:
      case InteractionMode.peel:
      case InteractionMode.multiply:
      case InteractionMode.divide:
        emit(state.entering(next));
      case InteractionMode.transpose:
        // The selected track is the one to transpose, as on the Mixer; the
        // projection drops it when it is empty.
        _footTransposeSession = _looper.sessionRevision;
        emit(
          state
              .entering(next)
              .copyWith(
                footTranspose: _footTransposeActions
                    .project(
                      FootTransposeSelection(channels: {state.cursor}),
                      bank: state.activeBank,
                    )
                    .selection,
              ),
        );
      case InteractionMode.quantize:
        // As in Transpose: the selected track is the one to set.
        _footQuantizeSession = _looper.sessionRevision;
        final quantize = _footQuantizeActions.project(
          FootQuantizeSelection(channels: {state.cursor}),
          bank: state.activeBank,
        );
        _quantizeRecording = quantize.recording;
        emit(state.entering(next).copyWith(footQuantize: quantize.selection));
      case InteractionMode.bounce:
        _enterBounce();
      case InteractionMode.backing:
        _enterBacking();
      case InteractionMode.tuner:
        emit(state.entering(next));
        _enterTuner();
      case InteractionMode.sessions:
        emit(state.entering(next));
        _enterSessions();
      case InteractionMode.fade:
        _footFadeSession = _looper.sessionRevision;
        emit(
          state.entering(next).copyWith(footFade: const FootFadeSelection()),
        );
      case InteractionMode.mixer:
        _footMixerSource = (_looper.sessionRevision, _looper.mixGeneration);
        emit(
          state
              .entering(next)
              .copyWith(footMixer: _footMixerActions.enter(state.cursor)),
        );
      case InteractionMode.custom:
        // No entry side effects of its own. Custom mode changes what the
        // SWITCHES mean and nothing else — it arms nothing, cancels nothing
        // and moves no transport, so there is nothing here for a mode
        // change to undo later.
        _footReturn = next;
        emit(state.entering(next));
      case InteractionMode.fx:
        // Cancel arms BEFORE the emit so the projection that rides it already
        // describes the post-entry intent (the engine's own state follows one
        // poll later, as it does for every other command).
        //
        // A launch can be queued before either snapshot reports it. Sweep
        // the fixed addresses: cancellation is FIFO and a no-op when empty.
        final looper = _looper.state;
        for (
          var channel = 0;
          channel < ControlState.bankCount * ControlState.tracksPerBank;
          channel++
        ) {
          if (!_looper.cancelArm(channel: channel).isOk) return;
        }
        _fxReturn = state.mode;
        // Then end every live non-defining take at the entry gesture (#405).
        // AFTER the arm sweep by construction: the primitive refuses while a
        // pending arm is live on the channel, and the sweep is what retires
        // them. Refusals are silently accepted — that IS the defining-take
        // fallback (the capture survives, as documented above). RECORDING
        // only: an overdub rides on, exactly as under Mute.
        for (final track in looper.tracks) {
          if (track.state == TrackState.recording) {
            _looper.finalizeTake(channel: track.channel);
          }
        }
        final notice = !_fxStopNoticeShown;
        _fxStopNoticeShown = true;
        _storeFxStopNotice();
        _fxBeforeAssigning = null;
        emit(
          state
              .entering(next)
              .copyWith(
                footFx: const FootMixerSelection(),
                fxStopChangeNotice: notice ? true : null,
              ),
        );
    }
    // Last: a refused FX entry stays in the mode, with its Bounce.
    if (leavesBounce) _dropBounceRun();
  }

  // ---------------------------------------------------------------------------
  // Cursor / bank
  // ---------------------------------------------------------------------------

  /// Moves the shared cursor to [channel] and reveals its bank, except in
  /// Custom, where the bank in view is a page of assignments and stays. BANK
  /// can later leave the cursor on the bank it hides ([toggleBank], #1960).
  void selectTrack(int channel) {
    if (channel < 0 || channel >= _channelCount) return;
    emit(state.selecting(channel));
  }

  /// Reveals [bank] WITHOUT moving the cursor — the browse flow (e.g. arming
  /// the other bank's tracks in mute mode).
  void browseBank(int bank) {
    if (bank < 0 || bank >= ControlState.bankCount) return;
    emit(state.viewing(bank));
  }

  /// Toggles the visible bank and leaves the cursor where it is, even on the
  /// bank now hidden (#1960) — the pedal BANK footswitch / keyboard `B`
  /// semantics. Selecting a track still reveals its bank ([selectTrack]).
  void toggleBank() => browseBank(state.activeBank == 0 ? 1 : 0);

  // ---------------------------------------------------------------------------
  // Rec/Play
  // ---------------------------------------------------------------------------

  /// The Rec/Play action under the current mode. FX mode keeps Record's
  /// (FxPedals: Rec/Play, Stop, Undo and Mode keep their jobs).
  void recPlay() {
    if (_takeLocked()) return;
    switch (state.mode) {
      case InteractionMode.record:
      case InteractionMode.mixer:
      case InteractionMode.fade:
      case InteractionMode.reverse:
      case InteractionMode.speed:
      case InteractionMode.transpose:
      case InteractionMode.quantize:
      case InteractionMode.tempo:
      case InteractionMode.bounce:
      case InteractionMode.backing:
      case InteractionMode.peel:
      case InteractionMode.tuner:
      // Multiply and Divide keep Record / Play on the pedal too (pen 16),
      // and so does the Sessions face (#1910).
      case InteractionMode.multiply:
      case InteractionMode.divide:
      case InteractionMode.sessions:
      // FX keeps Rec/Play's job too (FxPedals: "Rec/Play, Stop, Undo and
      // Mode keep their jobs in FX mode").
      case InteractionMode.fx:
        _recAdvance(state.cursor);
      case InteractionMode.mute:
        _muteRecPlay();
      case InteractionMode.custom:
        // Inert: custom runs whatever the setup assigned, dispatched at the
        // press rather than here, so this path must not also act.
        break;
    }
  }

  EngineResult _setTrackMute({
    required bool muted,
    required int channel,
    int? lane,
    bool byStop = false,
  }) => applyTrackMute(
    looper: _looper,
    settings: _settings,
    persistence: _fxPersistence,
    channel: channel,
    lane: lane,
    muted: muted,
    byStop: byStop,
    onError: (error, stack) {
      if (!isClosed) addError(error, stack);
    },
  );

  /// Rec mode: advance the cursor track through record / overdub / play. A
  /// muted loop is only brought back (SEG-141): unmuted while it runs, with
  /// an overdub still queued on it called off, and resumed if it was parked
  /// (the engine unparks the rest of the loop with it — starting anything
  /// resumes everything). The next press overdubs. A muted empty track is
  /// unmuted and records. A press on a track whose start or stop waits calls
  /// that off (SEG-201), and while STOP stops tracks, one on a stopped loop
  /// plays it. In Song and Band the engine holds the start of a
  /// stopped or empty section while another section sounds, until that
  /// section's end (#1323): a Record or an overdub, or, for a muted section
  /// that is brought back, a Play.
  bool _recAdvance(int channel) {
    final track = _trackAt(channel);
    if (track != null && track.muted) {
      // A section the engine would refuse keeps its mute (#1323).
      if (track.state == TrackState.stopped &&
          _l.isSection(channel) &&
          _captureBesideSource(channel)) {
        return false;
      }
      if (!_setTrackMute(muted: false, channel: channel).isOk) return false;
      // A track already waiting to start only needed its mute: a Play would
      // cancel its request (#1323).
      if (channel == _l.songWaitingSection || track.waitsToStart) {
        return true;
      }
      if (track.wait != null) return _startTrack(channel).isOk;
      if (track.state == TrackState.playing) {
        if (!track.pending) return true;
        // The queued overdub may have fired since the last poll: the cancel
        // then finds nothing, and the stop ends that pass where Record timing
        // ends any overdub.
        return _looper.cancelArm(channel: channel).isOk &&
            _looper.stopRecordControl(channel: channel).isOk;
      }
      if (track.state == TrackState.stopped) {
        return _startTrack(channel).isOk; // parked -> resume
      }
    } else if (track != null && _recPlays(track)) {
      return _startTrack(channel).isOk;
    }
    // The engine's cycling record() walks empty -> record, capturing -> play
    // (finalize), playing -> overdub.
    return _recordAccepted(channel);
  }

  /// Whether REC/PLAY on [track], heard or not, calls its waiting start or stop
  /// off, or plays it while STOP stops tracks, rather than record.
  bool _recPlays(Track track) =>
      track.wait != null ||
      (_stopsTracks &&
          track.hasContent &&
          track.state == TrackState.stopped &&
          !track.pending);

  /// How tracks start and stop now.
  TrackTransport get _transportNow =>
      _transport?.live ?? const TrackTransport();

  /// Whether STOP in Tracks mode stops the track rather than muting it.
  bool get _stopsTracks => _transportNow.stopInTracks == StopInTracks.stop;

  /// Plays stopped track [channel] as Track start says: at once, or on the
  /// loop's next top from its own beginning. On a track whose start or stop
  /// waits it calls that off.
  EngineResult _startTrack(int channel) => _looper.play(
    channel: channel,
    aligned: _transportNow.start == TrackStart.aligned,
  );

  /// Play track: [channel] is heard again. A muted one is unmuted, a stopped
  /// one played, and a start or a stop that waits on it is called off.
  /// Refuses a track with nothing to play.
  bool _playTrack(int channel) {
    final track = _trackAt(channel);
    if (track == null || !track.hasContent) return false;
    final waiting = channel == _l.songWaitingSection || track.waitsToStart;
    if (track.muted) {
      if (track.state == TrackState.stopped &&
          !waiting &&
          _l.isSection(channel) &&
          _captureBesideSource(channel)) {
        return false;
      }
      if (!_setTrackMute(muted: false, channel: channel).isOk) return false;
      if (waiting) return true;
    }
    // A Play on a section that sounds would call off the one behind it.
    if (track.isRunning && track.wait == null) return true;
    return _startTrack(channel).isOk;
  }

  /// Stops [channel] as Track stop says. A stop that lands at once with no
  /// other track heard stops the whole rig, as the last mute parks it, so
  /// playing it again brings back what ran with it. One that waits stops only
  /// its own track: the rig's would also stop what is played meanwhile, such
  /// as the verse that follows a chorus. The engine lets the primary stop
  /// everything in Sync.
  bool _stopTrack(int channel) {
    final fadeSeconds = _transportNow.stop == TrackStop.fade
        ? _footFadeActions.secondsOf(channel)
        : null;
    // A Fade with no time to use (a take being recorded, or times that could
    // not be read) stops now.
    final when = _transportNow.stop == TrackStop.fade && fadeSeconds == null
        ? TrackStop.now
        : _transportNow.stop;
    return _looper
        .stopTrackWhen(
          when,
          channel: channel,
          fadeSeconds: fadeSeconds ?? 0,
          last: !_l.othersHeard(channel),
        )
        .isOk;
  }

  /// Play all: unmutes every track that holds audio and plays it.
  bool _playAll() {
    if (state.excluded.isNotEmpty) emit(state.copyWith(excluded: const {}));
    return playAllTracks(
      _looper,
      _l,
      aligned: _transportNow.start == TrackStart.aligned,
      unmute: (channel) =>
          !_looper.trackMuted(channel) ||
          _setTrackMute(muted: false, channel: channel).isOk,
    );
  }

  /// The repository's `bounceRevision` when the press now acted on began,
  /// for one that waited: a hold-or-tap switch, or a queued MIDI message.
  int? _pressRevision;

  /// Runs [action] for a press begun at [revision].
  T _pressedAt<T>(int revision, T Function() action) {
    final outer = _pressRevision;
    _pressRevision = revision;
    try {
      return action();
    } finally {
      _pressRevision = outer;
    }
  }

  /// Whether a Bounce cleared [channel] while this Record press waited.
  bool _bounceTook(int channel) {
    final pressed = _pressRevision;
    return pressed != null &&
        pressed != _looper.bounceRevision &&
        _looper.refuseRecordAfterBounce(channel, pressedAt: pressed);
  }

  /// A Record press counts as accepted when the engine took it, or when the
  /// repository still owes it the one retry a fresh capture refused inside the
  /// callback's one-block window gets (#1146): the press is not lost, so its
  /// contact stays lit while it resolves.
  bool _recordAccepted(int channel) {
    if (_bounceTook(channel)) return false;
    final result = _looper.record(channel: channel);
    return result.isOk ||
        (result == EngineResult.notReady &&
            _looper.recordRetryPending(channel));
  }

  /// Mute mode Rec/Play: resume while parked; while running, expand to the
  /// whole content set (a no-op when everything audible is already in).
  bool _muteRecPlay() {
    if (_l.transport.looperMode == LooperMode.song) return _songRecPlay();
    if (isParked(_l)) {
      final resume = _resumeSet();
      if (resume.isEmpty) return false; // nothing recorded yet
      var muteAccepted = _muteLeftOut(resume);
      for (final channel in resume) {
        if (!_setTrackMute(muted: false, channel: channel).isOk) {
          muteAccepted = false;
        }
      }
      // The first play resumes every member. Admit the complete mute plan
      // first, retaining membership for retry if any prerequisite refused.
      if (!muteAccepted) return false;
      // The latch is kept until the transport is observed running (the reducer
      // clears it then): with a count-in or quantized launch the plays are
      // deferred, the loop is still parked, and the parked LEDs and a second
      // Rec/Play (which toggles the same members, cancelling the pending
      // launch) must keep using this membership rather than re-deriving every
      // playable track.
      return _playResumed(resume);
    }
    // Running: expand to every content track unless the full audible set is
    // already in the mix (then the press is a no-op).
    final armed = armedTracks(_l, state);
    // A section taking its first take is already in the mix.
    final all = _oneSection({
      for (final track in _tracks)
        if (track.hasContent) track.channel,
    })..removeWhere((channel) => _trackAt(channel)?.isCapturing ?? false);
    final anyAudible = _tracks.any(
      (t) => armed.contains(t.channel) && !t.muted && isSounding(t),
    );
    // A track that waits to stop is brought back too.
    final ending = all.any((channel) => _tracks[channel].wait != null);
    if (anyAudible && armed.containsAll(all) && !ending) return false;
    var muteAccepted = true;
    for (final channel in all) {
      if (!_setTrackMute(muted: false, channel: channel).isOk) {
        muteAccepted = false;
      }
    }
    if (!muteAccepted) return false;
    var accepted = false;
    for (final channel in all) {
      // Capturing sections left the set above.
      if (_l.playCallsOff(channel)) {
        accepted = true;
        continue;
      }
      accepted = _startTrack(channel).isOk || accepted;
    }
    return accepted;
  }

  /// The latched resume set. In a mode opened from a stopped Mute it is the
  /// one the player left there.
  Set<int> get _latch =>
      state.parkedResume.isNotEmpty || state.mode == InteractionMode.mute
      ? state.parkedResume
      : _mutedResume;

  /// What a parked Mute-mode Rec/Play starts outside Song: the latched set,
  /// else every track with a take, with one section in Band.
  Set<int> _resumeSet() => _oneSection(
    _latch.isNotEmpty
        ? _latch
        : {
            for (final track in _tracks)
              if (_playable(track)) track.channel,
          },
  );

  /// Mutes the tracks a parked rig resumes without. False when one refused.
  ///
  /// The engine unparks the ENTIRE loop on the first play (starting anything
  /// resumes everything), so a deselected member must be muted BEFORE any play
  /// rides the ring: it comes back running-but-silent — exactly what its dark
  /// parked LED promised — and stays in phase for a later unmute, instead of
  /// staying frozen. A CAPTURING track is not a deselected member — it is a
  /// live take (isParked ignores `recording`, so one can be running under a
  /// parked transport) and muting it would punch it out; leave it alone. A
  /// Band section is not unparked (#1323), so its mute is left alone too.
  bool _muteLeftOut(Set<int> resume) {
    var accepted = true;
    for (final track in _tracks) {
      if (_playable(track) &&
          !track.isCapturing &&
          !_l.isSection(track.channel) &&
          !resume.contains(track.channel) &&
          !track.muted) {
        if (!_setTrackMute(muted: true, channel: track.channel).isOk) {
          accepted = false;
        }
      }
    }
    return accepted;
  }

  /// Asks the engine for every track of [resume]; true when it took one.
  bool _playResumed(Set<int> resume) {
    var accepted = false;
    for (final channel in resume) {
      // A section taking its first take needs no Play: in its count-in
      // grace a Play would cancel the take (#1323).
      if (_trackAt(channel)?.isCapturing ?? false) {
        accepted = true;
        continue;
      }
      accepted = _startTrack(channel).isOk || accepted;
    }
    return accepted;
  }

  /// Play for the whole rig, whatever the console's mode (SEG-295): starts
  /// what [_muteRecPlay] would start from a stopped rig, and does nothing
  /// where [canResume] says there is nothing to start.
  ///
  /// It takes back only the mutes of a Record-mode Stop. A track the player
  /// muted runs silent, in phase with the rest.
  void resumeAll() {
    // Read live: a launch the last poll has not shown yet would be cancelled
    // by a second Play.
    final live = _looper.state;
    if (!canResume(live, takeLocked: _takeLocked())) return;
    final Set<int> resume;
    if (live.transport.looperMode == LooperMode.song) {
      resume = {?_songSection()};
    } else {
      resume = _resumeSet();
      // In Band the section Stop has just muted comes back, not another that
      // happens not to be muted.
      final stopped = live.sectionToStart(
        live.tracks.where(
          (track) =>
              live.isSection(track.channel) &&
              track.lanes.any((lane) => lane.mutedByStop),
        ),
      );
      if (_latch.isEmpty && stopped != null) {
        resume
          ..removeWhere(live.isSection)
          ..add(stopped);
      }
    }
    // Only Mute mode lets the player deselect a stopped track, and that holds
    // in a mode opened from it. A track left out of a Stop's own latch and
    // not muted was unmuted since, to be heard.
    final chosen =
        state.mode == InteractionMode.mute ||
        (state.parkedResume.isEmpty && _mutedResume.isNotEmpty);
    var accepted = !chosen || _muteLeftOut(resume);
    for (final channel in resume) {
      for (final (index, lane) in live.tracks[channel].lanes.indexed) {
        if (lane.mutedByStop &&
            !_setTrackMute(muted: false, channel: channel, lane: index).isOk) {
          accepted = false;
        }
      }
    }
    if (accepted) _playResumed(resume);
  }

  /// Song Rec/Play in Mute mode (#1077). Song has one current section, so
  /// it never expands to every stopped section (each Play would replace the
  /// last as the waiting one). Parked, it starts one section: the one Stop
  /// latched, else the selected one, else the first with a take.
  bool _songRecPlay() {
    if (!isParked(_l)) return false;
    final channel = _songSection();
    if (channel == null) return false;
    return _playSongSection(channel);
  }

  /// The section a stopped Song starts: see [_songRecPlay].
  int? _songSection() {
    final remembered = _latch
        .where((channel) => _playable(_trackAt(channel)))
        .firstOrNull;
    final selected = _playable(_trackAt(state.cursor)) ? state.cursor : null;
    return remembered ??
        selected ??
        _tracks.where((track) => track.hasContent).firstOrNull?.channel;
  }

  /// Asks the engine for Song or Band section [channel]: it starts at once
  /// when no other section sounds, and otherwise waits for the sounding
  /// section's end. The engine owns queueing, cancelling, replacing and the
  /// edge.
  bool _playSongSection(int channel) {
    final track = _trackAt(channel);
    if (!_playable(track)) return false;
    if (!track!.muted) return _startTrack(channel).isOk;
    // The engine refuses a request while a section other than the one it
    // would wait on captures (le_handoff_capture_elsewhere); leave the mute
    // alone for a press that does nothing.
    if (_captureBesideSource(channel)) return false;
    // A muted section joins the mix, as a press on a muted track does in
    // Multi. A playing one only unmutes: its Play would also drop the
    // section waiting to follow it. A stopped one is unmuted so it is heard
    // when it starts.
    if (!_setTrackMute(muted: false, channel: channel).isOk) return false;
    if (_l.playCallsOff(channel)) return true;
    return _startTrack(channel).isOk;
  }

  // ---------------------------------------------------------------------------
  // Stop
  // ---------------------------------------------------------------------------

  /// The Stop action under the current mode (the pedal's Stop TAP).
  void stop() {
    switch (state.mode) {
      case InteractionMode.record:
        _recStop(state.cursor);
      case InteractionMode.mute:
      case InteractionMode.mixer:
      case InteractionMode.fade:
      case InteractionMode.reverse:
      case InteractionMode.speed:
      case InteractionMode.transpose:
      case InteractionMode.quantize:
      case InteractionMode.tempo:
      case InteractionMode.bounce:
      case InteractionMode.backing:
      case InteractionMode.peel:
      case InteractionMode.tuner:
      case InteractionMode.multiply:
      case InteractionMode.divide:
      case InteractionMode.sessions:
      // FX keeps Stop's job (FxPedals).
      case InteractionMode.fx:
        parkAll();
      case InteractionMode.custom:
        // Inert here: a Custom switch runs its assignment at the press.
        break;
    }
  }

  /// Rec mode: mute the cursor track (finalizing a capture first). Muting the
  /// only audible loop parks the whole transport, and its mute spares the
  /// Post tail: the tail rings out while the track is stopped, as a Stop's
  /// does, and the engine gates it once the track runs again (#1773). The
  /// engine parks it ([LooperRepository.stopRecordPark], #1782): a playing
  /// loop at the press, an overdubbing one where its overdub ends, which is
  /// the grid end when Record timing quantizes it. Until then the pass runs
  /// on and the mute waits for the park. A track already stopped (after a
  /// Once end or a second Stop) only gets the spare
  /// ([LooperRepository.spareTail]) ahead of its mute. In Record mode, and in
  /// Custom reached from it, the mute is marked as Stop's, which leaves live
  /// playing heard through the track's effects (SEG-125); an assigned Stop's
  /// elsewhere is ordinary.
  ///
  /// With STOP in Tracks mode set to Stop it stops the track instead
  /// ([_stopTrack]). Either way, a press on a track whose start or stop
  /// already waits ends that wait: it does not start, or stops now.
  bool _recStop(int channel) {
    final track = _trackAt(channel);
    if (track == null) return false;
    // Stop on a section waiting to start calls the request off (#1323).
    if (_l.isSection(channel) && _l.songWaitingSection == channel) {
      return _looper.cancelArm(channel: channel).isOk;
    }
    if (_stopsTracks || track.wait != null) return _stopTrack(channel);
    final lanes = _looper.laneCount(channel);
    final parks = track.isRunning && !_l.othersHeard(channel);
    // All or nothing: the park and the spare reserve room for the lane mutes
    // after them, and a refusal refuses the whole Stop, so a full command
    // ring never leaves the loop parked but unmuted.
    if (parks) {
      if (!_looper.stopRecordPark(channel: channel, following: lanes).isOk) {
        return false;
      }
    } else {
      if (!_looper.stopRecordControl(channel: channel).isOk) return false;
      if (track.state == TrackState.stopped &&
          !_looper.spareTail(channel: channel, following: lanes).isOk) {
        return false;
      }
    }
    return _setTrackMute(
      muted: true,
      channel: channel,
      byStop:
          state.mode == InteractionMode.record ||
          (state.mode == InteractionMode.custom && _reachedFromRecord),
    ).isOk;
  }

  /// Parks the play transport: freezes EVERY running content track (muted
  /// ones too — mute silences, park freezes) and latches what Rec/Play brings
  /// back at INTENT time, before engine truth catches up with the stops.
  ///
  /// The latch is what the parked LEDs show: the running tracks that are
  /// heard. A muted one runs only because a parked Rec/Play resumed the whole
  /// loop with it deselected, and its LED stays dark, so Rec/Play leaves it
  /// out and a press brings it in (#1957). With none heard the latch is
  /// empty, and Rec/Play brings back every take.
  void parkAll() {
    _parkAllAccepted();
  }

  bool _parkAllAccepted() {
    if (!_looper.cancelCountIn().isOk) return false;
    final running = _running();
    final mode = _l.transport.looperMode;
    if (mode == LooperMode.song || mode == LooperMode.band) {
      return _parkSong(running);
    }
    if (running.isEmpty) return true; // Keep the parked resume set.
    emit(
      state.copyWith(
        parkedResume: {
          for (final channel in running)
            // The repository's mute, as the press that mutes reads it: a
            // mute the next poll has not shown yet still counts.
            if (!_looper.trackMuted(channel) &&
                !state.excluded.contains(channel))
              channel,
        },
      ),
    );
    var accepted = false;
    for (final channel in running) {
      accepted = _looper.stopTrack(channel: channel).isOk || accepted;
    }
    return accepted;
  }

  /// Song's and Band's Stop (#1077, #1323). A section can start between
  /// polls (a handoff at a lap edge or a primary top, or a Play from a
  /// stopped rig), so the polled [running] set may miss the one playing now.
  /// Read the engine live: stop what plays there and here, and the section
  /// still waiting, so a handoff that lands before the stops apply is
  /// stopped too. Latch what plays now for Rec/Play.
  bool _parkSong(Set<int> running) {
    final live = _looper.state;
    final playingNow = _running(live.tracks);
    final waiting = live.transport.songQueuedTrack;
    // A Stop on the waiting section drops its request (and a waiting
    // Record's arm) in the engine, or stops it if the handoff started it.
    final stopping = {...running, ...playingNow, if (waiting >= 0) waiting};
    if (stopping.isEmpty) return true; // Keep the parked resume set.
    final latch = {...(playingNow.isEmpty ? running : playingNow)}
      ..removeWhere(state.excluded.contains);
    if (latch.isNotEmpty) emit(state.copyWith(parkedResume: latch));
    var accepted = false;
    for (final channel in stopping) {
      accepted = _looper.stopTrack(channel: channel).isOk || accepted;
    }
    return accepted;
  }

  // ---------------------------------------------------------------------------
  // Track buttons (pedal semantics)
  // ---------------------------------------------------------------------------

  /// A track-button press on [channel] under the current mode — the pedal's
  /// footswitch semantics.
  void trackPressed(int channel) {
    if (state.mode.isPlateState && _takeLocked()) return;
    switch (state.mode) {
      case InteractionMode.record:
        _recTrackPressed(channel);
      case InteractionMode.mute:
        // Song's Mute mode only mutes (#1323); sections switch in Record
        // mode.
        if (_l.transport.looperMode == LooperMode.song) {
          _songMuteTrackPressed(channel);
        } else {
          _muteTrackPressed(channel);
        }
      case InteractionMode.fx:
        toggleTrackChain(channel);
      case InteractionMode.mixer:
      case InteractionMode.fade:
      case InteractionMode.reverse:
      case InteractionMode.speed:
      case InteractionMode.transpose:
      case InteractionMode.quantize:
      case InteractionMode.tempo:
      case InteractionMode.bounce:
      case InteractionMode.backing:
      case InteractionMode.multiply:
      case InteractionMode.divide:
      case InteractionMode.peel:
      case InteractionMode.tuner:
      case InteractionMode.sessions:
        // Inert: the performance surfaces replace the Tracks columns, and
        // their track pedals act through their own roles.
        break;
      case InteractionMode.custom:
        // Inert here: the switch runs its assignment at the press. Note the
        // on-screen surfaces still call this — selection happens at their
        // own call sites, so a tile tap in custom mode selects and stops.
        break;
    }
  }

  /// Rec mode: select the track, or hand off a live recording to it. In Song
  /// and Band the press also switches sections (#1323): see [_switchSection].
  void _recTrackPressed(int channel) {
    final capturing = _capturingChannel();
    if (capturing == null) {
      selectTrack(channel);
      _switchSection(channel);
    } else if (capturing == channel) {
      // finish the loop
      if (!_bounceTook(channel)) _looper.record(channel: channel);
    } else if (_l.songWaitingSection == channel) {
      // A press on the section waiting to follow the capture cancels its
      // request, as it does with nothing capturing, and leaves the capture
      // running (#1323). A hand-off here would finish the capture and then
      // cancel the request with the same press.
      _looper.cancelArm(channel: channel);
      selectTrack(channel);
    } else {
      // Finalize the running capture, and start nothing where a Clear has
      // just ended it.
      _looper.record(channel: capturing, resume: false);
      if (!_bounceTook(channel)) {
        _looper.record(channel: channel); // start the pressed one
      }
      selectTrack(channel);
    }
  }

  /// [channels] as one start may play them together (#1323): every track
  /// that is not a section (Band's rhythm tracks), plus one section
  /// ([LooperState.sectionToStart]). Outside Song and Band, all of them.
  Set<int> _oneSection(Set<int> channels) {
    final looper = _l;
    final section = looper.sectionToStart(
      channels.where(looper.isSection).map(_trackAt).nonNulls,
    );
    return {
      for (final channel in channels)
        if (!looper.isSection(channel)) channel,
      ?section,
    };
  }

  /// Song or Band section switching from a Record-mode track press (#1323),
  /// the Looper X track pedal: a press on the waiting section cancels its
  /// request; a press on a stopped section with a take asks for it (at once
  /// when no other section sounds, else at the sounding section's end). A
  /// press on an empty, sounding or capturing section, or on a track that is
  /// no section (Band's rhythm tracks), only selects it.
  void _switchSection(int channel) {
    if (!_l.isSection(channel)) return;
    if (_l.songWaitingSection == channel) {
      _looper.cancelArm(channel: channel);
      return;
    }
    final track = _trackAt(channel);
    if (track?.state == TrackState.stopped) _playSongSection(channel);
  }

  /// Whether a section other than the first sounding one, which a request on
  /// [channel] would wait on, is capturing (#1323): the engine then refuses
  /// the request.
  bool _captureBesideSource(int channel) {
    final sounding = _tracks.where(
      (t) =>
          t.channel != channel &&
          _l.isSection(t.channel) &&
          (t.isRunning || t.state == TrackState.recording),
    );
    return sounding.skip(1).any((t) => t.isCapturing);
  }

  /// Song's Mute mode (#1323): a track press toggles that section's mute and
  /// nothing else — it starts, stops and queues nothing, as on the Looper X.
  void _songMuteTrackPressed(int channel) {
    final track = _trackAt(channel);
    // A mute ends a capture, so a capturing section keeps its pass.
    if (track == null || !track.hasContent || track.isCapturing) return;
    _setTrackMute(muted: !_looper.trackMuted(channel), channel: channel);
  }

  /// Mute mode: while parked, toggle resume membership (arming a muted track
  /// unmutes it so it reads green). While running, a live track toggles its
  /// mute — muting the last audible one parks everything with an empty
  /// resume set (Rec/Play then brings back ALL content) — and a track out of
  /// the mix joins it (un-exclude, unmute, play).
  void _muteTrackPressed(int channel) {
    // Band: a press on the section waiting to follow the sounding one
    // cancels its request, a waiting Record on an empty section included
    // (#1323).
    if (_l.isSection(channel) && _l.songWaitingSection == channel) {
      _looper.cancelArm(channel: channel);
      return;
    }
    final track = _trackAt(channel);
    if (!_playable(track)) return;
    final t = track!;
    if (isParked(_l)) {
      if (!state.parkedResume.contains(channel) && t.muted) {
        if (!_setTrackMute(muted: false, channel: channel).isOk) return;
      }
      final next = {...state.parkedResume};
      if (!next.remove(channel)) {
        // Band resumes its rhythm tracks and one section (#1323): one that
        // joins replaces the one already there, so the parked LEDs show
        // what Rec/Play will start.
        if (_l.isSection(channel)) next.removeWhere(_l.isSection);
        next.add(channel);
      }
      emit(state.copyWith(parkedResume: next));
      return;
    }
    final live =
        armedTracks(_l, state).contains(channel) &&
        t.state == TrackState.playing;
    if (live) {
      final muting = !_looper.trackMuted(channel);
      if (!_setTrackMute(muted: muting, channel: channel).isOk) return;
      if (muting && !_l.othersHeard(channel)) {
        // Muting the last audible track parks the loop with nothing latched:
        // the next Rec/Play resumes the whole content set.
        for (final c in _running()) {
          _looper.stopTrack(channel: c);
        }
        emit(state.copyWith(parkedResume: const <int>{}));
      }
    } else {
      // A Band section the engine would refuse keeps its mute (#1323).
      if (_l.isSection(channel) && _captureBesideSource(channel)) return;
      if (!_setTrackMute(muted: false, channel: channel).isOk) return;
      // Joining is the explicit un-exclude.
      if (state.excluded.contains(channel)) {
        emit(state.copyWith(excluded: {...state.excluded}..remove(channel)));
      }
      // One that already runs or waits to start only needed its mute. A heard
      // one that waits to start is called off.
      if (_l.playCallsOff(channel) && (t.muted || !t.waitsToStart)) return;
      _startTrack(channel);
    }
  }

  // ---------------------------------------------------------------------------
  // FX mode (Track-stage chains)
  // ---------------------------------------------------------------------------

  /// Toggles track [channel]'s Track-stage chain (FX mode's track-button
  /// action, shared with the keyboard's digit keys).
  ///
  /// Per-CHAIN, not per-effect: a stomp is a whole-chain bypass (R15,
  /// "disabled == dry through the bus"); per-effect bits and remapped
  /// bindings are a later part.
  void toggleTrackChain(int channel) {
    if (channel < 0 || channel >= _channelCount) return;
    final address = FxAddress(stage: FxStage.track, index: channel);
    final chains = _looper.chainsWith(address);
    bool waits(FxAddress at) => _chainSwitch(at) && _looper.fxChainHeld(at);
    // One held off for room reads off, so a press asks for on.
    final enabled = !chains.any((at) => _chainSwitch(at) && !waits(at));
    _setTrackChain(channel, enabled: enabled);
    if (enabled && chains.any(waits)) {
      _reportFxRefusal(_switchRefusal(FxChainTarget(address)));
    }
  }

  /// The chain's own remembered switch.
  bool _chainSwitch(FxAddress address) => address.stage == FxStage.track
      ? _looper.trackChainEnabled(address.index)
      : _looper.chainEnabledAt(address) ?? true;

  /// Flips Track-stage chains across every channel, ASYMMETRICALLY on empties:
  /// the [ControlCommand.trackFxOff] and [ControlCommand.trackFxOn] commands
  /// (the former FX-mode Stop panic and its hold, #1229). "On" is
  /// deliberately "all on" rather than a restore of an earlier pattern:
  /// eyes-free on a dark stage, a known end state beats one the performer has
  /// to remember.
  ///
  /// Disabling skips a track with no chain: its flag says nothing audible
  /// either way, and writing it would persist a bypass the boot restore
  /// replays forever, silently muting the effects the user adds to that track
  /// later. Skipping also keeps one Stop stomp proportional to the rig — the
  /// repository re-snapshots the engine and re-emits per call, so sweeping all
  /// eight channels cost eight engine snapshots, pedal frames and settings
  /// writes for a rig that usually has one or two chains.
  ///
  /// ENABLING sweeps everything, empties included. Clearing a bypass is always
  /// safe, and a chain-less track can genuinely be carrying a stale one — the
  /// FX dock can disable a chain and then empty it — which is exactly the
  /// silent-dry state this command exists to undo. An "all on" that could not
  /// reach it would leave the only pedal-side cure unreachable.
  bool _sweepTrackChains({required bool enabled}) {
    var accepted = false;
    for (var channel = 0; channel < _channelCount; channel++) {
      final own = FxAddress(stage: FxStage.track, index: channel);
      if (!enabled &&
          _looper.trackEffects(channel).isEmpty &&
          _looper.chainsWith(own).every((at) => at == own)) {
        continue;
      }
      accepted = _setTrackChain(channel, enabled: enabled) || accepted;
    }
    return accepted;
  }

  /// Applies explicit intent to every chain of a track's effects
  /// ([FxBindingResolver.chainsSwitchedWith]) and persists each confirmed
  /// envelope.
  ///
  /// Reads the repository's remembered intent rather than the polled
  /// [LooperState]: chain-enabled is set synchronously here (no engine
  /// round-trip), so two fast stomps must not both see the same pre-poll
  /// value. The LEDs still follow the polled snapshot, exactly like mute.
  bool _setTrackChain(int channel, {required bool enabled}) {
    final own = FxAddress(stage: FxStage.track, index: channel);
    var accepted = false;
    for (final at in _looper.chainsSwitchedWith(own, enabled: enabled)) {
      accepted = _setChain(at, enabled: enabled) || accepted;
    }
    return accepted;
  }

  bool _setChain(FxAddress address, {required bool enabled}) {
    final held = enabled && _looper.fxChainHeld(address);
    if (!held && _chainSwitch(address) == enabled) {
      final hasHeldIntent =
          (_activationHolders[FxChainTarget(address)]?.keys ?? const <Object>[])
              .any((key) => key is! (Symbol, Object));
      if (!hasHeldIntent) return false;
    } else if (!_looper.setChainEnabledAt(address, enabled: enabled).isOk) {
      return false;
    }
    _fxPersistence.ordinaryChain(address, enabled: enabled);
    unawaited(
      saveFxOwner(
        settings: _settings,
        projection: _fxPersistence,
        address: address,
      ),
    );
    return true;
  }

  // ---------------------------------------------------------------------------
  // Clear-all / undo / redo / encoder
  // ---------------------------------------------------------------------------

  /// The whole-rig reset, unified across surfaces: every track holding
  /// content OR a redo history is cleared and re-armed (unmuted, persisted),
  /// and the overlay returns home (record mode, cursor 0). Undone-to-empty
  /// tracks must be included — only clear wipes their resurrect path, and the
  /// master grid resets once everything is empty.
  ///
  /// With nothing to clear it does nothing, the mode included. While the audio
  /// starts, or while a press just before it is on its way in, it waits and
  /// then clears ([LooperRepository.clearAllReady]). While a session opens it
  /// is refused, since a held press could erase the session that opens.
  void clearAll() => _clearAllAndReport();

  /// A Clear all that is not an assignment, which says a refusal itself.
  bool _clearAllAndReport() {
    final noticed = _ownNotices;
    final accepted = _requestClearAll();
    if (!accepted && _ownNotices == noticed) {
      _reportAssignedAction(_clearAllAction, _looper.sessionRevision);
    }
    return accepted;
  }

  static const _clearAllAction = CommandAction(ControlCommand.clearAll);

  bool _clearAllWaiting = false;

  /// Whether the press is accepted. One that waits is: the wait can last the
  /// audio's start, and the queue MIDI and CTRL controls share runs on. It
  /// says a refusal itself when it ends in one.
  bool _requestClearAll() {
    if (_fxPersistence.sessionTransitionActive) {
      return _refuseClearAllForSession();
    }
    final ready = _looper.clearAllReady;
    if (ready == null) return _clearAllNow();
    if (!_clearAllWaiting) {
      _clearAllWaiting = true;
      unawaited(_clearAllWhen(ready, _looper.sessionRevision));
    }
    return true;
  }

  Future<void> _clearAllWhen(Future<bool> ready, int session) async {
    final clear = await ready;
    _clearAllWaiting = false;
    if (isClosed || _closing) return;
    if (_fxPersistence.sessionTransitionActive) {
      _refuseClearAllForSession();
    } else if (!clear || !_clearAllNow()) {
      _reportAssignedAction(_clearAllAction, session);
    }
  }

  bool _refuseClearAllForSession() {
    _ownNotices++;
    emit(
      state.copyWith(
        clearAllSessionRefusals: state.clearAllSessionRefusals + 1,
      ),
    );
    return false;
  }

  /// Whether the rig is clear: it was cleared, or held nothing.
  bool _clearAllNow() {
    // Whether any track we cleared held content: only a content clear leaves a
    // restore point behind (an undone-to-empty redo-only track's does not), so
    // this is the gate on offering whole-rig undo below.
    var restorable = false;
    final cleared = <int>[];
    // Read from the engine, not the last poll, which can predate a take that
    // began since.
    final tracks = _looper.state.tracks;
    for (final track in tracks) {
      if (!clearable(track)) continue;
      if (track.hasContent || track.isCapturing) restorable = true;
      cleared.add(track.channel);
    }
    // One grouped edit (accepted design, slice 2): the repository remembers
    // the group, so the next Undo on any member restores every member.
    // An empty one still withdraws an Undo waiting for its restore point.
    final result = _looper.clearAll(cleared);
    if (cleared.isEmpty) return true;
    if (!result.isOk) return false;
    for (final channel in cleared) {
      _setTrackMute(muted: false, channel: channel);
    }
    // Clear-all lands home without [setMode], so it leaves the Tuner itself:
    // otherwise the detector stays armed and the tuned input muted.
    if (state.mode == InteractionMode.tuner) _leaveTuner();
    _dropBounceRun();
    _tracksMode = _footReturn = InteractionMode.record;
    emit(
      // The selected track and the tracks' bank stay as they were (#1960); a
      // foot mode's page is dropped, as on any exit.
      state
          .entering(InteractionMode.record)
          .copyWith(
            // Offer whole-rig undo only when a cleared take can actually come
            // back: bump the pulse so a surface (the tracks view's toast) can
            // react. Derived, not remembered — [undoClearAll] re-reads live
            // `clearRestore` — so the pulse only needs to say "a content
            // clear-all just happened".
            clearAllPulse: restorable ? state.clearAllPulse + 1 : null,
          ),
    );
    // The clear may be a state no-op (already home) while the held-LED bit
    // still needs to reach the wire.
    _pushProjected();
    return true;
  }

  /// Whole-rig recovery from a clear-all: undoes every track that still holds
  /// a clear restore point ([Track.clearRestore]), putting its erased take
  /// back — with the layers, FX chains and mutes the repository snapshotted
  /// and re-persists per channel.
  ///
  /// Derived from the live snapshot, never a remembered set: a restore point
  /// the engine has already retired (a fresh take overwrote the cleared slot,
  /// or a take redefined the master grid) is simply not in the set, so this
  /// never resurrects a track the engine let go, and it does the right thing
  /// in the partial case (clear-all, then a new take on one track →
  /// undo-clear-all restores the others and leaves the fresh take alone). A
  /// no-op when nothing is pending — the toast never shows and ⌘⇧C is inert.
  ///
  /// Emits nothing mode-related: unlike [clearAll] it does not re-home the
  /// overlay — the user is recovering the rig they had, cursor and mode
  /// included.
  void undoClearAll() => _looper.undoClearAll();

  /// Undoes the latest overdub pass on [channel] (per-layer all the way
  /// down; past the base recording the track empties, redo-ably).
  void undo(int channel) => _looper.undo(channel: channel);

  /// Redoes the last undone layer on [channel] (including resurrecting an
  /// undone-to-empty track).
  void redo(int channel) => _redo(channel);

  /// Admits a screen contact into the same ledger as physical pedals.
  /// Its originating token also qualifies release and cancellation.
  void footMixerPressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.mixer || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the screen contact that was admitted may complete this gesture.
  void footMixerReleased(PedalButton button, Object contact) =>
      _handleEvent(ButtonReleased(button), contact: contact);

  /// Accessible semantic activation uses the same role as timed contacts.
  void activateFootMixerPedal(PedalButton button, {bool hold = false}) {
    if (!_mixerEditable) return;
    final role = FootMixerProjection.pedalRoles[button]!;
    final action = hold ? role.hold : role.press;
    if (action != null) _dispatchMixerAction(action, role.slot);
  }

  /// Cancels an abandoned screen contact without dispatching its short action.
  void footMixerCancelled(PedalButton button, Object contact) {
    if (isClosed ||
        _inputRetired ||
        !identical(_pressedButtons[button], contact)) {
      return;
    }
    _systemGesture(button)?.cancel();
    _pressedButtons.remove(button);
    _pushProjected();
  }

  /// Admits a screen contact on the Fade surface into the shared ledger.
  void footFadePressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.fade || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Fade gesture.
  void footFadeReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Fade contact without its short action.
  void footFadeCancelled(PedalButton button, Object contact) =>
      footMixerCancelled(button, contact);

  /// Accessible semantic activation uses the same Fade role as contacts.
  void activateFootFadePedal(PedalButton button, {bool hold = false}) {
    if (!_fadeEditable) return;
    final role = FootFadeProjection.pedalRoles[button]!;
    final action = hold ? role.hold : role.press;
    if (action != null) _dispatchFadeAction(action, role.slot);
  }

  /// Admits a screen contact on the FX face into the shared ledger.
  void footFxPressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.fx || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its FX gesture.
  void footFxReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned FX contact without its short action. A held
  /// momentary is still restored: a contact that leaves can never strand a
  /// target on (B1).
  void footFxCancelled(PedalButton button, Object contact) {
    if (isClosed ||
        _inputRetired ||
        !identical(_pressedButtons[button], contact)) {
      return;
    }
    _systemGesture(button)?.cancel();
    _bindingGestures[button]?.cancel();
    _pressedButtons.remove(button);
    _releaseBinding(button);
    _pushProjected();
  }

  /// The FX face as it was when its assignments opened over Inputs.
  ({FootMixerSelection view, int bank})? _fxBeforeAssigning;

  /// Whether the page that assigns FX mode's pedals is open.
  bool _assigningFx = false;

  /// The page that assigns FX mode's pedals opened. It edits a bank of
  /// assignments, and Bank has to turn it, so FX mode shows Tracks there, on
  /// the bank whose assignments were in use.
  void beginFxAssigning() {
    if (isClosed) return;
    _assigningFx = true;
    final view = state.footFx;
    if (state.mode != InteractionMode.fx ||
        view.domain != FootMixerDomain.inputs) {
      return;
    }
    _fxBeforeAssigning = (view: view, bank: state.activeBank);
    final bank = view.page < ControlState.bankCount
        ? view.page
        : state.activeBank;
    emit(state.viewing(bank).copyWith(footFx: const FootMixerSelection()));
  }

  /// That page closed: FX mode is back where it was opened from, or on the
  /// last page of inputs there is now.
  void endFxAssigning() {
    _assigningFx = false;
    final before = _fxBeforeAssigning;
    _fxBeforeAssigning = null;
    if (before == null ||
        state.mode != InteractionMode.fx ||
        _closing ||
        isClosed) {
      return;
    }
    final domain = before.view.domain;
    final pages = footMixerPages(footMixerChannels(_l, domain).length);
    emit(
      state
          .viewing(before.bank)
          .copyWith(
            footFx: FootMixerSelection(
              domain: domain,
              page: before.view.page.clamp(0, pages - 1),
            ),
          ),
    );
  }

  /// Turns the FX face to the next four tracks or inputs. Paging inputs
  /// leaves the bank of tracks where it is.
  void nextFootFxPage() {
    if (state.mode != InteractionMode.fx || isClosed) return;
    final view = state.footFx;
    if (view.domain == FootMixerDomain.tracks) {
      toggleBank();
      return;
    }
    final pages = footMixerPages(footMixerChannels(_l, view.domain).length);
    emit(
      state.copyWith(
        footFx: FootMixerSelection(
          domain: view.domain,
          page: (view.page + 1) % pages,
        ),
      ),
    );
  }

  /// Switches the FX face between tracks and inputs, from the first page of
  /// inputs or the bank of tracks that was in view. Not while its pedals are
  /// being assigned ([beginFxAssigning]).
  void switchFootFxDomain() {
    if (state.mode != InteractionMode.fx || _assigningFx || isClosed) return;
    emit(
      state.copyWith(
        footFx: FootMixerSelection(
          domain: state.footFx.domain == FootMixerDomain.tracks
              ? FootMixerDomain.inputs
              : FootMixerDomain.tracks,
        ),
      ),
    );
  }

  /// Accessible semantic activation: a whole press-and-release of [button]
  /// on the FX face, or its Hold when [hold] is set.
  void activateFootFxPedal(PedalButton button, {bool hold = false}) {
    if (state.mode != InteractionMode.fx || isClosed || _takeLocked()) return;
    if (button == PedalButton.mode) {
      exitMode();
      return;
    }
    if (button == PedalButton.bank) {
      if (hold) {
        switchFootFxDomain();
      } else {
        nextFootFxPage();
      }
      return;
    }
    // Rec/Play, Stop and Undo keep their jobs (FxPedals); Undo's Hold is
    // Redo, as on the pedal.
    switch (button) {
      case PedalButton.recPlay:
        if (!hold) recPlay();
        return;
      case PedalButton.stop:
        if (!hold) stop();
        return;
      case PedalButton.undo:
        if (hold) {
          _redo(state.cursor);
        } else {
          undo(state.cursor);
        }
        return;
      case _:
        break;
    }
    final binding = _fxBinding(button);
    if (binding == null) {
      if (!hold &&
          state.footFx.domain == FootMixerDomain.tracks &&
          PedalBindingKey.trackButtons.contains(button)) {
        toggleTrackChain(state.bankBaseChannel + _trackIndex(button));
      }
      return;
    }
    if (hold ? !binding.hasHold : _overEmptyInput(button)) return;
    final behavior = hold ? binding.holdBehavior : binding.behavior;
    // A semantic activation has no contact to hold a momentary down, so it
    // acts as press-and-release: a momentary is a no-op, as it would be for
    // a foot that lifts at once.
    if (behavior == BindingBehavior.momentary) return;
    _pressBinding(binding, hold: hold);
  }

  /// Admits a screen contact on the Reverse surface into the shared ledger.
  void footReversePressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.reverse || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Reverse contact.
  void footReverseReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Reverse contact.
  void footReverseCancelled(PedalButton button, Object contact) =>
      footMixerCancelled(button, contact);

  /// Accessible semantic activation uses the same Reverse role as contacts.
  void activateFootReversePedal(PedalButton button) {
    final role = FootReverseProjection.pedalRoles[button]!;
    if (role.press != FootReverseAction.exit && !_reverseEditable) return;
    _dispatchReverseAction(role.press, role.slot);
  }

  /// Turns the recorded track in visible [slot] of the current bank around.
  Future<void> toggleFootReverseTrack(int slot) async {
    if (!_reverseEditable || slot < 0 || slot >= 4) return;
    await _toggleReverseChannel(state.activeBank * 4 + slot);
  }

  /// Turns recorded track [channel] around from the edit panel's Mix tab,
  /// in any mode.
  Future<void> toggleTrackReverse(int channel) async {
    if (!_reverseAllowed) return;
    // The Mix tab's Reverse: its refusal is shown whatever mode the foot
    // is in.
    await _toggleReverseChannel(channel, anyMode: true);
  }

  Future<void> _toggleReverseChannel(
    int channel, {
    bool anyMode = false,
  }) async {
    if (!_reverseAllowed || channel < 0 || channel >= 8) return;
    // An empty track has no direction: nothing to report. A recorded track
    // that is busy is refused with the notice, like any other refusal.
    final projection = _footReverseActions.project(bank: state.activeBank);
    if (!projection.tracks[channel].recorded) return;
    final visit = _surfaceVisit;
    final session = _looper.sessionRevision;
    final result = await _footReverseActions.toggle(channel);
    if (!result.isOk) {
      _reportReverseFailure(visit, session, anyMode: anyMode);
    }
  }

  /// Admits a screen contact on the Speed surface into the shared ledger.
  void footSpeedPressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.speed || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Speed contact.
  void footSpeedReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Speed contact.
  void footSpeedCancelled(PedalButton button, Object contact) =>
      footMixerCancelled(button, contact);

  /// Accessible semantic activation uses the same Speed role as contacts.
  void activateFootSpeedPedal(PedalButton button) {
    final role = FootSpeedProjection.pedalRoles[button]!;
    if (role.press != FootSpeedAction.exit && !_speedEditable) return;
    _dispatchSpeedAction(role);
  }

  /// Admits a screen contact on the Transpose surface into the shared ledger.
  void footTransposePressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.transpose || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Transpose gesture.
  void footTransposeReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Transpose contact without its short action.
  void footTransposeCancelled(PedalButton button, Object contact) =>
      footMixerCancelled(button, contact);

  /// Accessible semantic activation uses the same Transpose role as
  /// contacts.
  void activateFootTransposePedal(PedalButton button, {bool hold = false}) {
    final role = FootTransposeProjection.pedalRoles[button]!;
    if (role.press != FootTransposeAction.exit && !_transposeEditable) return;
    final action = hold ? role.hold : role.press;
    if (action != null) _dispatchTransposeAction(action, role.slot);
  }

  /// Admits a screen contact on the Quantize surface into the shared ledger.
  void footQuantizePressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.quantize || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Quantize gesture.
  void footQuantizeReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Quantize contact without its short action.
  void footQuantizeCancelled(PedalButton button, Object contact) =>
      footMixerCancelled(button, contact);

  /// Accessible semantic activation uses the same Quantize role as contacts.
  void activateFootQuantizePedal(PedalButton button, {bool hold = false}) {
    final role = FootQuantizeProjection.pedalRoles[button]!;
    if (role.press != FootQuantizeAction.exit && !_quantizeEditable) return;
    final action = hold ? role.hold : role.press;
    if (action != null) _dispatchQuantizeAction(action, role.slot);
  }

  /// Admits a screen contact on the Tempo surface into the shared ledger.
  void footTempoPressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.tempo || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Tempo gesture.
  void footTempoReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Tempo contact without its short action.
  void footTempoCancelled(PedalButton button, Object contact) =>
      footMixerCancelled(button, contact);

  /// Accessible semantic activation uses the same Tempo role as contacts.
  void activateFootTempoPedal(PedalButton button, {bool hold = false}) {
    final role = FootTempoProjection.pedalRoles[button]!;
    if (role.press != FootTempoAction.exit && !_tempoEditable) return;
    final action = hold ? role.hold : role.press;
    if (action != null) _dispatchTempoAction(action);
  }

  /// Admits a screen contact on the Bounce surface into the shared ledger.
  void footBouncePressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.bounce || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Bounce gesture.
  void footBounceReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Bounce contact.
  void footBounceCancelled(PedalButton button, Object contact) =>
      footMixerCancelled(button, contact);

  /// Accessible semantic activation: [button]'s press, or its Hold.
  void activateFootBouncePedal(PedalButton button, {bool hold = false}) =>
      _dispatchBounce(button, hold: hold);

  /// Sets the Bounce's length to [bars] whole bars, or to the sources'
  /// common cycle with null.
  void setFootBounceLength(int? bars) {
    if (!_bounceEditable) return;
    final bounce = state.footBounce;
    if (bounce.step != FootBounceStep.sources) return;
    _showBounce(
      bounce.copyWith(
        render: bounce.render.copyWith(
          lengthBars: bars,
          clearLength: bars == null,
        ),
      ),
    );
  }

  /// Admits a screen contact on the Backing face into the shared ledger.
  void footBackingPressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.backing || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Backing gesture.
  void footBackingReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Backing contact without its action.
  void footBackingCancelled(PedalButton button, Object contact) =>
      footTunerCancelled(button, contact);

  /// Accessible semantic activation: [button]'s press, or its Hold.
  void activateFootBackingPedal(PedalButton button, {bool hold = false}) =>
      _dispatchBacking(button, hold: hold);

  /// Admits a screen contact on the Custom face into the shared ledger.
  void footCustomPressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.custom || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Custom gesture.
  void footCustomReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Custom contact without its short action.
  void footCustomCancelled(PedalButton button, Object contact) {
    if (isClosed ||
        _inputRetired ||
        !identical(_pressedButtons[button], contact)) {
      return;
    }
    _bindingGestures[button]?.cancel();
    _pressedButtons.remove(button);
    _letGoButton(button);
    _pushProjected();
  }

  /// Accessible semantic activation: [button]'s Press, or its Hold when
  /// [hold] is set, as the foot would run it.
  void activateFootCustomPedal(PedalButton button, {bool hold = false}) {
    if (state.mode != InteractionMode.custom || isClosed || _takeLocked()) {
      return;
    }
    switch (button) {
      case PedalButton.mode:
        exitMode();
      case PedalButton.bank:
        if (!hold) toggleBank();
      case PedalButton.recPlay ||
          PedalButton.stop ||
          PedalButton.undo ||
          PedalButton.clear ||
          PedalButton.track1 ||
          PedalButton.track2 ||
          PedalButton.track3 ||
          PedalButton.track4:
        _fireCustomAction(button, hold: hold);
        // This activation is a whole press, with no release to follow.
        _letGoButton(button);
    }
  }

  /// Hands over the session catalogue the Sessions face draws (#1910): the
  /// app calls this whenever the session layer's catalogue, open session or
  /// failure count changes. An Open asked from the face settles here: the
  /// face closes when its session is the open one, and gives its switches
  /// back when the Open failed.
  void setSessionCatalogue(FootSessionCatalogue catalogue) =>
      _onSessionCatalogue(catalogue);

  /// Admits a screen contact on the Sessions face into the shared ledger.
  void footSessionsPressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.sessions || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Sessions gesture.
  void footSessionsReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Sessions contact without its action.
  void footSessionsCancelled(PedalButton button, Object contact) =>
      footTunerCancelled(button, contact);

  /// Accessible semantic activation: [button]'s press, or its Hold (Clear
  /// starts a new session) when [hold] is set.
  void activateFootSessionsPedal(PedalButton button, {bool hold = false}) =>
      _activateSessionsPedal(button, hold: hold);

  /// Admits a screen contact on the Tuner face into the shared ledger.
  void footTunerPressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.tuner || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Tuner gesture.
  void footTunerReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Tuner contact without its short action.
  void footTunerCancelled(PedalButton button, Object contact) {
    if (isClosed ||
        _inputRetired ||
        !identical(_pressedButtons[button], contact)) {
      return;
    }
    _systemGesture(button)?.cancel();
    _trackHoldGestures[button]?.cancel();
    _pressedButtons.remove(button);
    _pushProjected();
  }

  /// Accessible semantic activation: [button]'s press, or its Hold (Undo
  /// and Clear reset the reference) when [hold] is set.
  void activateFootTunerPedal(PedalButton button, {bool hold = false}) {
    if (state.mode != InteractionMode.tuner || isClosed) return;
    final pedal = _tunerProjection()[button];
    if (pedal.role == FootTunerRole.exit) {
      exitMode();
      return;
    }
    if (!_tunerEditable || !pedal.available) return;
    switch (pedal.role) {
      case FootTunerRole.referenceDown || FootTunerRole.referenceUp:
        unawaited(
          hold
              ? _resetTunerReference()
              : _stepTunerReference(
                  pedal.role == FootTunerRole.referenceUp ? 1 : -1,
                ),
        );
      case FootTunerRole.input ||
          FootTunerRole.mute ||
          FootTunerRole.nextPage ||
          FootTunerRole.exit ||
          FootTunerRole.none:
        if (!hold) _dispatchTunerAction(pedal);
    }
  }

  /// Admits a screen contact on the Peel surface into the shared ledger.
  void footPeelPressed(PedalButton button, Object contact) {
    if (state.mode != InteractionMode.peel || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Peel contact.
  void footPeelReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Peel contact.
  void footPeelCancelled(PedalButton button, Object contact) =>
      footMixerCancelled(button, contact);

  /// Accessible semantic activation uses the same Peel role as contacts.
  void activateFootPeelPedal(PedalButton button) {
    final role = FootPeelProjection.pedalRoles[button]!;
    if (role.press != FootPeelAction.exit && !_peelEditable) return;
    _dispatchPeelAction(role.press, role.slot);
  }

  /// Brings back the last layer peeled on this visit, as the Undo pedal does,
  /// and answers through [onUndone] when one came back.
  void undoPeel({required void Function() onUndone}) {
    if (_peelEditable && _undoPeel()) onUndone();
  }

  /// Removes the newest overdub layer of the track in visible [slot] of the
  /// current bank. An empty track has nothing to peel and stays silent, as
  /// on Fade and Reverse; a recorded track that removes nothing says why.
  void peelFootPeelTrack(int slot) {
    if (!_peelEditable || slot < 0 || slot >= 4) return;
    final channel = state.activeBank * 4 + slot;
    final refusal = _peel(channel);
    if (refusal != null && refusal != FootPeelRefusal.empty) {
      _reportPeelRefusal(refusal);
    }
  }

  /// Admits a screen contact on the Multiply / Divide surface into the
  /// shared ledger.
  void footLengthPressed(PedalButton button, Object contact) {
    if (!state.mode.isLength || isClosed) return;
    _handleEvent(ButtonPressed(button), contact: contact);
  }

  /// Only the admitted screen contact may complete its Multiply / Divide
  /// contact.
  void footLengthReleased(PedalButton button, Object contact) =>
      footMixerReleased(button, contact);

  /// Cancels an abandoned Multiply / Divide contact.
  void footLengthCancelled(PedalButton button, Object contact) =>
      footMixerCancelled(button, contact);

  /// Accessible semantic activation uses the same Multiply / Divide role as
  /// contacts.
  void activateFootLengthPedal(PedalButton button) {
    final role = _lengthRole(button);
    if (role.press != FootLengthAction.exit && !_lengthEditable) return;
    _dispatchLengthAction(role.press, role.slot);
  }

  /// Accessible semantic hold: the role's hold action (Divide's Undo), or
  /// nothing for a role without one.
  void holdFootLengthPedal(PedalButton button) {
    final hold = _lengthRole(button).hold;
    if (hold == null || !_lengthEditable) return;
    _dispatchLengthAction(hold, null);
  }

  /// Fades the recorded track in visible [slot] of the current bank.
  Future<void> toggleFootFadeTrack(int slot) async {
    final fade = _footFadeActions;
    if (!_fadeEditable || slot < 0 || slot >= 4) return;
    // An empty track is unavailable, not a failure: nothing to report.
    final projection = fade.project(state.footFade, bank: state.activeBank);
    if (!projection.trackAt(slot).available) return;
    final visit = _surfaceVisit;
    final session = _looper.sessionRevision;
    final result = await fade.toggle(projection.channelAt(slot));
    if (!result.isOk) _reportFadeFailure(visit, session);
  }

  /// Selects the recorded track in visible [slot] as the time target.
  void selectFootFadeTrackTime(int slot) {
    final fade = _footFadeActions;
    if (!_fadeEditable) return;
    emit(
      state.copyWith(
        footFade: fade.selectTrackTime(
          state.footFade,
          slot,
          bank: state.activeBank,
        ),
      ),
    );
  }

  /// Selects the shared Default as the time target.
  void selectFootFadeDefault() {
    if (!_fadeEditable) return;
    emit(state.copyWith(footFade: const FootFadeSelection()));
  }

  /// Shortens (negative) or lengthens the selected duration by [steps].
  Future<void> stepFootFadeTime(int steps) async {
    final fade = _footFadeActions;
    if (!_fadeEditable) return;
    await _footFadeTimeEdit(() => fade.step(state.footFade, steps));
  }

  /// A track inherits Default again; Default returns to one pass, or
  /// four seconds.
  Future<void> resetFootFadeTime() async {
    final fade = _footFadeActions;
    if (!_fadeEditable) return;
    await _footFadeTimeEdit(() => fade.reset(state.footFade));
  }

  /// Counts the fade times in the other unit, loop passes or seconds.
  Future<void> switchFootFadeUnit() async {
    final fade = _footFadeActions;
    if (!_fadeEditable) return;
    await _footFadeTimeEdit(fade.switchUnit);
  }

  // Storage failures already reach the Fade settings notice; this only keeps
  // a refused edit from escaping as an unhandled error.
  Future<void> _footFadeTimeEdit(Future<void> Function() edit) async {
    try {
      await edit();
    } on Object catch (error, stack) {
      if (!isClosed) addError(error, stack);
    }
  }

  /// Selects the Mixer source without changing the transport cursor or bank.
  void selectFootMixerDomain(FootMixerDomain domain) {
    if (!_mixerEditable || domain == state.footMixer.domain) return;
    _cancelSurfaceHolds();
    emit(state.copyWith(footMixer: _footMixerActions.domain(domain)));
  }

  /// Selects one available visible channel; repeated selection is harmless.
  void selectFootMixerSlot(int slot) {
    if (!_mixerEditable || slot < 0 || slot >= 4) return;
    emit(
      state.copyWith(
        footMixer: _footMixerActions.select(state.footMixer, slot),
      ),
    );
  }

  /// Advances the local page, selecting its first available channel.
  void nextFootMixerPage() {
    if (!_mixerEditable) return;
    emit(
      state.copyWith(footMixer: _footMixerActions.nextPage(state.footMixer)),
    );
  }

  /// Adds a relative gain step through the shared transaction owner.
  Future<void> stepFootMixerGain(int direction) async {
    if (!_mixerEditable) return;
    await _footMixerActions.step(state.footMixer, direction);
  }

  /// Resets only the selected gain to unity.
  Future<void> resetFootMixerGain() async {
    if (!_mixerEditable) return;
    await _footMixerActions.reset(state.footMixer);
  }

  /// Toggles selected mute, or the slot resolved when a pedal hold fires.
  Future<void> toggleFootMixerMute([int? slot]) async {
    if (!_mixerEditable) return;
    final visit = _surfaceVisit;
    final session = _looper.sessionRevision;
    final generation = _looper.mixGeneration;
    await _footMixerActions.toggleMute(
      state.footMixer,
      slot: slot,
      onError: (error, stack) {
        if (isClosed) return;
        addError(error, stack);
        if (identical(visit, _surfaceVisit) &&
            state.mode == InteractionMode.mixer &&
            _looper.sessionRevision == session &&
            _looper.mixGeneration == generation) {
          emit(state.copyWith(footMixerFailure: state.footMixerFailure + 1));
        }
      },
    );
  }

  /// An encoder turn of [delta] detents: the selected level in foot Mixer, the
  /// selected time in Fade, the selected tracks' amount in Quantize, the A4
  /// reference in the Tuner, and the master output gain everywhere else.
  void encoderTurned(int delta) {
    _trace('encoder $delta');
    // A stage turn only: with a page or dialog open (the power-off dialog
    // included) EncoderNavigation moves focus instead. Stops once the flush
    // suspends input.
    if (_inputRetired || _inputLocked() || _controlInputSuspended) return;
    if (state.mode == InteractionMode.mixer) {
      for (var step = 0; step < delta.abs(); step++) {
        unawaited(stepFootMixerGain(delta.sign));
      }
      return;
    }
    if (state.mode == InteractionMode.fade) {
      unawaited(stepFootFadeTime(delta));
      return;
    }
    if (state.mode == InteractionMode.quantize) {
      _turnQuantizeAmount(delta);
      return;
    }
    if (state.mode == InteractionMode.tuner) {
      if (_tunerEditable) unawaited(_turnTunerReference(delta));
      return;
    }
    final value = (_masterGain + delta * _encoderStep).clamp(0.0, 1.0);
    if (_looper.setMasterGain(value).isOk) {
      _masterGain = value;
      _onOrdinaryFxWrite(const MasterGainTarget(), value);
    }
    // Push a fresh frame so the pedal ring reflects the new gain (the volume
    // meter is driven by the frame value, not a local echo).
    _pushProjected();
  }

  // ---------------------------------------------------------------------------
  // Inbound pedal events -> the same intent methods (via PedalRepository)
  // ---------------------------------------------------------------------------

  void _handleEvent(PedalEvent event, {Object? contact}) {
    if (_inputRetired) return;
    final owner = contact ?? _physicalContact;
    if (_floorPick case (owner: _, :final onPick)?) {
      if (event case ButtonPressed(:final button)) onPick(button);
      return;
    }
    switch (event) {
      case ButtonPressed(:final button):
        _onPress(button, owner);
        _pushProjected();
      case ButtonReleased(:final button):
        if (!identical(_pressedButtons[button], owner)) break;
        _pressedButtons.remove(button);
        if (button == PedalButton.clear) _onClearRelease();
        if (_takeLocked()) {
          _systemGesture(button)?.cancel();
          _bindingGestures[button]?.cancel();
        } else {
          _systemGesture(button)?.release();
          _bindingGestures[button]?.release();
        }
        _letGoButton(button);
        // Unconditional: a momentary is keyed to the button, so this finds
        // the held one (if any) whatever else that button's release did.
        _releaseBinding(button);
        _pushProjected();
      case EncoderDelta():
      case EncoderPressed():
      case EncoderReleased():
        // The encoder belongs to EncoderNavigation, the one owner of what a
        // turn or press means: on the stage it calls [encoderTurned]; over a
        // page it drives focus (#1276). Nothing to do on this path.
        break;
      case CtrlChanged():
        // The CTRL jacks are assignable controls, not transport: they reach
        // the looper through ControllerRepository's bindings, which
        // ConsoleCtrlSource feeds. Nothing to do on this path.
        break;
    }
  }

  _HoldGesture? _systemGesture(PedalButton button) => switch (button) {
    PedalButton.undo => _undoGesture,
    PedalButton.mode => _modeGesture,
    PedalButton.bank => _bankGesture,
    PedalButton.recPlay => _recordHoldGesture,
    PedalButton.stop => _stopGesture,
    _ => _trackHoldGestures[button],
  };

  void _onPress(PedalButton button, Object owner) {
    if (_takeLocked()) return;
    if (_pendingRestore.any((key) => key.button == button)) return;
    if (_pressedButtons.containsKey(button)) return;
    _pressedButtons[button] = owner;
    _trace(
      'press ${button.name}  [mode=${state.mode.name} '
      'cursor=${state.cursor}]',
    );
    if (state.mode == InteractionMode.mixer) {
      _onMixerPress(button);
      return;
    }
    if (state.mode == InteractionMode.fade) {
      _onFadePress(button);
      return;
    }
    if (state.mode == InteractionMode.reverse) {
      _onReversePress(button);
      return;
    }
    if (state.mode == InteractionMode.speed) {
      _onSpeedPress(button);
      return;
    }
    if (state.mode == InteractionMode.transpose) {
      _onTransposePress(button);
      return;
    }
    if (state.mode == InteractionMode.quantize) {
      _onQuantizePress(button);
      return;
    }
    if (state.mode == InteractionMode.tempo) {
      _onTempoPress(button);
      return;
    }
    if (state.mode == InteractionMode.bounce) {
      _onBouncePress(button);
      return;
    }
    if (state.mode == InteractionMode.backing) {
      _onBackingPress(button);
      return;
    }
    if (state.mode == InteractionMode.peel) {
      _onPeelPress(button);
      return;
    }
    if (state.mode == InteractionMode.tuner) {
      _onTunerPress(button);
      return;
    }
    if (state.mode == InteractionMode.sessions) {
      _onSessionsPress(button);
      return;
    }
    if (state.mode.isLength) {
      _onLengthPress(button);
      return;
    }
    if (state.mode == InteractionMode.custom) {
      // These two physical exits cannot be assigned. They act on contact,
      // without a second action waiting on the release.
      if (button == PedalButton.mode) {
        exitMode();
      } else if (button == PedalButton.bank) {
        toggleBank();
      } else {
        _armCustom(button);
      }
      return;
    }
    final fx = state.mode == InteractionMode.fx;
    // A remap overrides its button's contextual DEFAULT, and only in FX mode —
    // the other two modes are transport surfaces a binding must never shadow.
    // MODE and Bank can never appear here: the binding model refuses to hold
    // one (B12), so their handling below is unreachable from a binding.
    if (fx) {
      // MODE is the FX face's Exit (pen 10/03), back to the mode FX was
      // entered from, on contact and with no hold (#1229).
      if (button == PedalButton.mode) {
        exitMode();
        return;
      }
      if (button == PedalButton.bank) {
        _armFootFxBank();
        return;
      }
      final binding = _fxBinding(button);
      if (binding != null) {
        final inert = _overEmptyInput(button);
        if (binding.hasHold) {
          _armBoundHold(binding, holdOnly: inert);
        } else if (!inert) {
          _pressBinding(binding);
        }
        return;
      }
      // No input there, or one with no effects.
      if (state.footFx.domain == FootMixerDomain.inputs &&
          PedalBindingKey.trackButtons.contains(button)) {
        return;
      }
    }
    switch (button) {
      case PedalButton.undo:
        // Undo keeps its job in FX mode too (FxPedals).
        _armUndo();
      case PedalButton.recPlay:
        // FX keeps Record's Rec/Play (FxPedals).
        if ((state.mode == InteractionMode.record || fx) && !_takeLocked()) {
          final track = _trackAt(state.cursor);
          _recAdvance(state.cursor);
          // A press that only brings a loop back started no take, so its
          // Hold has none to undo and leaves the loop alone (SEG-141).
          if (track != null &&
              (track.muted && track.state == TrackState.playing ||
                  _recPlays(track))) {
            return;
          }
        } else if (state.mode == InteractionMode.mute && !_takeLocked()) {
          _muteRecPlay();
        }
        _armRecordHold();
      case PedalButton.stop:
        // Acts on the press in every mode, FX included (FxPedals).
        if (state.mode == InteractionMode.record) {
          _recStop(state.cursor);
        } else {
          _parkAllAccepted();
        }
      case PedalButton.mode:
        _armMode();
      case PedalButton.bank:
        _armBank();
      case PedalButton.clear:
        // INERT in FX mode, LED included (A2): clear is the one irreversible
        // stomp on the plate, and a stray one must never erase the set.
        if (!fx) _onClear();
      case PedalButton.track1:
      case PedalButton.track2:
      case PedalButton.track3:
      case PedalButton.track4:
        final channel = state.bankBaseChannel + _trackIndex(button);
        _armTrackHold(button, press: () => trackPressed(channel));
    }
  }

  /// The gesture shape is fixed on contact; its bank-keyed action and
  /// target are resolved only when the gesture fires.
  void _armCustom(PedalButton button) {
    if (state.pedalSetupUnavailable) return;
    final pair = state.pedalSetup.customFor(button, bank: state.activeBank);
    if (pair.hold == null) {
      _fireCustomAction(button, hold: false);
      return;
    }
    // The Hold is looked up again from the bank active when it fires, so
    // the fill follows that lookup too.
    bool clears() => _clearsTracks(
      state.pedalSetup.customFor(button, bank: state.activeBank).hold,
    );
    _armGesture(
      _bindingGestures.putIfAbsent(button, _HoldGesture.new),
      cue: button,
      clears: clears() ? clears : null,
      onHold: () => _fireCustomAction(
        button,
        hold: true,
        onAccepted: clears() ? () => _meetClearFill(button) : null,
      ),
      onTap: () => _fireCustomAction(button, hold: false),
    );
  }

  static bool _clearsTracks(ControlAction? action) => switch (action) {
    TrackOperationAction(operation: TrackOperation.clear) ||
    CommandAction(command: ControlCommand.clearAll) => true,
    _ => false,
  };

  /// [onAccepted] runs once the action is accepted.
  /// Returns whether the action was sent (a hold that ran, for its card).
  bool _fireCustomAction(
    PedalButton button, {
    required bool hold,
    void Function()? onAccepted,
  }) {
    if (state.mode != InteractionMode.custom ||
        state.pedalSetupUnavailable ||
        _takeLocked()) {
      return false;
    }
    final bank = state.activeBank;
    final pair = state.pedalSetup.customFor(button, bank: bank);
    final action = hold ? pair.hold : pair.press;
    if (action == null) return false;
    if (action is UnavailableAction) {
      // A saved assignment this build cannot honour says so, as any refused
      // assignment does (#1229).
      _reportAssignedAction(action, _looper.sessionRevision);
      return false;
    }
    final key = PedalBindingKey(
      button: button,
      bank: PedalBindingKey.isBankKeyed(button) ? bank : null,
    );
    final channels = List<int>.unmodifiable(_channelsForAction(action));
    _trace('action ${action.key}');
    final admitted = _runAction(action, channels, control: key);
    if (admitted is Future<bool>) {
      unawaited(
        admitted.then((accepted) {
          if (!accepted || isClosed) return;
          onAccepted?.call();
          _pushProjected();
        }, onError: addError),
      );
      return true;
    } else {
      if (admitted) {
        onAccepted?.call();
        _pushProjected();
      }
      return admitted;
    }
  }

  /// Resolves one action's target exactly once at its firing boundary.
  List<int> _channelsForAction(ControlAction action) => switch (action) {
    TrackPedalAction(:final channel) ||
    SelectTrackAction(:final channel) => [channel],
    TrackOperationAction(:final scope) => switch (scope) {
      SelectedTrackScope() => [state.cursor],
      FixedTrackScope(:final channel) => [channel],
      AllTracksScope() => [for (var c = 0; c < _channelCount; c++) c],
    },
    CommandAction(
      command: ControlCommand.recordPlay ||
          ControlCommand.stop ||
          ControlCommand.undo ||
          ControlCommand.redo,
    ) =>
      [state.cursor],
    _ => const [],
  };

  /// One dispatcher for the current supported catalogue actions.
  /// Runs an ASSIGNED [action] (a Custom switch, a CTRL switch or a MIDI
  /// control) and says so once when it is refused (#1229, notice policy rule
  /// 3). Actions with a notice of their own keep it and add none: Fade,
  /// Reverse and Peel report from any mode, and a refused performance arm has
  /// its own toast.
  ///
  /// [control] is what it was assigned to, the key an instrument action
  /// holds under: a Custom switch's [PedalBindingKey], a CTRL switch's
  /// [PedalCtrlInput], or a MIDI mapping's id.
  FutureOr<bool> _runAction(
    ControlAction action,
    List<int> channels, {
    required Object control,
  }) {
    final session = _looper.sessionRevision;
    final noticed = _noticeMark(action);
    final result = action is InstrumentAction
        ? _playInstrument(action, control)
        : _runAssigned(action, channels);
    if (_hasOwnRefusalNotice(action)) return result;
    // One cause, one notice: a refusal the looper or a guard already
    // announced (a needed recording input, a reversed track, an owed mix,
    // low disk) adds nothing here.
    void settle({required bool accepted}) {
      if (!accepted && _noticeMark(action) == noticed) {
        _reportAssignedAction(action, session);
      }
    }

    if (result is Future<bool>) {
      return result.then((accepted) {
        settle(accepted: accepted);
        return accepted;
      });
    }
    settle(accepted: result);
    return result;
  }

  static bool _hasOwnRefusalNotice(ControlAction action) => switch (action) {
    TrackOperationAction(
      operation: TrackOperation.fade ||
          TrackOperation.reverse ||
          TrackOperation.transposeUp ||
          TrackOperation.transposeDown ||
          TrackOperation.peel,
    ) =>
      true,
    // A refused Speed says why itself (`_runAssignedSpeed`).
    CommandAction(:final command) when command.speedFactor != null => true,
    // The looper says a refused tap (`tapTempoRefusals`).
    CommandAction(command: ControlCommand.tapTempo) => true,
    _ => false,
  };

  /// How many refusals have been announced elsewhere that [action] could
  /// cause: the record actions read the looper's own notices.
  int _noticeMark(ControlAction action) => switch (action) {
    TrackPedalAction() || CommandAction(command: ControlCommand.recordPlay) =>
      _ownNotices + _looper.refusalNotices,
    _ => _ownNotices,
  };

  /// Notifies one refused assigned [action], unless the Session it was fired
  /// in has since been replaced (the refusal then belongs to a rig that is
  /// gone).
  void _reportAssignedAction(ControlAction action, int session) {
    if (isClosed || _closing || _looper.sessionRevision != session) return;
    emit(
      state.copyWith(
        assignedActionFailure: state.assignedActionFailure + 1,
        assignedActionRefusal: action,
      ),
    );
  }

  /// An assigned Record performance: a refusal the recorder announces (too
  /// little room, a drive that is gone, a take finishing, the guard table)
  /// adds none here; an engine refusal falls to the generic notice.
  Future<bool> _assignedPerformanceToggle() async {
    final toggled = await _performanceToggle();
    // One cause, one notice. Counted here, for the assigned press only.
    if (toggled.announced) _ownNotices++;
    return toggled.accepted;
  }

  FutureOr<bool> _runAssigned(ControlAction action, List<int> channels) {
    switch (action) {
      case UnavailableAction() || InstrumentAction():
        return false;
      case ModeAction(:final mode):
        _enterPedalMode(mode);
        return true;
      case CommandAction(:final command):
        return _runCommand(
          command,
          channels.isEmpty ? state.cursor : channels.first,
        );
      case TrackPedalAction():
        final channel = channels.single;
        selectTrack(channel);
        return _recAdvance(channel);
      case SelectTrackAction():
        selectTrack(channels.single);
        return true;
      case TrackOperationAction(:final operation):
        if (operation == TrackOperation.fade ||
            operation == TrackOperation.reverse) {
          // Recorded tracks fade the same way together; each turns around on
          // its own. A stomp that reaches no track says so, in any
          // mode: the control is away from the track, so silence would read
          // as a dead pedal.
          final session = _looper.sessionRevision;
          // Read before firing: a stomp aimed only at empty tracks says so,
          // rather than offering a retry that cannot help.
          final empty =
              channels.isNotEmpty &&
                  channels.every(
                    (channel) => !(_trackAt(channel)?.hasContent ?? false),
                  )
              ? channels.length
              : 0;
          final fired = operation == TrackOperation.fade
              ? _footFadeActions
                    .toggleTogether(channels)
                    .then((results) => [for (final r in results) r.isOk])
              : Future.wait([
                  for (final channel in channels)
                    Future.value(_runTrackOperation(operation, channel)),
                ]);
          return fired.then((results) {
            final accepted = results.any((accepted) => accepted);
            if (!accepted) _reportAssignedRefusal(operation, session, empty);
            return accepted;
          });
        }
        if (operation.transposeStep case final step?) {
          // One stomp moves every recorded target together, or none.
          return _runAssignedTranspose(channels, step);
        }
        if (operation == TrackOperation.solo && channels.length > 1) {
          return _mixSettings
              .toggleTrackSolos(channels.toSet())
              .then((outcome) => outcome.isOk);
        }
        var accepted = false;
        for (final channel in channels) {
          final result = _runTrackOperation(operation, channel);
          if (result is Future<bool>) return result;
          accepted = result || accepted;
        }
        return accepted;
    }
  }

  // ---------------------------------------------------------------------------
  // Instruments (#1197)
  // ---------------------------------------------------------------------------

  /// Runs [action] from [control]: While held starts here and ends with the
  /// control's release ([_letGoHeld]), Latch turns over on each press.
  bool _playInstrument(InstrumentAction action, Object control) {
    final notes = _instruments?.notes;
    if (notes == null) return false;
    final hold = _HeldAction(control, action);
    final latched = action.hold == InstrumentHold.latch && notes.isHeld(hold);
    notes.letGo(hold);
    if (latched) return true;
    return switch (action) {
      InstrumentNoteAction(:final instrument, notes: final played) =>
        notes.holdNotes(hold, instrument, played),
      InstrumentSustainAction(:final instrument) => notes.holdSustain(
        hold,
        instrument,
      ),
    };
  }

  void _letGoInstruments(bool Function(_HeldAction hold) test) => _instruments
      ?.notes
      .letGoWhere((key, _) => key is _HeldAction && test(key));

  /// [control] was released or went away: its While held notes and sustain
  /// end. Its latches stay until its next press or its assignment goes.
  void _letGoHeld(Object control) => _letGoInstruments(
    (hold) => hold.control == control && soundsWhileHeld(hold.action),
  );

  /// [_letGoHeld] for a Custom switch, in whichever bank it was pressed.
  void _letGoButton(PedalButton button) => _letGoInstruments(
    (hold) =>
        soundsWhileHeld(hold.action) &&
        switch (hold.control) {
          PedalBindingKey(button: final pressed) => pressed == button,
          _ => false,
        },
  );

  /// Whether the assignment that started [hold] is still there.
  bool _stillAssigned(_HeldAction hold) {
    switch (hold.control) {
      case final PedalBindingKey key:
        final pair = state.pedalSetup.custom[key];
        return pair?.press == hold.action || pair?.hold == hold.action;
      case final PedalCtrlInput input:
        final setup = state.pedalSetup.external.switchFor(input);
        return setup != null && setup.activeActions.contains(hold.action);
      case final mapping:
        return state.midiControlEnabled &&
            state.midiMappings.mappings.any(
              (row) =>
                  row.id == mapping &&
                  row.enabled &&
                  row.controls.any((c) => c.key == hold.action.key),
            );
    }
  }

  /// Reports an assigned Fade or Reverse that reached no track, unless the
  /// Session it was fired in has since been replaced. [empty] counts the
  /// targets when every one of them was empty, and is 0 otherwise.
  void _reportAssignedRefusal(
    TrackOperation operation,
    int session,
    int empty,
  ) {
    if (isClosed || _looper.sessionRevision != session) return;
    emit(switch (operation) {
      TrackOperation.fade => state.copyWith(
        footFadeFailure: state.footFadeFailure + 1,
        footFadeRefusedEmpty: empty,
      ),
      _ => state.copyWith(
        footReverseFailure: state.footReverseFailure + 1,
        footReverseRefusedEmpty: empty,
      ),
    });
  }

  FutureOr<bool> _runCommand(ControlCommand command, int selectedChannel) {
    switch (command) {
      case ControlCommand.tapTempo:
        return _looper.tapTempo().isOk;
      case ControlCommand.recordPlay:
        return _recAdvance(selectedChannel);
      case ControlCommand.stop:
        return _recStop(selectedChannel);
      case ControlCommand.playAll:
        return _playAll();
      case ControlCommand.undo:
        if (state.mode == InteractionMode.peel) return _undoPeel();
        return _looper.undo(channel: selectedChannel).isOk;
      case ControlCommand.redo:
        return _redo(selectedChannel).isOk;
      case ControlCommand.clearAll:
        return _requestClearAll();
      case ControlCommand.cutSound:
        return _looper.cutSound().isOk;
      case ControlCommand.recordPerformance:
        return _assignedPerformanceToggle();
      case ControlCommand.nextBank:
        toggleBank();
        return true;
      case ControlCommand.trackFxOff:
        return _sweepTrackChains(enabled: false);
      case ControlCommand.trackFxOn:
        return _sweepTrackChains(enabled: true);
      // Handed to the session layer, which decides and says how it went
      // (a take in progress, a failed save, a guard): accepted here once
      // it is handed over, so the two never give two notices for one press.
      case ControlCommand.newLoop:
        if (_takeLocked()) return false;
        _sessions.command(const NewSessionCommand());
        return true;
      case ControlCommand.saveSession:
        if (_takeLocked()) return false;
        _sessions.command(const SaveSessionCommand());
        return true;
      case ControlCommand.speedHalf:
      case ControlCommand.speedNormal:
      case ControlCommand.speedDouble:
      case ControlCommand.speedFourfold:
      case ControlCommand.speedEightfold:
        return _runAssignedSpeed(command.speedFactor!);
      case ControlCommand.backingPlay:
      case ControlCommand.backingStop:
      case ControlCommand.backingPrevious:
      case ControlCommand.backingNext:
      case ControlCommand.backingRewind:
      case ControlCommand.backingForward:
      case ControlCommand.backingEnd:
        return _runBacking(command);
      case ControlCommand.songNext:
        return _stepSong(next: true);
      case ControlCommand.songPrevious:
        return _stepSong(next: false);
      case ControlCommand.instrumentNext:
        return _instruments?.chooseBy(1) ?? false;
      case ControlCommand.instrumentPrevious:
        return _instruments?.chooseBy(-1) ?? false;
    }
  }

  FutureOr<bool> _runTrackOperation(TrackOperation operation, int channel) {
    final track = _trackAt(channel);
    switch (operation) {
      case TrackOperation.mute:
        if (track == null) return false;
        return _setTrackMute(
          muted: !_looper.trackMuted(channel),
          channel: channel,
        ).isOk;
      case TrackOperation.solo:
        return _mixSettings
            .toggleTrackSolo(channel: channel)
            .then((outcome) => outcome.isOk);
      case TrackOperation.play:
        return _playTrack(channel);
      case TrackOperation.stop:
        // An empty track may be about to record: a Stop calls that off.
        if (track == null ||
            (!track.hasContent &&
                !track.isCapturing &&
                !track.pending &&
                !_l.transport.countingIn)) {
          return false;
        }
        return _stopTrack(channel);
      case TrackOperation.clear:
        if (_fxPersistence.sessionTransitionActive) return false;
        if (!_looper.clear(channel: channel).isOk) return false;
        return _setTrackMute(muted: false, channel: channel).isOk;
      case TrackOperation.undo:
        return _looper.undo(channel: channel).isOk;
      case TrackOperation.redo:
        return _redo(channel).isOk;
      case TrackOperation.fade:
        if (track == null) return false;
        return _footFadeActions.toggle(channel).then((result) => result.isOk);
      case TrackOperation.reverse:
        if (track == null) return false;
        return _footReverseActions
            .toggle(channel)
            .then((result) => result.isOk);
      case TrackOperation.peel:
        // An assigned Peel says why it removed nothing, from any mode.
        final refusal = _peel(channel);
        if (refusal != null) _reportPeelRefusal(refusal);
        return refusal == null;
      case TrackOperation.transposeUp:
      case TrackOperation.transposeDown:
        return _runAssignedTranspose([channel], operation.transposeStep!);
      case TrackOperation.multiply:
      case TrackOperation.divideFirstHalf:
      case TrackOperation.divideLastHalf:
        return _runAssignedLength(channel, _lengthEditOf(operation)!);
    }
  }

  /// Arms a bound switch's press/hold pair.
  ///
  /// Both halves are built at press time and act on the binding the foot
  /// committed to, so an assignment edited mid-gesture cannot retarget it —
  /// the same latching every system gesture uses. The generation is what
  /// makes a configuration change retire this one rather than letting it
  /// land somewhere else.
  ///
  /// [holdOnly] when its press does nothing ([_overEmptyInput]).
  void _armBoundHold(PedalBinding binding, {required bool holdOnly}) {
    _armGesture(
      _bindingGestures.putIfAbsent(binding.key.button, _HoldGesture.new),
      cue: binding.key.button,
      onHold: () =>
          state.mode == InteractionMode.fx &&
          _pressBinding(binding, hold: true),
      onTap: () {
        if (state.mode == InteractionMode.fx && !holdOnly) {
          _pressBinding(binding);
        }
      },
    );
  }

  /// Arms [gesture]. [cue] is the pedal a face draws the Pending Hold cue
  /// on while the hold is pending; null for a control no surface draws (the
  /// CTRL jacks). A hold whose action [clears] (asked again on every fill
  /// step) also fills [cue]'s LED pill red until it settles (#1534). The
  /// action itself calls [_meetClearFill] once the clear is accepted, which
  /// the board confirms with its flash. A [clearPause] delays the fill and
  /// lengthens the hold by the same time, so the fill still runs the whole
  /// threshold and meets the centre as the hold fires. [onSettled] runs once
  /// when the hold stops being pending, whichever way it ends.
  void _armGesture(
    _HoldGesture gesture, {
    required PedalButton? cue,
    required bool Function() onHold,
    void Function()? onTap,
    void Function()? onSettled,
    bool Function()? clears,
    Duration clearPause = Duration.zero,
  }) {
    final session = _looper.sessionRevision;
    final bounces = _looper.bounceRevision;
    final armed = gesture._active;
    final fillTime = _longPress;
    bool stillValid() =>
        !isClosed && !_takeLocked() && _looper.sessionRevision == session;
    gesture.press(
      threshold: fillTime + clearPause,
      stillValid: stillValid,
      onHold: () {
        // After the settle above cleared the cue: the face sees the pending
        // hold end, then that it fired, only when the hold's action ran.
        if (_pressedAt(bounces, onHold) && cue != null) _noteHoldFired(cue);
      },
      onTap: onTap == null ? null : () => _pressedAt(bounces, onTap),
      onSettled: cue == null
          ? onSettled
          : () {
              // First: the cue's own state change projects a frame, which
              // must already be without what the caller ends here.
              onSettled?.call();
              _setHoldPending(cue, false);
              if (clears != null) _endClearFill(cue);
            },
    );
    if (cue == null || armed || !gesture._active) return;
    if (_cueModes.contains(state.mode)) _setHoldPending(cue, true);
    if (clears == null) return;
    bool fills() => stillValid() && clears();
    if (clearPause == Duration.zero) {
      _startClearFill(cue, fillTime, fills);
      return;
    }
    _clearPauses[cue] = Timer(clearPause, () {
      _clearPauses.remove(cue);
      // A hold that can no longer fire never starts a fill.
      if (fills()) _startClearFill(cue, fillTime, fills);
    });
  }

  /// Fills [button]'s pill red from both ends while its clear hold runs
  /// (#1534): one message now and one per
  /// [PedalLinkCodec.clearHoldIntervalMs], timed against [fillTime] (the
  /// long-press threshold the gesture was armed with), until
  /// [_endClearFill]. The board shows one fill at a time: the newest pending
  /// clear hold's, and an older one's again when the newer one settles
  /// first.
  void _startClearFill(
    PedalButton button,
    Duration fillTime,
    bool Function() stillValid,
  ) {
    _clearFills
      ..remove(button)
      ..[button] = _ClearFill(fillTime: fillTime, stillValid: stillValid);
    _pushProjected(); // the pill's base turns from pressed to its own state
    _sendClearFill();
    _clearFillTicker ??= Timer.periodic(
      const Duration(milliseconds: PedalLinkCodec.clearHoldIntervalMs),
      (_) => _sendClearFill(),
    );
  }

  /// Ends [button]'s fill, or drops its pause when the fill has not started
  /// yet (#1652). Every hold that settles comes through here, which is what
  /// keeps a pause from starting a fill on a hold that already ended.
  /// Settling runs just before a fired hold's action,
  /// so the send waits a microtask: a hold that fires reaches
  /// [_meetClearFill] first, and the board never sees the fill end and come
  /// back full.
  void _endClearFill(PedalButton button) {
    _clearPauses.remove(button)?.cancel();
    if (_clearFills.remove(button) == null) return;
    if (!_closing) _pushProjected(); // back to pressed, or to its own state
    scheduleMicrotask(_sendClearFill);
  }

  /// The clear [button]'s hold fired was accepted: the ends meet. The board
  /// takes 255 as the clear and confirms it by flashing the full pill on its
  /// own clock (`PILL_CLEAR_FLASHES` in console_board.ino), which the
  /// messages that follow do not cut short. Never sent for a clear that was
  /// refused, so the flash never confirms one that did not happen.
  void _meetClearFill(PedalButton button) =>
      _pedal.showClearHold(button, progress: 255);

  /// Sends the fill the board should show now. A pending hold that can no
  /// longer fire (a take locked, another session loaded) stops filling at
  /// once rather than reaching the centre and clearing nothing.
  void _sendClearFill() {
    final pending = _clearFills.length;
    _clearFills.removeWhere((_, fill) => !fill.stillValid());
    if (_clearFills.length != pending && !_closing && !isClosed) {
      _pushProjected();
    }
    if (_clearFills.isEmpty) {
      _clearFillTicker?.cancel();
      _clearFillTicker = null;
    }
    if (_clearFills.isEmpty) {
      _pedal.showClearHold(null);
    } else {
      final MapEntry(key: button, value: fill) = _clearFills.entries.last;
      // Full is the hold firing, never the clock: a late hold timer must not
      // show the ends met before anything clears.
      _pedal.showClearHold(
        button,
        progress: clearHoldProgress(
          fill.clock.elapsed,
          fill.fillTime,
        ).clamp(0, 254),
      );
    }
  }

  /// The modes whose surfaces draw pedals, and so the Pending Hold cue (the
  /// hold card's fill). Tracks draws none (owner decision O1), so a hold
  /// armed there publishes nothing: each stomp would otherwise rebuild the
  /// Tracks screen for a cue it never shows. Mute plays on the same columns.
  static const Set<InteractionMode> _cueModes = {
    InteractionMode.mixer,
    InteractionMode.fade,
    InteractionMode.reverse,
    InteractionMode.speed,
    InteractionMode.transpose,
    InteractionMode.quantize,
    InteractionMode.tempo,
    InteractionMode.bounce,
    InteractionMode.backing,
    InteractionMode.peel,
    InteractionMode.multiply,
    InteractionMode.divide,
    InteractionMode.fx,
    InteractionMode.custom,
    InteractionMode.sessions,
    InteractionMode.tuner,
  };

  /// Publishes that [button]'s Hold fired, on a face that draws its fill.
  void _noteHoldFired(PedalButton button) {
    if (_closing || isClosed || !_cueModes.contains(state.mode)) return;
    emit(state.copyWith(firedHold: button, holdFirings: state.holdFirings + 1));
  }

  /// Publishes whether [button]'s hold is pending. Clearing always runs, so a
  /// hold armed on a face and settled after the mode changed still leaves the
  /// set empty.
  ///
  /// The closing guard is a defense, not a path the cubit takes today: `close`
  /// retires input first, which settles every gesture while the cubit is
  /// still open. It keeps a later caller from emitting into a closed cubit.
  void _setHoldPending(PedalButton button, bool pending) {
    if (_closing || isClosed) return;
    final holds = state.pendingHolds;
    if (holds.contains(button) == pending) return;
    emit(
      state.copyWith(
        pendingHolds: Set<PedalButton>.unmodifiable(
          pending ? {...holds, button} : ({...holds}..remove(button)),
        ),
      ),
    );
  }

  void _onClear() {
    final clears = _looper.state.tracks.any(clearable);
    // A press that waits for the audio is accepted: only a refusal is dark.
    if (!_clearAllAndReport() || !clears) return;
    _clearHeld = true;
    _pushProjected();
  }

  /// Clear footswitch released: darken the Clear LED (the clear itself
  /// already happened on press — this only ends the held-button light).
  void _onClearRelease() {
    if (!_clearHeld) return;
    _clearHeld = false;
    _pushProjected();
  }

  void _armUndo() {
    final channel = state.cursor; // latched at press by both closures
    _armGesture(
      _undoGesture,
      cue: PedalButton.undo,
      onHold: () {
        _trace('redo ch=$channel  (long-press)');
        return _redo(channel).isOk;
      },
      onTap: () {
        _trace('undo ch=$channel  (tap)');
        undo(channel);
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Performance recording (D-PEDAL)
  // ---------------------------------------------------------------------------

  /// Asks the recorder to start or stop a take (a Bank hold), as its button
  /// on screen does. A refusal the recorder does not announce says so here.
  void togglePerformanceRecord() {
    if (_takeLocked()) return;
    final session = _looper.sessionRevision;
    unawaited(
      _performanceToggle().then((toggled) {
        if (toggled.accepted || toggled.announced) return;
        _reportAssignedAction(
          const CommandAction(ControlCommand.recordPerformance),
          session,
        );
      }, onError: addError),
    );
  }

  /// Publishes one request to start or stop a take and waits for its answer
  /// ([answerPerformanceToggle]). The recorder owns the policy: where the
  /// take goes, the room it needs, and why it is refused. A locked take asks
  /// for nothing.
  Future<PerformanceToggleOutcome> _performanceToggle() {
    if (_takeLocked() || isClosed) {
      return Future.syncValue((accepted: false, announced: false));
    }
    final request = state.performanceToggleRequest + 1;
    final answer = Completer<PerformanceToggleOutcome>();
    _performanceToggles[request] = answer;
    emit(state.copyWith(performanceToggleRequest: request));
    return answer.future;
  }

  /// Settles [request] with what the recorder made of it: the app calls this
  /// with the recorder's own toggle.
  void answerPerformanceToggle(
    int request,
    Future<PerformanceToggleOutcome> outcome,
  ) => _performanceToggles.remove(request)?.complete(outcome);

  void _onPerformanceStatus(PerformanceCaptureStatus status) {
    final armed = status == PerformanceCaptureStatus.armed;
    if (armed == _performanceArmed) return;
    _performanceArmed = armed;
    _pushProjected();
  }

  /// Arms the configured MODE pair. A pair with a Hold defers Press until
  /// release; Hold fires at the common threshold and retires that Press.
  void _armMode() {
    if (state.pedalSetupUnavailable) return;
    final setup = state.pedalSetup;
    final hold = setup.modeHold;
    if (hold == null) {
      _enterPedalMode(setup.modePress);
      return;
    }
    _armGesture(
      _modeGesture,
      cue: PedalButton.mode,
      onHold: () {
        _enterPedalMode(hold);
        return true;
      },
      onTap: () => _enterPedalMode(setup.modePress),
    );
  }

  /// Enters [mode], or leaves it when it is the current one. The assigned
  /// Tracks action is named Exit, so in any other mode it leaves as MODE does.
  void _enterPedalMode(InteractionMode mode) =>
      mode == InteractionMode.record || mode == state.mode
      ? exitMode()
      : setMode(mode);

  /// Keeps physical performance arm/disarm reachable while the accepted
  /// Custom Bank action is not yet available. A Hold retires the page tap.
  void _armBank() {
    _armGesture(
      _bankGesture,
      cue: PedalButton.bank,
      onHold: () {
        togglePerformanceRecord();
        return true;
      },
      onTap: toggleBank,
    );
  }

  /// FX mode's Bank: the next page, and on a hold Tracks or Inputs, as in the
  /// Mixer.
  void _armFootFxBank() {
    final domain = state.footFx.domain;
    bool run(void Function() action) {
      if (state.mode != InteractionMode.fx || state.footFx.domain != domain) {
        return false;
      }
      action();
      return true;
    }

    _armGesture(
      _bankGesture,
      cue: PedalButton.bank,
      onHold: () => run(switchFootFxDomain),
      onTap: () => run(nextFootFxPage),
    );
  }

  /// Record/Play keeps its immediate contact action; Hold adds Undo on the
  /// selected channel when the threshold fires.
  void _armRecordHold() {
    if (state.pedalSetupUnavailable ||
        state.pedalSetup.recordHold == RecordHold.none) {
      return;
    }
    _armGesture(
      _recordHoldGesture,
      cue: PedalButton.recPlay,
      onHold: () => _looper.undo(channel: state.cursor).isOk,
    );
  }

  /// Runs the track [press] and arms the configured Track Hold. The Hold
  /// follows the current bank position until the threshold fires.
  ///
  /// Record keeps its press on contact and runs either Hold. Mute runs only
  /// Clear track (#1671), and then its press is the gesture's tap: it acts
  /// on release, on the track pressed, and a clear that fires cancels it,
  /// so nothing sounds, rejoins the mix or parks the loop before a clear.
  /// Arm overdub, which starts an overdub, stays out of a mix-only mode,
  /// and with it Mute keeps its press on contact. In Song, Mute's clear
  /// leaves a capturing section alone, as Mute's press does.
  void _armTrackHold(PedalButton button, {required void Function() press}) {
    final hold = state.pedalSetupUnavailable
        ? TrackHold.none
        : state.pedalSetup.trackHold;
    final mute = state.mode == InteractionMode.mute;
    final armed = switch (state.mode) {
      InteractionMode.record => hold != TrackHold.none,
      InteractionMode.mute => hold == TrackHold.clearTrack,
      _ => false,
    };
    final pressOnRelease = armed && mute;
    if (!pressOnRelease) press();
    if (!armed) return;
    // The hold follows the bank position until it fires, and so does the
    // stage's clearing bar ([_trackClearHold]).
    int channelNow() => state.bankBaseChannel + _trackIndex(button);
    // [fresh] reads the engine now, for the one-shot action: a take can
    // begin in the native callback before the next poll. The fill's 20 ms
    // ticks use the polled tracks.
    Track? trackNow({required bool fresh}) {
      final channel = channelNow();
      final tracks = fresh ? _looper.state.tracks : _tracks;
      return channel >= 0 && channel < tracks.length ? tracks[channel] : null;
    }

    bool songCapture({required bool fresh}) =>
        mute &&
        _l.transport.looperMode == LooperMode.song &&
        (trackNow(fresh: fresh)?.isCapturing ?? false);
    final clears = switch (hold) {
      TrackHold.clearTrack => () => !songCapture(fresh: false),
      TrackHold.none || TrackHold.armOverdub => null,
    };
    _armGesture(
      _trackHoldGestures.putIfAbsent(button, _HoldGesture.new),
      cue: button,
      clears: clears,
      clearPause: clears == null ? Duration.zero : clearTrackPause,
      onTap: pressOnRelease ? press : null,
      onHold: () {
        switch (hold) {
          case TrackHold.none:
            return false;
          case TrackHold.armOverdub:
            final track = trackNow(fresh: true);
            return track != null &&
                track.hasContent &&
                !track.pending &&
                !track.isCapturing &&
                !_bounceTook(track.channel) &&
                _looper.record(channel: track.channel, resume: false).isOk;
          case TrackHold.clearTrack:
            if (songCapture(fresh: true)) return false;
            if (!_looper.clear(channel: channelNow()).isOk) return false;
            _meetClearFill(button);
            return true;
        }
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Pedal remap (part 6b): bindings, momentary hold, release-all
  // ---------------------------------------------------------------------------

  // The remap is READ off `state` (`state.bindings` / `.globalBindings` /
  // `.stompFor`) — the cubit exposes only the writers
  // below. No pass-through getters: a cubit's public surface is its commands,
  // and the state object is already the read surface every widget watches.

  /// Saves the console's remap, the only one, before making it live (the
  /// assignment screen's edit path). One that cannot be saved changes nothing.
  ///
  /// Releases every held momentary FIRST: the binding the foot is holding may
  /// not survive the edit, and a target left enabled with no binding to
  /// release it is exactly the wedge (B1) the release-all rule exists to
  /// prevent.
  ///
  /// Throws [FxReachOverBudget], saving nothing, when the effects [next]
  /// could switch on would not fit the effects budget (#1723).
  Future<void> setGlobalBindings(PedalBindingSet next) =>
      changeGlobalBindings((_) => next);

  /// Saves what [change] makes of the remap as it stands when the write's turn
  /// comes, like [setGlobalBindings], so that a change saved meanwhile is kept.
  Future<void> changeGlobalBindings(
    PedalBindingSet Function(PedalBindingSet current) change,
  ) => _serializeReach(() async {
    if (isClosed) return;
    final next = change(state.globalBindings);
    if (next == state.globalBindings) return;
    _admitReach(state.copyWith(globalBindings: next));
    await _settings.savePedalBindings(next.encode());
    if (isClosed) return;
    _invalidateGestures();
    emit(state.copyWith(globalBindings: next));
  });

  /// Removes every MIDI and pedal assignment to the effects [slotIds] and the
  /// racks [rackIds] of the chain at [address] (the ones `fxAssignmentsTo`
  /// counts) and saves each
  /// store that changed: the console's pedal bindings, the external pedal
  /// setup and the MIDI mappings.
  ///
  /// What re-adding a rack promises when the player confirms it: the old
  /// rack's effects are gone, so their assignments go with them. Each store
  /// is cleaned from its own latest value at its own write, so a change
  /// queued meanwhile is kept, and every store is cleaned even when an
  /// earlier one fails to save. Returns whether all of them saved; a failure
  /// is reported, never thrown.
  // ignore: prefer_void_public_cubit_methods
  Future<bool> removeFxAssignments(
    FxAddress address,
    Set<String> slotIds, {
    Set<String> rackIds = const {},
  }) async {
    bool names(Object? target) =>
        fxTargetNamesEffect(target, address, slotIds, rackIds: rackIds);
    var saved = true;
    Future<void> attempt(Future<void> Function() write) async {
      try {
        await write();
      } on Object catch (error, trace) {
        saved = false;
        addError(error, trace);
      }
    }

    await attempt(
      () => changeGlobalBindings((current) => current.withoutTargets(names)),
    );
    await attempt(
      () => _enqueuePedalSetup(
        () => _withLiveLogicalIntent(
          state.pedalSetup.copyWith(
            external: state.pedalSetup.external.withoutTargets(names),
          ),
        ),
      ),
    );
    await attempt(() async {
      final midi = await removeMidiControls(
        (key) => fxMidiKeyNamesEffect(key, address, slotIds, rackIds: rackIds),
      );
      if (!midi.saved) saved = false;
    });
    return saved;
  }

  /// The last save that can change what the controls reach (#1723), still
  /// running: the console bindings, the external switches' setup or the MIDI
  /// mappings, whichever page saves them. Null when none is.
  Future<void>? _reachTail;

  /// Runs [step] after the save in [_reachTail], at once when there is none,
  /// so its budget check ([_admitReach]) and its commit are one step: two
  /// saves from different pages cannot both pass against the same room.
  Future<T> _serializeReach<T>(Future<T> Function() step) {
    final prior = _reachTail;
    final next = prior == null ? step() : prior.then((_) => step());
    late final Future<void> tail;
    tail = next
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          if (identical(_reachTail, tail)) _reachTail = null;
        });
    _reachTail = tail;
    return next;
  }

  /// Throws [FxReachOverBudget] when what [next]'s controls could switch on
  /// would not fit the effects budget (#1723). A change that only takes reach
  /// away is never refused ([fxReachShrinks]): if the charge still rises (an
  /// alternation moving past the cap), the repository holds chains off until
  /// it fits (R2). Controls that reach what they reached before never ask
  /// the repository.
  void _admitReach(ControlState next) {
    final before = fxReachOf(state);
    final after = fxReachOf(next);
    if (fxReachShrinks(before, after) || FxReach(before) == FxReach(after)) {
      return;
    }
    if (!_looper.fxReachFits(after)) throw const FxReachOverBudget();
  }

  /// Stores the FX notice decision once it is known to be shown, so a later
  /// boot cannot mistake this install for one that never heard it.
  void _storeFxStopNotice() {
    if (!_fxStopNoticeShown || _fxStopNoticeStored) return;
    _fxStopNoticeStored = true;
    unawaited(_settings.saveFxStopChangeNoticeShown());
  }

  /// What a session load ends: the gestures in flight and every held
  /// momentary. Called from the session load
  /// seam ([SessionControls.sessionLoaded]); the pedal map stays the
  /// console's (SEG-197).
  void _onSessionLoaded() {
    _invalidateGestures();
  }

  void _invalidateGestures() {
    for (final gesture in _externalGestures.values) {
      gesture.cancel();
    }
    _undoGesture.cancel();
    _modeGesture.cancel();
    _bankGesture.cancel();
    _recordHoldGesture.cancel();
    for (final gesture in _trackHoldGestures.values) {
      gesture.cancel();
    }
    _stopGesture.cancel();
    for (final gesture in _bindingGestures.values) {
      gesture.cancel();
    }
    _clearHeld = false;
    releaseAllMomentary();
    _pushProjected();
  }

  /// Restores every held momentary to the state its press captured — the ONE
  /// enforcement point (B1).
  ///
  /// Every path that can strand a press without its release funnels here:
  /// mode exit ([setMode]), a binding-set change ([setGlobalBindings], the
  /// assignment screen's live edits), a session load ([_onSessionLoaded]),
  /// and pedal disconnect ([_onLinkStatus]). A physical
  /// release goes through [_releaseBinding] instead, which restores just that
  /// one — but both write the captured state, so no target can be left
  /// enabled by a press whose release never arrived.
  void releaseAllMomentary() {
    if (_heldRestore.isEmpty) return;
    for (final key in _heldRestore.keys.toList()) {
      _pendingRestore.add(key);
      _tryRestoreBinding(key);
    }
  }

  void _tryRestoreBinding(PedalBindingKey key) {
    final held = _heldRestore[key];
    if (held == null) return;
    if (_bindingDecisions.containsKey(held.holder)) {
      _pendingRestore.add(key);
      return;
    }
    // A loaded session can reuse the same chain address. Never replay the old
    // session's saved power into it merely because the string still resolves.
    if (held.session != _looper.sessionRevision) {
      _finishBindingRestore(key);
      return;
    }
    final current = _looper.bindingEnabled(held.target);
    if (current == null) {
      // The stable target was removed. There is no effect to restore, and an
      // obligation to it must not block a later binding on this button.
      _finishBindingRestore(key);
      return;
    }
    // Built-in B1 restores captured prior even after another writer. The
    // accepted restore becomes fresh ordinary intent for MIDI cleanup.
    final restored = held.prior;
    if (current != restored &&
        !_looper.setBindingEnabled(held.target, enabled: restored)) {
      _pendingRestore.add(key);
      _waitForRestoreReadiness();
      return;
    }
    _confirmBindingDecision(key, held.holder, restoring: true);
  }

  void _confirmBindingDecision(
    PedalBindingKey key,
    Object holder, {
    required bool restoring,
  }) {
    if (_closing || isClosed) return;
    final held = _heldRestore[key];
    if (held == null || held.holder != holder) return;
    final pending = _fxPersistence.beginPending();
    final decision = () async {
      try {
        final result = await _looper.settleFxRecipes(
          waitForCallback: true,
          cancelled: () =>
              _closing || isClosed || held.session != _looper.sessionRevision,
        );
        if (_closing || isClosed) return;
        if (_heldRestore[key]?.holder != holder) return;
        if (held.session != _looper.sessionRevision || !result.isOk) {
          if (!restoring || held.session != _looper.sessionRevision) {
            _finishBindingRestore(key);
          } else {
            _pendingRestore.add(key);
          }
        } else if (restoring) {
          _onOrdinaryFxWrite(held.target, held.prior ? 1 : 0);
          _finishBindingRestore(key);
        } else {
          (_activationHolders[held.target] ??= {})[holder] = (
            value: true,
            order: ++_activationOrder,
          );
          _syncMidiDurableFx();
        }
      } on Object catch (error, stackTrace) {
        if (!_closing && !isClosed) addError(error, stackTrace);
      } finally {
        unawaited(_bindingDecisions.remove(holder));
        _fxPersistence.finishPending(pending);
      }
      if (!restoring && _pendingRestore.contains(key)) {
        _tryRestoreBinding(key);
      }
    }();
    _bindingDecisions[holder] = decision;
    unawaited(decision);
  }

  void _waitForRestoreReadiness() {
    if (_restoreWait != null || _closing) return;
    final session = _looper.sessionRevision;
    _restoreWait = _retryRestoresAfterFx(session);
  }

  Future<void> _retryRestoresAfterFx(int session) async {
    try {
      await _looper.settleFxRecipes(
        waitForCallback: true,
        cancelled: () =>
            _closing || isClosed || _looper.sessionRevision != session,
      );
      if (_closing || isClosed) return;
      // One readiness wait, one retry. A second refusal remains observable in
      // pendingRestore and waits for another repository change; it never spins.
      _pendingRestore.toList().forEach(_tryRestoreBinding);
    } on Object catch (error, stackTrace) {
      addError(error, stackTrace);
    } finally {
      _restoreWait = null;
    }
  }

  void _finishBindingRestore(PedalBindingKey key) {
    _pendingRestore.remove(key);
    final held = _heldRestore.remove(key);
    if (held != null) {
      _activationHolders[held.target]?.remove(held.holder);
      _syncMidiDurableFx();
    }
    emit(state.copyWith(heldMomentary: {...state.heldMomentary}..remove(key)));
  }

  /// Runs [binding] instead of its button's contextual FX-mode default.
  ///
  /// A stale binding — one whose target string no longer parses, or names a
  /// chain/slot the rig no longer has — is a NO-OP (R25). It writes nothing
  /// and lights nothing; the assignment screen is where the user learns it is
  /// broken, not a mid-song stomp that silently bypasses the wrong thing.
  bool _pressBinding(PedalBinding binding, {bool hold = false}) {
    if (_takeLocked()) return false;
    final target = _scoped(
      hold ? binding.decodeHoldTarget() : binding.decodeTarget(),
      hold ? binding.holdScope : binding.scope,
    );
    final prior = target == null ? null : _looper.bindingEnabled(target);
    if (target == null || prior == null || _looper.chainRests(target.address)) {
      _trace('binding on ${binding.key.button.name} is stale — no-op');
      _reportFxRefusal(FootFxRefusal.unavailable);
      return false;
    }
    final on = _looper.bindingOn(target)!;
    switch (hold ? binding.holdBehavior : binding.behavior) {
      case BindingBehavior.toggle:
        // The budget keeps no room for one that FX mode's Inputs reach.
        if (!on &&
            !_looper.fxReachFits([
              ...fxReachOf(state),
              FxControlReach(whenOn: {target.switchKey}),
            ])) {
          _reportFxRefusal(FootFxRefusal.noRoom);
          return false;
        }
        _trace('binding toggle ${binding.key.button.name} -> ${!on}');
        if (!_looper.setBindingEnabled(target, enabled: !on)) {
          _reportFxRefusal(_switchRefusal(target));
          return false;
        }
        // One of a track's may still not fit beside those that came on.
        if (!on && target is FxChainTarget) {
          _reportNoRoom({target: true});
        }
        final chains = target is FxChainTarget
            ? _looper.chainsSwitchedWith(target.address, enabled: !on)
            : {target.address};
        if (target is FxChainTarget) {
          for (final at in chains) {
            _fxPersistence.ordinaryChain(at, enabled: !on);
          }
        } else {
          _fxPersistence.ordinaryTarget(target, enabled: !on);
        }
        // A toggle is the player's new setting, so the chain it changed is
        // saved and a reload keeps it — a rack's switch (#1711) as much as a
        // chain's or an effect's. A momentary returns to what is saved. An
        // empty chain switched off is not saved, as the Effects page's own
        // switch does not save it: every boot would restore a bypass on the
        // effects added there later.
        for (final at in chains) {
          if (on && (_looper.chainEntriesAt(at)?.isEmpty ?? true)) continue;
          _fxPersistence.scheduleSave(at, _settings, debounce: Duration.zero);
        }
      case BindingBehavior.momentary:
        if (_heldRestore.containsKey(binding.key)) return false;
        _trace('binding momentary ${binding.key.button.name} (was $prior)');
        // Capture on the FIRST press only. A repeated press with no release
        // between them — a dropped NoteOff, or the on-screen plate re-emitting
        // a down — would otherwise re-capture the state THIS binding just
        // enabled, and the eventual release would restore `true` and strand
        // the target on: the stuck momentary (B1) with no foot on the switch.
        if (!on && !_looper.setBindingEnabled(target, enabled: true)) {
          _reportFxRefusal(_switchRefusal(target));
          return false;
        }
        final holder = Object();
        _heldRestore[binding.key] = (
          holder: holder,
          target: target,
          prior: prior,
          session: _looper.sessionRevision,
        );
        _confirmBindingDecision(binding.key, holder, restoring: false);
        emit(
          state.copyWith(heldMomentary: {...state.heldMomentary, binding.key}),
        );
    }
    _pushProjected();
    return true;
  }

  /// Why the rig refused to switch [target].
  FootFxRefusal _switchRefusal(FxBindingTarget target) =>
      target is FxChainTarget &&
          _looper
              .chainsWith(target.address)
              .any(
                (at) => _looper.fxChainHeld(at) && !_looper.fxHeldChainFits(at),
              )
      ? FootFxRefusal.noRoom
      : FootFxRefusal.failed;

  /// Notifies once when a toggle asked for a chain of [powers] on and it is
  /// still held off with no room for it.
  void _reportNoRoom(Map<FxBindingTarget, bool> powers) {
    final refused = powers.entries.any(
      (power) =>
          power.value && _switchRefusal(power.key) == FootFxRefusal.noRoom,
    );
    if (refused) _reportFxRefusal(FootFxRefusal.noRoom);
  }

  /// Notifies a refused FX-mode stomp, or a control's toggle in any mode, once
  /// (§3 of the foot surfaces plan): a binding the rig can no longer resolve,
  /// or a write the rig refused.
  void _reportFxRefusal(FootFxRefusal refusal) {
    if (isClosed) return;
    emit(
      state.copyWith(
        footFxFailure: state.footFxFailure + 1,
        footFxRefusal: refusal,
      ),
    );
  }

  FxBindingTarget? _scoped(FxBindingTarget? target, BindingScope scope) =>
      target == null ? null : resolveBindingTarget(target, scope, state.cursor);

  /// Restores the momentary [button] is holding, if any.
  ///
  /// Matched by BUTTON rather than by the live bank's key: the performer can
  /// stomp Bank while a track momentary is down, and the release must still
  /// find the binding that was actually pressed. A button holds at most one
  /// momentary at a time, so the match is unambiguous.
  void _releaseBinding(PedalButton button) {
    for (final key in _heldRestore.keys.toList()) {
      if (key.button != button) continue;
      _pendingRestore.add(key);
      _tryRestoreBinding(key);
      return;
    }
  }

  // ---------------------------------------------------------------------------
  // Console capture remains on the shared repository ingress.
  // ---------------------------------------------------------------------------

  void _onControllerBindingEvent(ControllerDispatchEvent event) {
    if (_inputRetired) return;
    if (event is ControllerConsoleEvent) _onConsoleEvent(event.input);
  }

  /// What [button] runs in FX mode ([footFxBinding]).
  PedalBinding? _fxBinding(PedalButton button) =>
      footFxBinding(state, _l, button, chainAt: _looper.chainEntriesAt);

  /// Whether a press of [button] in Inputs would only switch the effects of an
  /// input that has none: it does nothing, as on a pedal with no assignment,
  /// or the first effect added there would come in switched off.
  bool _overEmptyInput(PedalButton button) =>
      state.footFx.domain == FootMixerDomain.inputs &&
      projectFootFx(
        state,
        _l,
        chainAt: _looper.chainEntriesAt,
      )[button].emptyChain;

  /// What each BOUND switch's own target currently reads, keyed by button. In
  /// Inputs a track switch over an input with effects reads those.
  ///
  /// Only in FX mode, because that is the only mode a binding overrides — the
  /// other modes are transport surfaces a remap must never shadow, and their
  /// LEDs mean something else entirely. Every bindable switch is read, not
  /// only the track switches: Clear can carry a binding too, and the FX face
  /// draws it active with it (#1229). Rec/Play, Stop and Undo keep their jobs
  /// and never hold one (`PedalBindingKey.keepsItsJob`).
  ///
  /// `stale` is a binding that no longer resolves (R25): it writes nothing
  /// and lights nothing, and stays in the map so neither the LED nor the face
  /// falls back to what the switch would do unbound.
  Map<PedalButton, FxSwitchReading> _boundSwitches() {
    if (state.mode != InteractionMode.fx) return const {};
    final bound = <PedalButton, FxSwitchReading>{};
    for (final button in PedalButton.values) {
      if (PedalBindingKey.unbindable.contains(button)) continue;
      final binding = _fxBinding(button);
      if (binding == null) continue;
      bound[button] = _boundReading(button, binding);
    }
    return bound;
  }

  FxSwitchReading _boundReading(PedalButton button, PedalBinding binding) {
    final held =
        _pressedButtons.containsKey(button) &&
        _heldRestore.containsKey(binding.key);
    ({FxTargetReading? reading, bool? on}) read(
      FxBindingTarget? decoded,
      BindingScope scope,
      BindingBehavior behavior,
    ) {
      final target = _scoped(decoded, scope);
      final reading = _targetReading(target);
      final hasEffects =
          target is! FxChainTarget ||
          (fxChainEntries(
                _l,
                target.address,
                chainAt: _looper.chainEntriesAt,
              )?.isNotEmpty ??
              false);
      return (
        reading: reading,
        on: switch (reading) {
          final reading? when hasEffects =>
            // A momentary turns on what is off, and only while held.
            behavior == BindingBehavior.momentary && reading.sounds && !held
                ? null
                : reading.sounds,
          _ => null,
        },
      );
    }

    final press = read(binding.decodeTarget(), binding.scope, binding.behavior);
    final hold = read(
      binding.decodeHoldTarget(),
      binding.holdScope,
      binding.holdBehavior,
    );
    return (
      lit: pedalSwitchIsOn(press: press.on, hold: hold.on),
      stale: press.reading == null,
      press: press.reading,
      hold: hold.reading,
    );
  }

  /// What [target]'s own switch reads and whether it is heard, or null when
  /// it does not resolve.
  FxTargetReading? _targetReading(FxBindingTarget? target) {
    final on = target == null ? null : _looper.bindingOn(target);
    if (on == null) return null;
    return (
      on: on,
      sounds:
          _looper.bindingLit(target!)! &&
          (target is FxChainTarget ||
              _looper.chainEnabledAt(target.address)! &&
                  !_looper.fxChainHeld(target.address)),
    );
  }

  static bool _sameSwitches(
    Map<PedalButton, FxSwitchReading> a,
    Map<PedalButton, FxSwitchReading> b,
  ) =>
      a.length == b.length &&
      a.entries.every((entry) => b[entry.key] == entry.value);

  /// The track LEDs' share of [switches]: a bound track switch, by the
  /// channel its LED shows. A present null has nothing to switch, and
  /// reads dark rather than falling back to the track chain.
  Map<int, bool?> _boundChains(Map<PedalButton, FxSwitchReading> switches) => {
    for (final MapEntry(key: button, value: reading) in switches.entries)
      if (state.footFx.domain == FootMixerDomain.tracks &&
          PedalBindingKey.trackButtons.contains(button))
        state.bankBaseChannel + _trackIndex(button): reading.lit,
  };

  int _trackIndex(PedalButton button) => switch (button) {
    PedalButton.track1 => 0,
    PedalButton.track2 => 1,
    PedalButton.track3 => 2,
    PedalButton.track4 => 3,
    _ => throw ArgumentError('not a track button: $button'),
  };

  // ---------------------------------------------------------------------------
  // Outbound frame projection (via PedalRepository)
  // ---------------------------------------------------------------------------

  void _onLooperState(LooperState looperState) {
    if (_instrumentSession != _looper.sessionRevision) {
      // Another session's rig: nothing the last one's controls held stays.
      _instrumentSession = _looper.sessionRevision;
      _letGoInstruments((_) => true);
      _mutedLeftOut = null;
    }
    final ownedLifetimes = _owned.lifetimes;
    if (_ownedLifetimes != ownedLifetimes) {
      final changes = _owned.lifetimeChanges(_ownedLifetimes);
      _ownedLifetimes = ownedLifetimes;
      changes.superseded.forEach(_supersedeParameterClaims);
      if (changes.invalidated.isNotEmpty) {
        _invalidateValueTargets(changes.invalidated);
      }
    }
    if (_externalSession != null &&
        _externalSession != _looper.sessionRevision) {
      _retireAllExternal(sessionChanged: true);
      _externalSession = _looper.sessionRevision;
    } else if (_inputLocked()) {
      _retireAllExternal();
    }
    // `_l` falls back to the repository's state before the first event.
    final wasParked = isParked(_l);
    final rhythmBefore = _l.transport.rhythmTracks;
    if (_mutedLeftOut case final leftOut?) {
      // A track the player unmutes is one to hear, as a press in Mute mode
      // has it, and an empty one was not deselected. Of the sections only one
      // plays, so none joins the one that was chosen.
      bool rejoins(Track now) {
        final before = _trackAt(now.channel);
        return !looperState.isSection(now.channel) &&
            (!_playable(before) || (before!.muted && !now.muted));
      }

      _mutedLeftOut = {
        for (final track in looperState.tracks)
          if (leftOut.contains(track.channel) && !rejoins(track)) track.channel,
      };
    }
    _looperState = looperState;
    _retryExternalReleases();
    _checkMidiSessionAndCleanup();
    _reduce(looperState, wasParked: wasParked, rhythmBefore: rhythmBefore);
    if (state.footPeeled.any((p) => footPeelBroughtBack(looperState, p))) {
      _forgetReturnedPeels();
    }
    _syncTuner();
    _syncBounce();
    _pendingRestore.toList().forEach(_tryRestoreBinding);
    // Most LooperStates are a beat, a take's length or the tuner moving on:
    // the rig is read again only when what it is read from changed.
    final rigInputs = _RigInputs(looperState);
    if (rigInputs != _rigInputs) {
      _rigInputs = rigInputs;
      _refreshRig();
    }
    _pushProjected();
  }

  /// Puts one of [parameter]'s two values, the [active] one or the other,
  /// back at what its target holds now, and hands the result to [onReset].
  /// Nothing happens when the target holds no value now. An owned value is
  /// read from [owned], the read models the page shows, and an instrument's
  /// parameter, which no page holds, from its owner.
  void resetExternalParameter(
    ExternalParameter parameter, {
    required bool active,
    required OwnedValueSnapshots owned,
    required void Function(ExternalParameter next) onReset,
  }) {
    if (isClosed) return;
    final now = _valueNow(parameter.target, owned);
    if (now == null) return;
    onReset(
      active
          ? parameter.copyWith(active: now)
          : parameter.copyWith(inactive: now),
    );
  }

  /// What [target] holds now, or null when it holds no value.
  double? _valueNow(ControlValueTarget target, OwnedValueSnapshots owned) =>
      switch (target) {
        InstrumentParamTarget() => _owned.read(target),
        OwnedValueTarget() => owned.read(target),
        _ => _live.value(target),
      };

  /// Re-reads [ControlState.rig] from the looper and publishes it when it
  /// changed.
  void _refreshRig() {
    if (isClosed) return;
    final rig = readControlRig(_looper, instruments: _instruments);
    if (rig != state.rig) super.emit(state.copyWith(rig: rig));
  }

  /// The rig changed on its own: what each pedal can reach may have too.
  void _onRigChange() {
    if (isClosed) return;
    _refreshRig();
    _pushProjected();
  }

  void _onLinkStatus(PedalLinkStatus status) {
    if (isClosed || status == PedalLinkStatus.connected) return;
    // The board went away (or stopped being trusted) mid-hold: the release is
    // never coming, so a held momentary would leave its target enabled
    // forever (B1). Restore now. A reconnect needs nothing from here: the
    // repository answers the board's hello with the current frame.
    _retireAllExternal();
    _externalContacts.clear();
    _pressedButtons.clear();
    PedalButton.values.forEach(_letGoButton);
    _clearHeld = false;
    _invalidateGestures();
  }

  /// Projects and pushes the current LED frame. The repository drops a frame
  /// identical to the last one and re-sends that one whenever the board asks,
  /// so this can be called freely.
  void _pushProjected() {
    // Project from `_l` — the last streamed state, or the repository's current
    // snapshot when no LooperState has streamed in yet: an idle engine emits
    // no LooperState, so gating on a null `_looperState` left the LEDs dark
    // until some audio activity happened to push a state.
    final looperState = _l;
    final customFunctions = _customFunctionStates(looperState);
    final switches = _boundSwitches();
    final physicalCustom = _physicalCustomStates(looperState, customFunctions);
    // The FX and Custom faces read the same values the LEDs do, so the screen
    // and the plate can never disagree (#1229). Published only on change; the
    // frame below already reflects them.
    final clearHold = _trackClearHold();
    if (!isClosed &&
        (!_sameSwitches(state.fxSwitches, switches) ||
            !_sameLit(state.customLit, physicalCustom) ||
            state.trackClearHold != clearHold)) {
      super.emit(
        state.copyWith(
          fxSwitches: switches,
          customLit: physicalCustom,
          trackClearHold: clearHold,
        ),
      );
    }
    var frame = projectFrame(
      looperState,
      state,
      clearFadeActive: _clearHeld,
      performanceArmed: _performanceArmed,
      masterGain: _masterGain,
      boundChains: _boundChains(switches),
      customFunctions: customFunctions,
      physicalCustomStates: physicalCustom,
      tunerStates: _tunerStates(),
      sessionStates: _sessionsStates(),
      backing: state.mode == InteractionMode.backing ? _projectBacking() : null,
      sessionHeld: _sessionsHeld(),
      openFill: _sessionsOpenFill(),
      pressed: {..._pressedButtons.keys, if (_floorPickLit) ?_floorPicked},
      clearFilling: _clearFills.keys.toSet(),
      fadeDurations: _footFadeActions.durations,
      tempoSettings: _tempo?.state ?? const TempoState(),
      overdubRed: _overdubRed,
    );
    if (_floorPicked case final picked? when !_floorPickLit) {
      frame = frame.copyWith(
        activeButtonMask: frame.activeButtonMask & ~(1 << picked.index),
      );
    }
    _pedal.pushState(frame);
  }

  bool _overdubRed = false;

  /// Lights overdub on the pedals and the ring in the recording colour
  /// rather than amber: Setup › Appearance › Overdub colour (SEG-229).
  void showOverdubInRed({required bool red}) {
    if (red == _overdubRed) return;
    _overdubRed = red;
    _pushProjected();
  }

  /// The newest running clear fill on a track pedal, as the track it clears
  /// (SEG-229): the column shows it.
  TrackClearHold _trackClearHold() {
    for (final MapEntry(key: button, value: fill)
        in _clearFills.entries.toList().reversed) {
      final index = button.index - PedalButton.track1.index;
      if (index < 0 || index >= ControlState.tracksPerBank) continue;
      // The current bank position: the track the hold clears when it fires.
      return TrackClearHold(
        channel: state.bankBaseChannel + index,
        fillTime: fill.fillTime,
        elapsed: fill.clock.elapsed,
      );
    }
    return TrackClearHold.none;
  }

  static bool _sameLit(Map<PedalButton, bool> a, Map<PedalButton, bool> b) =>
      a.length == b.length &&
      a.entries.every((entry) => b[entry.key] == entry.value);

  Map<int, bool> _customFunctionStates(LooperState looper) {
    if (state.mode != InteractionMode.custom || state.pedalSetupUnavailable) {
      return const {};
    }
    return {
      for (var channel = 0; channel < PedalStateFrame.trackCount; channel++)
        channel: ?_customFunctionFor(
          kTrackSwitches[channel % ControlState.tracksPerBank],
          channel ~/ ControlState.tracksPerBank,
          looper,
        ),
    };
  }

  /// Whether what each Custom pedal switches is on. A pedal with no on and
  /// off, or with nothing to switch, is left out.
  Map<PedalButton, bool> _physicalCustomStates(
    LooperState looper,
    Map<int, bool> logical,
  ) {
    if (state.mode != InteractionMode.custom || state.pedalSetupUnavailable) {
      return const {};
    }
    return {
      for (final button in PedalButton.values)
        if (button != PedalButton.mode && button != PedalButton.bank)
          button: ?PedalBindingKey.isBankKeyed(button)
              ? logical[state.bankBaseChannel + _trackIndex(button)]
              : _customFunctionFor(button, state.activeBank, looper),
    };
  }

  /// Whether what [button] switches in [bank] is on, or null when neither its
  /// Press nor its Hold has an on and off now.
  bool? _customFunctionFor(PedalButton button, int bank, LooperState looper) {
    final key = PedalBindingKey(
      button: button,
      bank: PedalBindingKey.isBankKeyed(button) ? bank : null,
    );
    final pair = state.pedalSetup.customFor(button, bank: bank);
    bool? isOn(ControlAction? action) => switch (action) {
      null => null,
      _ when !state.rig.actionResolves(action) => null,
      InstrumentAction(:final hold) =>
        (_instruments?.notes.isHeld(_HeldAction(key, action)) ?? false)
            ? true
            : hold == InstrumentHold.latch
            ? false
            : null,
      _ => _customActionIsOn(action, _channelsForAction(action), looper),
    };
    return pedalSwitchIsOn(press: isOn(pair.press), hold: isOn(pair.hold));
  }

  /// Whether what [action] switches is on, or null for one with nothing to
  /// switch off: Stop, opening a mode, a track not selected, or a track with
  /// nothing recorded or still in its first take, as in the foot modes.
  bool? _customActionIsOn(
    ControlAction action,
    List<int> channels,
    LooperState looper,
  ) {
    final tracks = [
      for (final channel in channels)
        if (channel >= 0 && channel < looper.tracks.length)
          looper.tracks[channel],
    ];
    bool firstTake(Track track) => track.state == TrackState.recording;
    // An empty track can be muted, and that shows; one that is not has
    // nothing to be off.
    bool? everyTrack(bool Function(Track) enabled) {
      final scope = tracks.where((t) => enabled(t) || !firstTake(t));
      final on = scope.isNotEmpty && scope.every(enabled);
      return on || scope.any((track) => track.hasContent) ? on : null;
    }

    // Empty tracks cannot fade or turn around, so only recorded scope members
    // count; at least one must hold material.
    bool? everyFaded() {
      final scope = tracks.where(
        (t) => t.hasContent && (t.fade.attenuated || !firstTake(t)),
      );
      return scope.isEmpty ? null : scope.every((t) => t.fade.attenuated);
    }

    // A busy track cannot turn around, but one turned around still shows.
    bool? everyReversed() {
      final scope = projectFootReverse(looper, bank: 0).tracks.where(
        (t) => channels.contains(t.channel) && (t.reversed || t.usable),
      );
      return scope.isEmpty ? null : scope.every((t) => t.reversed);
    }

    return switch (action) {
      SelectTrackAction(:final channel) =>
        state.cursor == channel ? true : null,
      TrackOperationAction(operation: TrackOperation.mute) => everyTrack(
        (track) => track.muted,
      ),
      TrackOperationAction(operation: TrackOperation.solo) => everyTrack(
        (track) => track.solo,
      ),
      TrackOperationAction(operation: TrackOperation.fade) => everyFaded(),
      TrackOperationAction(operation: TrackOperation.reverse) =>
        everyReversed(),
      CommandAction(command: ControlCommand.recordPerformance) =>
        _performanceArmed,
      _ => null,
    };
  }

  // ---------------------------------------------------------------------------
  // Snapshot helpers
  // ---------------------------------------------------------------------------

  int? _capturingChannel() {
    for (final track in _tracks) {
      if (track.isCapturing) return track.channel;
    }
    return null;
  }

  int get _channelCount => ControlState.tracksPerBank * ControlState.bankCount;

  void _trace(String message) {
    dev.log(message, name: 'control');
    // Skip high-frequency encoder deltas — they would flood the rotating log.
    if (!message.startsWith('encoder ')) {
      _log.info('control: $message');
    }
  }

  /// Tells the engine which track counts as armed (SEG-125): the selected one
  /// in Record mode, and in Custom and FX reached from it, also while the
  /// Sessions face is open over those two. The repository
  /// passes on only a change, and repeats it after a restart.
  void _sendArmedTrack() => _looper.setArmedTrack(switch (state.mode) {
    InteractionMode.record => state.cursor,
    InteractionMode.custom ||
    InteractionMode.fx ||
    InteractionMode.sessions when _reachedFromRecord => state.cursor,
    _ => null,
  });

  @override
  void emit(ControlState state) {
    final external = state.pedalSetup.external;
    final reachChanged =
        !identical(state.globalBindings, this.state.globalBindings) ||
        !identical(state.midiMappings, this.state.midiMappings) ||
        // A press's logical state is in the setup too, and reaches nothing.
        !identical(external, this.state.pedalSetup.external) &&
            !external.sameConfigurationAs(this.state.pedalSetup.external);
    final from = this.state.mode;
    super.emit(state);
    if (state.mode != from) {
      final fromRecord = from == InteractionMode.record;
      switch (state.mode) {
        case InteractionMode.record || InteractionMode.mute:
          _reachedFromRecord = _customFromRecord = false;
        case InteractionMode.custom:
          _customFromRecord |= fromRecord || _reachedFromRecord;
          _reachedFromRecord = _customFromRecord;
        case InteractionMode.fx:
          _reachedFromRecord |= fromRecord;
        case InteractionMode.sessions:
          break;
        case _:
          _reachedFromRecord = false;
      }
    }
    _sendArmedTrack();
    // A changed or removed assignment ends what it was holding.
    _letGoInstruments((hold) => !_stillAssigned(hold));
    // What the controls can turn on is what the effects budget reserves room
    // for (#1723), so the repository hears every change to it.
    if (reachChanged) _looper.setFxReach(fxReachOf(state));
    // Every stored-intent change re-projects the pedal frame (the diff in
    // [_pushProjected] keeps the wire quiet when the LEDs are unaffected).
    // After super.emit — onChange fires BEFORE the state field updates, and
    // a projection of the outgoing state trips the invariant assert.
    _pushProjected();
  }

  /// Permanently stops new input while admitted session work can still finish.
  /// The application calls this before draining sessions and disposing owners.
  void retireInput() {
    if (_inputRetired) return;
    _inputRetired = true;
    _letGoInstruments((_) => true);
    _invalidateGestures();
    _retireAllExternal();
    _retireMidi();
  }

  Future<void>? _closeFuture;

  @override
  Future<void> close() => _closeFuture ??= _close().then((_) => super.close());

  Future<void> _close() async {
    // A closing cubit follows no more session loads or releases.
    _unfollowSessions();
    // Never leave the detector armed, or an input muted, for a mode that is
    // gone.
    if (state.mode == InteractionMode.tuner) _leaveTuner();
    // A Bounce still being made changes nothing.
    _dropBounceRun();
    retireInput();
    _midiLearnTimer?.cancel();
    _midiLevelTimer?.cancel();
    _floorPickBlink?.cancel();
    _closing = true;
    _undoGesture.cancel();
    _modeGesture.cancel();
    _bankGesture.cancel();
    _recordHoldGesture.cancel();
    for (final gesture in _trackHoldGestures.values) {
      gesture.cancel();
    }
    _stopGesture.cancel();
    for (final gesture in _bindingGestures.values) {
      gesture.cancel();
    }
    // Every gesture has settled, and each settle sends its own end.
    _clearFillTicker?.cancel();
    _clearFillTicker = null;
    _openFillTicker?.cancel();
    _openFillTicker = null;
    await _looperSub.cancel();
    for (final sub in _rigSubs) {
      await sub.cancel();
    }
    await _eventsSub.cancel();
    await _statusSub.cancel();
    await _perfStatusSub.cancel();
    await _bindingSub?.cancel();
    await _midiSub?.cancel();
    await _midiMessageSub?.cancel();
    await _midiWrites;
    await _externalTail;
    await _ownedOrdinarySub.cancel();
    await _tunerSub.cancel();
    await _backingSub?.cancel();
    await _tempoSub?.cancel();
    await Future.wait(_bindingDecisions.values.toList());
    await _restoreWait;
    _heldRestore.clear();
    _pendingRestore.clear();
    _fxPersistence.onOrdinaryWrite = null;
    _mixSettings.onOrdinaryValues = null;
    _mixSettings.onInvalidatedValues = null;
    await _externalFeedback.close();
  }
}
