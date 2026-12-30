part of 'control_cubit.dart';

/// The CLOSED inventory of stored user intent — the only control-surface
/// state that is not derivable from a `LooperState` snapshot. Everything else
/// (the armed set, every LED, the ring) is a pure function of
/// `(LooperState × ControlState)` — see `control_projection.dart`.
///
/// Every field here has a written invalidation rule (the table in
/// docs/brainstorm/2026-07-04-control-state-robustness-brainstorm-doc.md),
/// implemented in ONE place: [ControlCubit]'s looper reducer plus the
/// explicit intent methods. Nothing else may store control state.
class ControlState extends Equatable {
  /// Creates a [ControlState].
  const new({
    this.mode = InteractionMode.record,
    this.retiredBootMode,
    this.pedalSetup = const PedalSetup(),
    this.pedalSetupUnavailable = false,
    this.pedalSetupPersistenceUncertain = false,
    this.pedalSetupRuntimeUnsaved = false,
    this.footMixer = const FootMixerSelection(),
    this.footMixerFailure = 0,
    this.footFx = const FootMixerSelection(),
    this.footFade = const FootFadeSelection(),
    this.footFadeFailure = 0,
    this.footFadeRefusedEmpty = 0,
    this.footReverseFailure = 0,
    this.footReverseRefusedEmpty = 0,
    this.footSpeedFailure = 0,
    this.footSpeedRefusedEmpty = false,
    this.footTranspose = const FootTransposeSelection(),
    this.footTransposeFailure = 0,
    this.footTransposeRefusal = FootTransposeRefusal.busy,
    this.footQuantize = const FootQuantizeSelection(),
    this.footQuantizeFailure = 0,
    this.footQuantizeRefusal = FootQuantizeRefusal.select,
    this.footTempoFailure = 0,
    this.footTempoRefusal = FootTempoRefusal.busy,
    this.footTempoRefusedClear = false,
    this.footBounce = const FootBounceSelection(),
    this.footBounceNotices = 0,
    this.footBounceNotice = FootBounceNotice.failed,
    this.footBounceNoticeTrack = 0,
    this.footBackingPage = 0,
    this.footBackingFailures = 0,
    this.footBackingFailure,
    this.footPeeled = const [],
    this.footPeelFailure = 0,
    this.footPeelRefusal = FootPeelRefusal.failed,
    this.customLit = const <PedalButton, bool>{},
    this.trackClearHold = TrackClearHold.none,
    this.assignedActionFailure = 0,
    this.assignedActionRefusal,
    this.footTuner = const FootTunerSelection(),
    this.footSessions = const FootSessionsSelection(),
    this.sessionCatalogue = const FootSessionCatalogue(),
    this.tunerPreferences = const TunerPreferences(),
    this.footTunerFailure = 0,
    this.footTunerRefusal = FootTunerRefusal.armFailed,
    this.pendingHolds = const <PedalButton>{},
    this.firedHold,
    this.holdFirings = 0,
    this.holdTime = PedalHoldTime.medium,
    this.footFxFailure = 0,
    this.footFxRefusal = FootFxRefusal.unavailable,
    this.fxSwitches = const <PedalButton, FxSwitchReading>{},
    this.rig = const ControlRig(),
    this.fxStopChangeNotice = false,
    this.footLengthFailure = 0,
    this.footLengthRefusal = FootLengthRefusal.failed,
    this.cursor = 0,
    this.activeBank = 0,
    this.trackBank = 0,
    this.customBank = 0,
    this.excluded = const <int>{},
    this.parkedResume = const <int>{},
    this.globalBindings = PedalBindingSet.empty,
    this.heldMomentary = const <PedalBindingKey>{},
    this.clearAllPulse = 0,
    this.clearAllSessionRefusals = 0,
    this.performanceToggleRequest = 0,
    this.midiMappings = MidiMappingSet.empty,
    this.midiControlEnabled = true,
    this.midiLoaded = false,
    this.midiUnavailable = false,
    this.midiPersistenceUncertain = false,
    this.midiRemotePaused = false,
    this.midiEdit,
    this.midiSaveError,
    this.midiLevels = const {},
  });

  /// Confirmed mappings; malformed storage remains unavailable until repair.
  final MidiMappingSet midiMappings;

  /// Confirmed durable Remote preference.
  final bool midiControlEnabled;

  /// Whether the initial MIDI configuration read completed.
  final bool midiLoaded;

  /// Explicit saved MIDI bytes could not be decoded.
  final bool midiUnavailable;

  /// A refused write could not verify exact rollback.
  final bool midiPersistenceUncertain;

  /// Live safety pause after Remote Off, including a refused disable Save.
  final bool midiRemotePaused;

  /// Current edit owner and its scoped Learn capture.
  final MidiEdit? midiEdit;

  /// Last durable mutation error; remains visible until confirmed repair.
  final String? midiSaveError;

  /// Complete readings projected for the editor, cleared on source
  /// invalidation.
  final Map<MidiSource, MidiControlEvent> midiLevels;

  /// Tracks per bank.
  static const int tracksPerBank = 4;

  /// The number of banks.
  static const int bankCount = 2;

  /// The system-wide record/mute mode — every surface (pedal footswitch, `M`
  /// key, on-screen chip) toggles and reads this ONE field. Changed only by
  /// explicit mode actions (clear-all counts: a whole-rig reset → record).
  final InteractionMode mode;

  /// The mode an earlier build booted into instead of Record, once, at the
  /// first start since the boot-default setting was retired; null otherwise.
  ///
  /// Set only by the boot restore, never cleared: it exists so the app can
  /// say once that the console now starts in Record.
  final InteractionMode? retiredBootMode;

  /// The built-in footswitch setup: what MODE's press and hold reach, what a
  /// Record / Play or track hold adds, and the Custom-controls map.
  ///
  /// Per-rig, persisted under `pedal.setup` and restored at boot.
  /// Static assignment changes are explicit edits. Accepted external toggle
  /// intent also updates this envelope after confirmed durable persistence;
  /// it does not invalidate configured gestures.
  final PedalSetup pedalSetup;

  /// Explicit saved setup was malformed. Configurable pedal gestures stay
  /// inert until a confirmed Save replaces those bytes deliberately.
  final bool pedalSetupUnavailable;

  /// A failed Save could not restore its exact durable checkpoint. The live
  /// setup remains authoritative until a confirmed Save repairs storage.
  final bool pedalSetupPersistenceUncertain;

  /// Accepted external toggle intent has not yet been durably saved.
  final bool pedalSetupRuntimeUnsaved;

  /// Transient Mixer selection; never changes the normal cursor or bank.
  final FootMixerSelection footMixer;

  /// Repeated failed Mixer mute actions notify the current flow once each.
  final int footMixerFailure;

  /// What FX mode's track pedals show: Tracks, whose page is [activeBank], or
  /// a page of Inputs. Its channel is unused.
  final FootMixerSelection footFx;

  /// Transient Fade time selection; the visible bank is [activeBank].
  final FootFadeSelection footFade;

  /// Each refused Fade gesture, and each assigned Fade that reached no
  /// track, notifies the current flow once.
  final int footFadeFailure;

  /// How many empty tracks the latest refused Fade was aimed at when every
  /// one of its targets was empty (an assigned Fade); 0 for any other
  /// refusal. The notice names the empty track instead of a retry.
  final int footFadeRefusedEmpty;

  /// Each refused Reverse gesture, and each assigned Reverse that reached
  /// no track, notifies the current flow once.
  final int footReverseFailure;

  /// The same as [footFadeRefusedEmpty], for Reverse.
  final int footReverseRefusedEmpty;

  /// Each refused Speed change, from the face or an assignment, notifies
  /// the current flow once.
  final int footSpeedFailure;

  /// Whether the latest [footSpeedFailure] was an assigned change with no
  /// recorded track to apply to.
  final bool footSpeedRefusedEmpty;

  /// Transient Transpose selection, across both banks; the visible bank is
  /// [activeBank].
  final FootTransposeSelection footTranspose;

  /// Each refused Transpose change, from the face or an assignment,
  /// notifies the current flow once; the notice reads
  /// [footTransposeRefusal].
  final int footTransposeFailure;

  /// Why the latest [footTransposeFailure] happened.
  final FootTransposeRefusal footTransposeRefusal;

  /// Transient Quantize selection, across both banks (SEG-306).
  final FootQuantizeSelection footQuantize;

  /// Each Quantize press that changed nothing notifies once; the notice reads
  /// [footQuantizeRefusal].
  final int footQuantizeFailure;

  /// Why the latest [footQuantizeFailure] happened.
  final FootQuantizeRefusal footQuantizeRefusal;

  /// Each refused Tempo pedal notifies the current flow once; the notice
  /// reads [footTempoRefusal].
  final int footTempoFailure;

  /// Why the latest [footTempoFailure] happened.
  final FootTempoRefusal footTempoRefusal;

  /// Whether the latest [footTempoFailure] was Clear tempo, whose notice
  /// says that the tempo stayed before it says why.
  final bool footTempoRefusedClear;

  /// The Bounce flow; the mode's entry starts it afresh.
  final FootBounceSelection footBounce;

  /// Counts what the Bounce mode has to say; the notice reads
  /// [footBounceNotice].
  final int footBounceNotices;

  /// The latest of [footBounceNotices].
  final FootBounceNotice footBounceNotice;

  /// The track [FootBounceNotice.landed] names.
  final int footBounceNoticeTrack;

  /// The page of four files the Backing face shows (SEG-60).
  final int footBackingPage;

  /// How many times a Play from the Backing face or an assigned control could
  /// not load its file; the notice compares it and says
  /// [footBackingFailure].
  final int footBackingFailures;

  /// Why the latest of [footBackingFailures] did not play.
  final BackingFailure? footBackingFailure;

  /// The layers peeled on this visit to Peel, oldest first: what its Undo
  /// brings back.
  final List<FootPeeled> footPeeled;

  /// Each refused Peel press notifies the current flow once; the notice
  /// reads [footPeelRefusal].
  final int footPeelFailure;

  /// Why the latest refused Peel press removed nothing.
  final FootPeelRefusal footPeelRefusal;

  /// Which Custom switches are on: what the cubit projects the switch LEDs
  /// from in Custom mode, published so the face cannot disagree with the
  /// plate (#1229). A switch with no on and off is left out. Empty outside
  /// Custom mode. Derived by the cubit
  /// on every projection, never edited.
  final Map<PedalButton, bool> customLit;

  /// The track a held pedal is clearing, while its fill runs (#1534): the
  /// column draws the clearing bar from it (SEG-229). Derived by the cubit
  /// on every projection, never edited.
  final TrackClearHold trackClearHold;

  /// Each refused assigned action (a Custom switch, a CTRL switch or a MIDI
  /// control) that has no notice of its own notifies once; the notice names
  /// [assignedActionRefusal] (#1229, notice policy rule 3).
  final int assignedActionFailure;

  /// The action the latest [assignedActionFailure] refused.
  final ControlAction? assignedActionRefusal;

  /// The foot Tuner's transient page and mute while the mode is up (#1229).
  /// Reset on every Tuner entry; never stored.
  final FootTunerSelection footTuner;

  /// The Sessions face's page and pending Open while the mode is up (#1910).
  final FootSessionsSelection footSessions;

  /// The session catalogue as the app last handed it over, for the Sessions
  /// face. The session layer owns it; this is a copy to project from.
  final FootSessionCatalogue sessionCatalogue;

  /// The stored tuner preferences (A4 reference, input), mirrored from
  /// `TunerSettings` so the Tuner face projects from one state. Derived,
  /// never edited here.
  final TunerPreferences tunerPreferences;

  /// Each refused foot Tuner press notifies once; the notice reads
  /// [footTunerRefusal].
  final int footTunerFailure;

  /// Why the latest refused foot Tuner press changed nothing.
  final FootTunerRefusal footTunerRefusal;

  /// The pedals whose Hold is armed and not yet settled: the hold has neither
  /// fired, nor been released into its tap, nor been cancelled (#1229, the
  /// Pending Hold cue). Only the fact is published, never an instant: a face
  /// times its progress bar from its own ticker against [holdThreshold], so
  /// a wall-clock step (no RTC, NTP after boot) cannot move it.
  final Set<PedalButton> pendingHolds;

  /// The pedal whose Hold fired last, or null before any did. With
  /// [holdFirings] it tells a face that a pending hold left [pendingHolds]
  /// because it fired, not because the pedal was let go (the hold fill's
  /// pop against its drain).
  final PedalButton? firedHold;

  /// How many Holds have fired on a face, so the same pedal firing twice is
  /// two changes.
  final int holdFirings;

  /// How long a pedal is held for its Hold (Setup › Pedals).
  final PedalHoldTime holdTime;

  /// How long a contact must last to become a Hold: [holdTime], which every
  /// gesture and every fill uses.
  Duration get holdThreshold => holdTime.duration;

  /// Each refused FX-mode stomp notifies once; the notice reads
  /// [footFxRefusal] (#1229).
  final int footFxFailure;

  /// Why the latest refused FX-mode stomp changed nothing.
  final FootFxRefusal footFxRefusal;

  /// What each BOUND switch's target reads in FX mode, the same values the
  /// LEDs project, published so the FX face cannot disagree with the plate
  /// (#1229). Empty outside FX mode. Derived by the cubit on every
  /// projection, never edited; it rides here only so a surface can render it.
  final Map<PedalButton, FxSwitchReading> fxSwitches;

  /// The live rig's chains, targets and values, which the control pages name
  /// and offer. Derived by the cubit from the looper whenever the rig can
  /// have changed, never edited; it rides here so a surface reads the rig
  /// without the repository.
  final ControlRig rig;

  /// Set once, at the first FX-mode entry on an install that has not been
  /// told, so the app can say that Stop no longer switches every track's
  /// effects off in FX mode (#1229). Never cleared.
  final bool fxStopChangeNotice;

  /// Each Multiply / Divide that changed nothing on a recorded track, from
  /// the surface or an assigned action in any mode, notifies the current
  /// flow once (#1168); the notice reads [footLengthRefusal].
  final int footLengthFailure;

  /// Why the latest refused Multiply / Divide changed nothing.
  final FootLengthRefusal footLengthRefusal;

  /// The ONE track cursor, shared by every surface (`0..7`). Rec-mode
  /// Rec/Play, Stop, Undo and Redo target it. Clamped to a valid channel by
  /// the looper reducer; reset by clear-all.
  final int cursor;

  /// The bank in view (`0` = A, `1` = B): what the pedals reach, the LEDs
  /// show and the readout names. A stored bit: bank BROWSE without moving the
  /// cursor is a real flow (arming the other bank's tracks in Mute).
  ///
  /// Record and Mute view [trackBank], and Custom views [customBank]. Every
  /// other mode opens on [trackBank] ([entering]), pages on its own
  /// ([viewing]) and drops its page on the way out.
  final int activeBank;

  /// The tracks' bank, shared by Record and Mute. Paging in a foot mode
  /// leaves it; selecting a track outside Custom sets it.
  final int trackBank;

  /// The bank of Custom assignments last in view, kept between visits.
  final int customBank;

  /// Mute-mode opt-outs: tracks the user deliberately pulled out of the mix.
  /// A sounding track outside this set is ALWAYS armed —
  /// `armed = sounding ∖ excluded` — so redo / an on-screen play re-enters
  /// the mix with no reconciliation. Cleared when the track empties, on
  /// clear-all, on mode entry, and on session load. (No surface writes it
  /// yet: the pedal's mute-mode track press mutes rather than excludes; the
  /// representation exists so a future disarm affordance cannot re-create
  /// the stale-armed-set bug class.)
  final Set<int> excluded;

  /// What Rec/Play resumes while parked: latched at PARK-INTENT time from the
  /// then-derived armed set (Stop-park), set to ∅ by mute-last-track park
  /// (Rec/Play then falls back to ALL content), and set to all content tracks
  /// on mode entry into Mute. Members drop when their track empties; cleared
  /// on clear-all, mode entry, session load, and consumed by the next resume.
  final Set<int> parkedResume;

  /// The console's pedal remap (part 6b), restored from settings at boot and
  /// edited by the assignment screen. A session carries none (SEG-197).
  ///
  /// Stored intent, so it lives here rather than in a cubit field: the Signal
  /// surface's stomp chips and the assignment screen both read it through
  /// `context.watch`, and an edit has to reach them. Invalidation rule: only
  /// an explicit edit writes it — nothing about engine truth can invalidate a
  /// binding, since a target that no longer exists goes INERT rather than
  /// being dropped (R25).
  final PedalBindingSet globalBindings;

  /// Which controls are currently holding a MOMENTARY binding down.
  ///
  /// The captured restore VALUES stay in the cubit — they are a mid-gesture
  /// implementation detail no surface renders. What is stored here is the set
  /// a surface needs: the chips mark a chain as held-from-the-pedal, which is
  /// the one FX state on screen the user cannot undo by clicking. Invalidation
  /// rule: emptied at the single release-all point (B1) and on each release.
  final Set<PedalBindingKey> heldMomentary;

  /// A monotonic pulse bumped each time a [ControlCubit.clearAll] leaves at
  /// least one track holding a clear restore point. NOT stored intent — an
  /// emitted-once cue a surface listens for (the tracks view's post-clear-all
  /// undo toast), the same one-shot-in-state shape `SessionState.outcome`
  /// uses. It carries no set: undo-clear-all is derived from live
  /// `Track.clearRestore`, so the pulse only needs to say "it happened".
  /// Never invalidated — a sequence number, only ever incremented.
  final int clearAllPulse;

  /// Each Clear all refused because a session is opening notifies once
  /// (SEG-294).
  final int clearAllSessionRefusals;

  /// The number of the latest request to start or stop a performance take, a
  /// one-shot cue like [clearAllPulse]: the app passes each to the recorder
  /// and its answer to [ControlCubit.answerPerformanceToggle] (SEG-147).
  final int performanceToggleRequest;

  /// The remap in force: the console's, the only one. A session carries no
  /// pedal map (SEG-197).
  PedalBindingSet get bindings => globalBindings;

  /// The binding reaching the chain at [address], if any, and whether a
  /// momentary is holding it right now — what the Signal surface's stomp chip
  /// renders (R25).
  ///
  /// Matches on the target's CHAIN address, so a binding on one slot inside a
  /// chain still marks that chain as pedal-reachable: the chip answers "can I
  /// stomp this from the plate", which a per-slot binding does satisfy. A
  /// STALE binding never matches — its target does not decode to an address at
  /// all, so it marks nothing, which is the same silence its unlit LED gives
  /// the performer.
  /// When several controls reach one chain, a HELD one wins the report. The
  /// held marker explains an enabled state the user cannot undo by clicking,
  /// so answering with a different, unheld binding would leave exactly that
  /// state unexplained; which control gets named matters less than whether a
  /// foot is on one.
  ({PedalBinding binding, bool held})? stompFor(FxAddress address) {
    PedalBinding? first;
    for (final binding in bindings.bindings) {
      if (binding.decodeTarget()?.address != address) continue;
      if (heldMomentary.contains(binding.key)) {
        return (binding: binding, held: true);
      }
      first ??= binding;
    }
    return first == null ? null : (binding: first, held: false);
  }

  /// This state on arriving in [next], on the bank that mode opens on and
  /// with the stored mute-mode intent cleared. The mode and the bank change in
  /// one state, so the LEDs never show one mode on another's bank.
  ControlState entering(InteractionMode next) => copyWith(
    mode: next,
    activeBank: next == InteractionMode.custom ? customBank : trackBank,
    excluded: const <int>{},
    parkedResume: const <int>{},
    footPeeled: const [],
  );

  /// This state with [bank] in view, remembered where [mode] keeps its bank.
  ControlState viewing(int bank) => copyWith(
    activeBank: bank,
    trackBank: mode.isPlateState ? bank : null,
    customBank: mode == InteractionMode.custom ? bank : null,
  );

  /// This state with [channel] selected and its bank in view. In Custom the
  /// bank in view is a page of assignments, so only the cursor moves.
  ControlState selecting(int channel) {
    if (mode == InteractionMode.custom) return copyWith(cursor: channel);
    final bank = channel ~/ tracksPerBank;
    return copyWith(cursor: channel, activeBank: bank, trackBank: bank);
  }

  /// The first channel of the visible bank (`0` for A, `4` for B).
  int get bankBaseChannel => activeBank * tracksPerBank;

  /// Whether [channel] falls within the visible bank.
  bool bankContains(int channel) =>
      channel >= bankBaseChannel && channel < bankBaseChannel + tracksPerBank;

  /// Returns a copy with the given fields replaced.
  ControlState copyWith({
    InteractionMode? mode,
    InteractionMode? retiredBootMode,
    PedalSetup? pedalSetup,
    bool? pedalSetupUnavailable,
    bool? pedalSetupPersistenceUncertain,
    bool? pedalSetupRuntimeUnsaved,
    FootMixerSelection? footMixer,
    int? footMixerFailure,
    FootMixerSelection? footFx,
    FootFadeSelection? footFade,
    int? footFadeFailure,
    int? footFadeRefusedEmpty,
    int? footReverseFailure,
    int? footReverseRefusedEmpty,
    int? footSpeedFailure,
    bool? footSpeedRefusedEmpty,
    FootTransposeSelection? footTranspose,
    int? footTransposeFailure,
    FootTransposeRefusal? footTransposeRefusal,
    FootQuantizeSelection? footQuantize,
    int? footQuantizeFailure,
    FootQuantizeRefusal? footQuantizeRefusal,
    int? footTempoFailure,
    FootTempoRefusal? footTempoRefusal,
    bool? footTempoRefusedClear,
    FootBounceSelection? footBounce,
    int? footBounceNotices,
    FootBounceNotice? footBounceNotice,
    int? footBounceNoticeTrack,
    int? footBackingPage,
    int? footBackingFailures,
    BackingFailure? footBackingFailure,
    List<FootPeeled>? footPeeled,
    int? footPeelFailure,
    FootPeelRefusal? footPeelRefusal,
    Map<PedalButton, bool>? customLit,
    TrackClearHold? trackClearHold,
    int? assignedActionFailure,
    ControlAction? assignedActionRefusal,
    FootTunerSelection? footTuner,
    FootSessionsSelection? footSessions,
    FootSessionCatalogue? sessionCatalogue,
    TunerPreferences? tunerPreferences,
    int? footTunerFailure,
    FootTunerRefusal? footTunerRefusal,
    Set<PedalButton>? pendingHolds,
    PedalButton? firedHold,
    int? holdFirings,
    PedalHoldTime? holdTime,
    int? footFxFailure,
    FootFxRefusal? footFxRefusal,
    Map<PedalButton, FxSwitchReading>? fxSwitches,
    ControlRig? rig,
    bool? fxStopChangeNotice,
    int? footLengthFailure,
    FootLengthRefusal? footLengthRefusal,
    int? cursor,
    int? activeBank,
    int? trackBank,
    int? customBank,
    Set<int>? excluded,
    Set<int>? parkedResume,
    PedalBindingSet? globalBindings,
    Set<PedalBindingKey>? heldMomentary,
    int? clearAllPulse,
    int? clearAllSessionRefusals,
    int? performanceToggleRequest,
    MidiMappingSet? midiMappings,
    bool? midiControlEnabled,
    bool? midiLoaded,
    bool? midiUnavailable,
    bool? midiPersistenceUncertain,
    bool? midiRemotePaused,
    MidiEdit? midiEdit,
    bool clearMidiEdit = false,
    String? midiSaveError,
    bool clearMidiSaveError = false,
    Map<MidiSource, MidiControlEvent>? midiLevels,
  }) => ControlState(
    mode: mode ?? this.mode,
    retiredBootMode: retiredBootMode ?? this.retiredBootMode,
    pedalSetup: pedalSetup ?? this.pedalSetup,
    pedalSetupUnavailable: pedalSetupUnavailable ?? this.pedalSetupUnavailable,
    pedalSetupRuntimeUnsaved:
        pedalSetupRuntimeUnsaved ?? this.pedalSetupRuntimeUnsaved,
    pedalSetupPersistenceUncertain:
        pedalSetupPersistenceUncertain ?? this.pedalSetupPersistenceUncertain,
    footMixer: footMixer ?? this.footMixer,
    footMixerFailure: footMixerFailure ?? this.footMixerFailure,
    footFx: footFx ?? this.footFx,
    footFade: footFade ?? this.footFade,
    footFadeFailure: footFadeFailure ?? this.footFadeFailure,
    footFadeRefusedEmpty: footFadeRefusedEmpty ?? this.footFadeRefusedEmpty,
    footReverseFailure: footReverseFailure ?? this.footReverseFailure,
    footReverseRefusedEmpty:
        footReverseRefusedEmpty ?? this.footReverseRefusedEmpty,
    footSpeedFailure: footSpeedFailure ?? this.footSpeedFailure,
    footSpeedRefusedEmpty: footSpeedRefusedEmpty ?? this.footSpeedRefusedEmpty,
    footTranspose: footTranspose ?? this.footTranspose,
    footTransposeFailure: footTransposeFailure ?? this.footTransposeFailure,
    footTransposeRefusal: footTransposeRefusal ?? this.footTransposeRefusal,
    footQuantize: footQuantize ?? this.footQuantize,
    footQuantizeFailure: footQuantizeFailure ?? this.footQuantizeFailure,
    footQuantizeRefusal: footQuantizeRefusal ?? this.footQuantizeRefusal,
    footTempoFailure: footTempoFailure ?? this.footTempoFailure,
    footTempoRefusal: footTempoRefusal ?? this.footTempoRefusal,
    footTempoRefusedClear: footTempoRefusedClear ?? this.footTempoRefusedClear,
    footBounce: footBounce ?? this.footBounce,
    footBounceNotices: footBounceNotices ?? this.footBounceNotices,
    footBounceNotice: footBounceNotice ?? this.footBounceNotice,
    footBounceNoticeTrack: footBounceNoticeTrack ?? this.footBounceNoticeTrack,
    footBackingPage: footBackingPage ?? this.footBackingPage,
    footBackingFailures: footBackingFailures ?? this.footBackingFailures,
    footBackingFailure: footBackingFailure ?? this.footBackingFailure,
    footPeeled: footPeeled ?? this.footPeeled,
    footPeelFailure: footPeelFailure ?? this.footPeelFailure,
    footPeelRefusal: footPeelRefusal ?? this.footPeelRefusal,
    customLit: customLit ?? this.customLit,
    trackClearHold: trackClearHold ?? this.trackClearHold,
    assignedActionFailure: assignedActionFailure ?? this.assignedActionFailure,
    assignedActionRefusal: assignedActionRefusal ?? this.assignedActionRefusal,
    footTuner: footTuner ?? this.footTuner,
    footSessions: footSessions ?? this.footSessions,
    sessionCatalogue: sessionCatalogue ?? this.sessionCatalogue,
    tunerPreferences: tunerPreferences ?? this.tunerPreferences,
    footTunerFailure: footTunerFailure ?? this.footTunerFailure,
    footTunerRefusal: footTunerRefusal ?? this.footTunerRefusal,
    pendingHolds: pendingHolds ?? this.pendingHolds,
    firedHold: firedHold ?? this.firedHold,
    holdFirings: holdFirings ?? this.holdFirings,
    holdTime: holdTime ?? this.holdTime,
    footFxFailure: footFxFailure ?? this.footFxFailure,
    footFxRefusal: footFxRefusal ?? this.footFxRefusal,
    fxSwitches: fxSwitches ?? this.fxSwitches,
    rig: rig ?? this.rig,
    fxStopChangeNotice: fxStopChangeNotice ?? this.fxStopChangeNotice,
    footLengthFailure: footLengthFailure ?? this.footLengthFailure,
    footLengthRefusal: footLengthRefusal ?? this.footLengthRefusal,
    cursor: cursor ?? this.cursor,
    activeBank: activeBank ?? this.activeBank,
    trackBank: trackBank ?? this.trackBank,
    customBank: customBank ?? this.customBank,
    excluded: excluded ?? this.excluded,
    parkedResume: parkedResume ?? this.parkedResume,
    globalBindings: globalBindings ?? this.globalBindings,
    heldMomentary: heldMomentary ?? this.heldMomentary,
    clearAllPulse: clearAllPulse ?? this.clearAllPulse,
    clearAllSessionRefusals:
        clearAllSessionRefusals ?? this.clearAllSessionRefusals,
    performanceToggleRequest:
        performanceToggleRequest ?? this.performanceToggleRequest,
    midiMappings: midiMappings ?? this.midiMappings,
    midiControlEnabled: midiControlEnabled ?? this.midiControlEnabled,
    midiLoaded: midiLoaded ?? this.midiLoaded,
    midiUnavailable: midiUnavailable ?? this.midiUnavailable,
    midiPersistenceUncertain:
        midiPersistenceUncertain ?? this.midiPersistenceUncertain,
    midiRemotePaused: midiRemotePaused ?? this.midiRemotePaused,
    midiEdit: clearMidiEdit ? null : midiEdit ?? this.midiEdit,
    midiSaveError: clearMidiSaveError
        ? null
        : midiSaveError ?? this.midiSaveError,
    midiLevels: midiLevels ?? this.midiLevels,
  );

  @override
  List<Object?> get props => [
    mode,
    retiredBootMode,
    pedalSetup,
    pedalSetupUnavailable,
    pedalSetupPersistenceUncertain,
    pedalSetupRuntimeUnsaved,
    footMixer,
    footMixerFailure,
    footFx,
    footFade,
    footFadeFailure,
    footFadeRefusedEmpty,
    footReverseFailure,
    footReverseRefusedEmpty,
    footSpeedFailure,
    footSpeedRefusedEmpty,
    footTranspose,
    footTransposeFailure,
    footTransposeRefusal,
    footQuantize,
    footQuantizeFailure,
    footQuantizeRefusal,
    footTempoFailure,
    footTempoRefusal,
    footTempoRefusedClear,
    footBounce,
    footBounceNotices,
    footBounceNotice,
    footBounceNoticeTrack,
    footBackingPage,
    footBackingFailures,
    footBackingFailure,
    footPeeled,
    footPeelFailure,
    footPeelRefusal,
    customLit,
    trackClearHold,
    assignedActionFailure,
    assignedActionRefusal,
    footTuner,
    footSessions,
    sessionCatalogue,
    tunerPreferences,
    footTunerFailure,
    footTunerRefusal,
    pendingHolds,
    firedHold,
    holdFirings,
    holdTime,
    footFxFailure,
    footFxRefusal,
    fxSwitches,
    rig,
    fxStopChangeNotice,
    footLengthFailure,
    footLengthRefusal,
    cursor,
    activeBank,
    trackBank,
    customBank,
    excluded,
    parkedResume,
    globalBindings,
    heldMomentary,
    clearAllPulse,
    clearAllSessionRefusals,
    performanceToggleRequest,
    midiMappings,
    midiControlEnabled,
    midiLoaded,
    midiUnavailable,
    midiPersistenceUncertain,
    midiRemotePaused,
    midiEdit,
    midiSaveError,
    midiLevels,
  ];
}

/// A held track pedal's clear, while its fill runs: which [channel] it
/// clears and how long the fill takes from when it started.
class TrackClearHold extends Equatable {
  /// Creates a [TrackClearHold].
  const new({
    required this.channel,
    required this.fillTime,
    this.elapsed = Duration.zero,
  });

  /// No track is being cleared.
  static const none = TrackClearHold(channel: -1, fillTime: Duration.zero);

  /// The channel the hold clears when it fires, or -1: the pedal's position
  /// in the current bank, which a bank change during the hold moves.
  final int channel;

  /// How long the fill runs before the hold clears.
  final Duration fillTime;

  /// How far the hold had run when this was projected, so a bar that shows
  /// it again (after a newer hold settles first) starts where the hold is.
  /// Not part of equality: it changes on every projection.
  final Duration elapsed;

  @override
  List<Object?> get props => [channel, fillTime];
}
